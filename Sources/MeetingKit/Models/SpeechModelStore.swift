import Foundation

public enum ModelStoreError: LocalizedError, Equatable {
    case alreadyDownloading
    case noSpace(needed: Int64)
    case server(Int)
    case changedOnServer
    case damaged(String)
    case notInstalled(String)
    case inUse

    public var errorDescription: String? {
        switch self {
        case .alreadyDownloading:
            "This model is already being downloaded."
        case .noSpace(let needed):
            "There isn't enough free space on this Mac. The download needs \(ByteCountFormatter.string(fromByteCount: needed, countStyle: .file)) more. Free some space, then try again. What has arrived is kept."
        case .server(let status):
            "The model server didn't answer as expected (\(status)). Try again in a while."
        case .changedOnServer:
            "The model's files aren't where the app expects them. The app may need an update."
        case .damaged(let file):
            "\(file) arrived damaged twice. Check the connection and try again."
        case .notInstalled(let name):
            "The speech model \"\(name)\" isn't downloaded yet."
        case .inUse:
            "This model is being downloaded. Stop the download first."
        }
    }
}

public struct ModelDownloadProgress: Sendable, Equatable {
    public let received: Int64
    public let total: Int64

    public var fraction: Double { total > 0 ? min(1, Double(received) / Double(total)) : 0 }
}

/// Downloads speech models into a folder, checks them, and deletes them.
///
/// A model is downloaded next to its final place and moved there when every file has been checked,
/// so a half model is never taken for a whole one. A stopped download goes on where it left off.
public actor SpeechModelStore {
    public nonisolated let folder: URL
    private let configuration: URLSessionConfiguration
    private var downloading: Set<String> = []
    private let retryPause: TimeInterval

    public init(folder: URL) {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 24 * 3_600
        configuration.httpAdditionalHeaders = ["User-Agent": "MeetingKit"]
        self.init(folder: folder, configuration: configuration, retryPause: 2)
    }

    init(folder: URL, configuration: URLSessionConfiguration, retryPause: TimeInterval) {
        self.folder = folder
        self.configuration = configuration
        self.retryPause = retryPause
    }

    public nonisolated func location(of model: SpeechModel) -> URL {
        folder.appendingPathComponent(model.id, isDirectory: true)
    }

    /// Checks that every file is there with the right size.
    public nonisolated func isInstalled(_ model: SpeechModel) -> Bool { model.parts.allSatisfy(isOnDisk) }

    /// The models that are missing, for a model that is made of several.
    public nonisolated func missingParts(of model: SpeechModel) -> [SpeechModel] { model.parts.filter { !isOnDisk($0) } }

    /// What can do a model's work right now: its parts that are here, and older models in the place of those that
    /// aren't. Empty when nothing is.
    public nonisolated func ready(for model: SpeechModel) -> [SpeechModel] {
        model.parts.compactMap { part in ([part] + part.older).first(where: isOnDisk) }
    }

    private nonisolated func isOnDisk(_ model: SpeechModel) -> Bool {
        let place = location(of: model)
        guard let data = try? Data(contentsOf: place.appendingPathComponent(Receipt.fileName)),
              let receipt = try? JSONDecoder().decode(Receipt.self, from: data),
              receipt.revisions == model.sources.map(\.revision)
        else { return false }
        return receipt.files.allSatisfy {
            FileDownload.size(of: place.appendingPathComponent($0.key)) == $0.value
        }
    }

    /// True when a download was stopped in the middle, and the next one goes on from there.
    public nonisolated func hasStarted(_ model: SpeechModel) -> Bool {
        !isOnDisk(model) && FileManager.default.fileExists(atPath: stagingFolder(of: model).path)
    }

    /// Downloads a model, or what is missing of one that is made of several.
    /// Cancel the task to stop: what has arrived is kept for the next try.
    public func download(
        _ model: SpeechModel,
        progress: @escaping @Sendable (ModelDownloadProgress) -> Void = { _ in }
    ) async throws {
        let missing = missingParts(of: model)
        let total = missing.reduce(0) { $0 + $1.downloadSize }
        var finished: Int64 = 0
        for part in missing {
            let before = finished
            try await downloadPart(part, roomForMore: total - before - part.downloadSize) { now in
                guard missing.count > 1 else { return progress(now) }
                // The sizes in the catalogue are a little off, so each part fills exactly its own share.
                progress(ModelDownloadProgress(received: before + Int64(now.fraction * Double(part.downloadSize)), total: total))
            }
            finished += part.downloadSize
        }
    }

    /// - Parameter roomForMore: bytes of the parts that come after this one, so a full disk is noticed before the first.
    private func downloadPart(
        _ model: SpeechModel, roomForMore: Int64, progress: @escaping @Sendable (ModelDownloadProgress) -> Void
    ) async throws {
        guard downloading.insert(model.id).inserted else { throw ModelStoreError.alreadyDownloading }
        defer { downloading.remove(model.id) }

        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }
        let files = try await retrying { try await ModelFileList.files(of: model, session: session) }
        let total = files.reduce(0) { $0 + $1.size }

        let staging = stagingFolder(of: model)
        try makeFolder(staging)
        let present = files.reduce(Int64(0)) { $0 + bytesPresent(of: $1, in: staging) }
        try checkSpace(for: total - present + roomForMore)

        let meter = ProgressMeter(total: total, report: progress)
        for file in files {
            do { try await fetch(file, into: staging, meter: meter) } catch where Self.isDiskFull(error) {
                // Something else took the space in the meantime.
                let present = files.reduce(Int64(0)) { $0 + bytesPresent(of: $1, in: staging) }
                throw ModelStoreError.noSpace(needed: Self.room(for: max(0, total - present) + roomForMore))
            }
            meter.finishFile(size: file.size)
        }

        let receipt = Receipt(
            revisions: model.sources.map(\.revision),
            files: Dictionary(files.map { ($0.path, $0.size) }, uniquingKeysWith: { _, last in last })
        )
        try JSONEncoder().encode(receipt).write(to: staging.appendingPathComponent(Receipt.fileName))
        let place = location(of: model)
        if FileManager.default.fileExists(atPath: place.path) { try FileManager.default.removeItem(at: place) }
        try FileManager.default.moveItem(at: staging, to: place)
    }

    /// Deletes a model, with all it's made of, and anything left of a stopped download.
    public func delete(_ model: SpeechModel) throws {
        guard !model.parts.contains(where: { downloading.contains($0.id) }) else { throw ModelStoreError.inUse }
        for url in model.parts.flatMap({ [location(of: $0), stagingFolder(of: $0)] })
        where FileManager.default.fileExists(atPath: url.path) {
            try FileManager.default.removeItem(at: url)
        }
    }

    // MARK: Parts

    private struct Receipt: Codable {
        static let fileName = "installed.json"
        let revisions: [String]
        let files: [String: Int64]
    }

    private nonisolated func stagingFolder(of model: SpeechModel) -> URL {
        folder.appendingPathComponent(model.id + ".partial", isDirectory: true)
    }

    private func makeFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        // Models can always be downloaded again, so they don't belong in backups.
        var folder = folder
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? folder.setResourceValues(values)
    }

    private func checkSpace(for bytes: Int64) throws {
        let values = try? folder.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        guard let free = values?.volumeAvailableCapacityForImportantUsage, free > 0 else { return }
        let needed = Self.room(for: bytes)
        if free < needed { throw ModelStoreError.noSpace(needed: needed) }
    }

    /// With room for the system's own compiled copy of the model.
    private static func room(for bytes: Int64) -> Int64 { bytes + bytes / 2 }

    static func isDiskFull(_ error: Error) -> Bool {
        let error = error as NSError
        if error.domain == NSCocoaErrorDomain, error.code == NSFileWriteOutOfSpaceError { return true }
        if error.domain == NSPOSIXErrorDomain, error.code == Int(ENOSPC) { return true }
        return (error.userInfo[NSUnderlyingErrorKey] as? NSError).map(isDiskFull) ?? false
    }

    private func bytesPresent(of file: ModelFile, in staging: URL) -> Int64 {
        let whole = FileDownload.size(of: staging.appendingPathComponent(file.path))
        return whole > 0 ? whole : FileDownload.size(of: staging.appendingPathComponent(file.path + ".part"))
    }

    private func fetch(_ file: ModelFile, into staging: URL, meter: ProgressMeter) async throws {
        let place = staging.appendingPathComponent(file.path)
        // A file only gets its final name after it was checked.
        if FileDownload.size(of: place) == file.size, FileManager.default.fileExists(atPath: place.path) { return }
        try FileManager.default.createDirectory(
            at: place.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        let part = place.appendingPathExtension("part")
        for _ in 0..<2 {
            try Task.checkCancellation()
            if FileDownload.size(of: part) > file.size { try FileManager.default.removeItem(at: part) }
            if FileDownload.size(of: part) < file.size {
                let configuration = configuration
                try await retrying {
                    try await FileDownload.run(file.url, to: part, configuration: configuration) {
                        meter.update(fileBytes: $0)
                    }
                }
            }
            if FileDownload.size(of: part) == file.size,
               try FileChecksum.matches(file.checksum, file: part, size: file.size) {
                try? FileManager.default.removeItem(at: place)
                try FileManager.default.moveItem(at: part, to: place)
                return
            }
            try? FileManager.default.removeItem(at: part)
        }
        throw ModelStoreError.damaged((file.path as NSString).lastPathComponent)
    }

    /// Tries again after a dropped connection or a busy server, with a longer pause each time.
    private func retrying<Result: Sendable>(_ body: @Sendable () async throws -> Result) async throws -> Result {
        var pause = retryPause
        for _ in 0..<4 {
            do {
                return try await body()
            } catch {
                guard Self.isWorthRetrying(error) else { throw error }
                try await Task.sleep(nanoseconds: UInt64(pause * 1_000_000_000))
                pause *= 2
            }
        }
        return try await body()
    }

    private static func isWorthRetrying(_ error: Error) -> Bool {
        if case ModelStoreError.server(let status) = error {
            return status == 0 || status == 416 || status == 429 || status >= 500
        }
        guard let error = error as? URLError else { return false }
        switch error.code {
        case .timedOut, .networkConnectionLost, .cannotConnectToHost, .dnsLookupFailed, .cannotFindHost,
             .resourceUnavailable, .badServerResponse, .secureConnectionFailed:
            return true
        default:
            return false
        }
    }
}

/// Adds up the bytes of all files and passes them on about ten times a second.
private final class ProgressMeter: @unchecked Sendable {
    private let total: Int64
    private let report: @Sendable (ModelDownloadProgress) -> Void
    private let lock = NSLock()
    private var finished: Int64 = 0
    private var lastReport: TimeInterval = 0

    init(total: Int64, report: @escaping @Sendable (ModelDownloadProgress) -> Void) {
        self.total = total
        self.report = report
    }

    func update(fileBytes: Int64) { send(fileBytes: fileBytes, always: false) }

    func finishFile(size: Int64) {
        lock.withLock { finished += size }
        send(fileBytes: 0, always: true)
    }

    private func send(fileBytes: Int64, always: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        let progress: ModelDownloadProgress? = lock.withLock {
            guard always || now - lastReport >= 0.1 else { return nil }
            lastReport = now
            return ModelDownloadProgress(received: finished + fileBytes, total: total)
        }
        if let progress { report(progress) }
    }
}
