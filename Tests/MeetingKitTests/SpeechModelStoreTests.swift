import CryptoKit
import XCTest
@testable import MeetingKit

/// Stands in for the model server, with byte ranges and faults.
private final class FakeServer: URLProtocol, @unchecked Sendable {
    struct State {
        var files: [String: Data] = [:]
        var ranges: [String] = []
        var requests: [String] = []
        /// Send this many bytes of a file and then drop the connection, once for each entry.
        var cuts: [Int] = []
        /// Send wrong bytes this many times.
        var damages = 0
        var status = 200
        var hangs = false
        /// Send this many bytes in place of a file.
        var sends: [String: Int] = [:]
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var stored = State()
    static var state: State {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
    static func change<Result>(_ body: (inout State) -> Result) -> Result { lock.withLock { body(&stored) } }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        let state = Self.change { state -> State in
            state.requests.append(url.path)
            return state
        }
        guard state.status == 200 else { return respond(state.status, Data()) }
        if url.path.contains("/tree/") { return respond(200, listing(url, state)) }
        guard let name = url.path.components(separatedBy: "/resolve/").last?.split(separator: "/", maxSplits: 1).last,
              var body = state.files[String(name)]
        else { return respond(404, Data()) }
        if let count = state.sends[String(name)] { return respond(200, Data(count: count)) }
        if state.hangs {
            // Less than this can sit in URLSession's own buffer.
            send(200, [:], body.prefix(20_000))
            return
        }
        if Self.change({ state in
            defer { state.damages = max(0, state.damages - 1) }
            return state.damages > 0
        }) { body = Data(body.map { $0 ^ 1 }) }

        var status = 200
        var headers: [String: String] = [:]
        if let range = request.value(forHTTPHeaderField: "Range"),
           let start = Int(range.dropFirst("bytes=".count).dropLast()) {
            Self.change { $0.ranges.append(range) }
            guard start < body.count else { return respond(416, Data()) }
            status = 206
            headers["Content-Range"] = "bytes \(start)-\(body.count - 1)/\(body.count)"
            body = body.dropFirst(start)
        }
        if let cut = Self.change({ $0.cuts.isEmpty ? nil : $0.cuts.removeFirst() }), cut < body.count {
            send(status, headers, body.prefix(cut))
            // Without a pause, the data can be thrown away with the failed connection.
            Thread.sleep(forTimeInterval: 0.05)
            client?.urlProtocol(self, didFailWithError: URLError(.networkConnectionLost))
            return
        }
        send(status, headers, body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func respond(_ status: Int, _ body: Data) {
        send(status, [:], body)
        client?.urlProtocolDidFinishLoading(self)
    }

    private func send(_ status: Int, _ headers: [String: String], _ body: Data) {
        guard let url = request.url,
              let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)
        else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if !body.isEmpty { client?.urlProtocol(self, didLoad: Data(body)) }
    }

    private func listing(_ url: URL, _ state: State) -> Data {
        let entries: [[String: Any]] = state.files.map { path, data in
            var entry: [String: Any] = ["type": "file", "path": path, "size": data.count, "oid": gitBlob(data)]
            if path.hasSuffix(".bin") {
                let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                entry["lfs"] = ["oid": hash, "size": data.count, "pointerSize": 130] as [String: Any]
            }
            return entry
        }
        let folder = url.path.components(separatedBy: "/tree/").last?.split(separator: "/", maxSplits: 1).dropFirst().first
        let shown = entries.filter { entry in
            guard let path = entry["path"] as? String else { return false }
            return folder.map { path.hasPrefix($0 + "/") } ?? !path.contains("/")
        }
        return (try? JSONSerialization.data(withJSONObject: shown)) ?? Data()
    }

    private func gitBlob(_ data: Data) -> String {
        Insecure.SHA1.hash(data: Data("blob \(data.count)\0".utf8) + data).map { String(format: "%02x", $0) }.joined()
    }
}

final class SpeechModelStoreTests: FolderTestCase {
    private var store: SpeechModelStore!
    private let model = SpeechModel(
        id: "test", name: "Test", summary: "", downloadSize: 10, credit: "", language: .detected,
        sources: [
            ModelSource(repository: "a/speech", revision: "r1", folder: "variant"),
            ModelSource(repository: "b/words", revision: "r2", files: ["tokenizer.json"])
        ]
    )
    private let weights = Data((0..<200_000).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 / 7) })

    override func setUpWithError() throws {
        try super.setUpWithError()
        var state = FakeServer.State()
        state.files = [
            "variant/Encoder.mlmodelc/weights/weight.bin": weights,
            "variant/config.json": Data("{\"a\": 1}".utf8),
            "variant2/other.json": Data("no".utf8),
            "tokenizer.json": Data("{\"b\": 2}".utf8),
            "README.md": Data("read me".utf8)
        ]
        FakeServer.state = state
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeServer.self]
        store = SpeechModelStore(folder: folder, configuration: configuration, retryPause: 0.01)
    }

    private var installedFiles: [String] {
        let place = store.location(of: model)
        let files = FileManager.default.enumerator(atPath: place.path)?.compactMap { $0 as? String } ?? []
        return files.filter { path in
            var isFolder: ObjCBool = false
            FileManager.default.fileExists(atPath: place.appendingPathComponent(path).path, isDirectory: &isFolder)
            return !isFolder.boolValue
        }.sorted()
    }

    func testDownloadsChecksAndInstalls() async throws {
        XCTAssertFalse(store.isInstalled(model))
        let progress = Collector<ModelDownloadProgress>()
        try await store.download(model) { progress.add($0) }
        XCTAssertTrue(store.isInstalled(model))
        XCTAssertEqual(
            installedFiles,
            ["Encoder.mlmodelc/weights/weight.bin", "config.json", "installed.json", "tokenizer.json"]
        )
        let place = store.location(of: model).appendingPathComponent("Encoder.mlmodelc/weights/weight.bin")
        XCTAssertEqual(try Data(contentsOf: place), weights)
        XCTAssertEqual(progress.values.last?.fraction, 1)
        XCTAssertEqual(progress.values.map(\.received), progress.values.map(\.received).sorted())
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("test.partial").path))
        let requests = FakeServer.state.requests.count
        try await store.download(model)
        XCTAssertEqual(FakeServer.state.requests.count, requests)
    }

    func testGoesOnAfterADroppedConnection() async throws {
        // With no other file in the folder, the large one comes first and gets both cuts.
        FakeServer.change { $0.cuts = [50_000, 60_000]; $0.files["variant/config.json"] = nil }
        try await store.download(model)
        XCTAssertTrue(store.isInstalled(model))
        XCTAssertEqual(FakeServer.state.ranges, ["bytes=50000-", "bytes=110000-"])
        let place = store.location(of: model).appendingPathComponent("Encoder.mlmodelc/weights/weight.bin")
        XCTAssertEqual(try Data(contentsOf: place), weights)
    }

    func testDownloadsADamagedFileAgain() async throws {
        FakeServer.change { $0.damages = 1 }
        try await store.download(model)
        XCTAssertTrue(store.isInstalled(model))
    }

    func testGivesUpOnAFileThatStaysDamaged() async throws {
        FakeServer.change { $0.damages = 100 }
        do {
            try await store.download(model)
            XCTFail("Damaged files were accepted")
        } catch {
            guard case ModelStoreError.damaged = error else { return XCTFail("\(error)") }
        }
        XCTAssertFalse(store.isInstalled(model))
    }

    func testCancelKeepsWhatArrived() async throws {
        FakeServer.change { $0.hangs = true; $0.files["variant/config.json"] = nil }
        let store = try XCTUnwrap(store)
        let model = model
        let task = Task { try await store.download(model) }
        let part = folder.appendingPathComponent("test.partial/Encoder.mlmodelc/weights/weight.bin.part")
        await eventually { FileDownload.size(of: part) == 20_000 }
        do {
            try await store.delete(model)
            XCTFail("Deleted a model while it was being downloaded")
        } catch { XCTAssertEqual(error as? ModelStoreError, .inUse) }
        task.cancel()
        do {
            try await task.value
            XCTFail("The download went on")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertFalse(store.isInstalled(model))
        FakeServer.change { $0.hangs = false }
        try await store.download(model)
        XCTAssertEqual(FakeServer.state.ranges, ["bytes=20000-"])
        XCTAssertTrue(store.isInstalled(model))
    }

    /// A real disk of 2 MB that something else fills up while the model comes in.
    func testADiskThatGetsFullSaysWhatItNeeds() async throws {
        let image = folder.appendingPathComponent("small.dmg"), disk = folder.appendingPathComponent("disk", isDirectory: true)
        func hdiutil(_ arguments: String...) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 0, arguments.joined(separator: " "))
        }
        try hdiutil("create", "-size", "2m", "-fs", "HFS+", "-volname", "small", "-ov", image.path)
        try hdiutil("attach", image.path, "-mountpoint", disk.path, "-nobrowse")
        defer { try? hdiutil("detach", disk.path, "-force") }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [FakeServer.self]
        let store = SpeechModelStore(folder: disk.appendingPathComponent("models"), configuration: configuration, retryPause: 0.01)
        // The list promises little, so the look at the free space finds nothing wrong.
        FakeServer.change { $0.sends = ["variant/Encoder.mlmodelc/weights/weight.bin": 4_000_000] }
        do {
            try await store.download(model)
            XCTFail("It went on without room")
        } catch {
            guard case ModelStoreError.noSpace = error else { return XCTFail("\(error)") }
            XCTAssertTrue(error.localizedDescription.contains("free space"), error.localizedDescription)
        }
        XCTAssertFalse(store.isInstalled(model))
        XCTAssertTrue(store.hasStarted(model))
    }

    func testDeleteRemovesEverything() async throws {
        try await store.download(model)
        try await store.delete(model)
        XCTAssertFalse(store.isInstalled(model))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [])
    }

    func testAMissingFileMeansNotInstalled() async throws {
        try await store.download(model)
        try FileManager.default.removeItem(at: store.location(of: model).appendingPathComponent("tokenizer.json"))
        XCTAssertFalse(store.isInstalled(model))
    }

    /// The two models that work together under one name, one of them here already.
    func testDownloadsOnlyTheMissingPart() async throws {
        let second = SpeechModel(
            id: "second", name: "Second", summary: "", downloadSize: 30, credit: "", language: .detected,
            sources: [ModelSource(repository: "b/words", revision: "r2", files: ["tokenizer.json"])]
        )
        let both = SpeechModel(
            id: "both", name: "Both", summary: "", downloadSize: 40, credit: "", language: .detected, sources: [], madeOf: [model, second]
        )
        let progress = Collector<ModelDownloadProgress>()
        XCTAssertEqual(store.missingParts(of: both).map(\.id), ["test", "second"])
        try await store.download(both) { progress.add($0) }
        XCTAssertTrue(store.isInstalled(both))
        XCTAssertEqual(progress.values.map(\.received), progress.values.map(\.received).sorted())
        XCTAssertEqual(progress.values.last, ModelDownloadProgress(received: 40, total: 40))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.location(of: both).path))

        try await store.delete(second)
        XCTAssertFalse(store.isInstalled(both))
        XCTAssertTrue(store.isInstalled(model))
        FakeServer.change { $0.requests = [] }
        try await store.download(both)
        XCTAssertFalse(FakeServer.state.requests.contains { $0.contains("a/speech") })
        XCTAssertTrue(store.isInstalled(both))

        try await store.delete(both)
        XCTAssertFalse(store.isInstalled(model))
        XCTAssertFalse(store.isInstalled(second))
    }

    func testAnOlderModelStandsInUntilTheNewOneIsHere() async throws {
        let new = SpeechModel(
            id: "new", name: "New", summary: "", downloadSize: 30, credit: "", language: .detected,
            sources: [ModelSource(repository: "b/words", revision: "r2", files: ["tokenizer.json"])], older: [model]
        )
        XCTAssertEqual(store.ready(for: new), [])
        try await store.download(model)
        XCTAssertEqual(store.ready(for: new), [model])
        XCTAssertFalse(store.isInstalled(new))
        try await store.download(new)
        XCTAssertEqual(store.ready(for: new), [new])
    }

    func testServerErrorsAreClear() async throws {
        FakeServer.change { $0.status = 404 }
        do {
            try await store.download(model)
            XCTFail("Nothing was thrown")
        } catch { XCTAssertEqual(error as? ModelStoreError, .server(404)) }
        FakeServer.change { $0.status = 200; $0.files["tokenizer.json"] = nil }
        do {
            try await store.download(model)
            XCTFail("Nothing was thrown")
        } catch { XCTAssertEqual(error as? ModelStoreError, .changedOnServer) }
    }

    func testPathsCannotLeaveTheFolder() {
        for good in ["a", "a/b.json", "a b/c", "..a/b"] { XCTAssertTrue(ModelFileList.isSafe(good), good) }
        for bad in ["", "/a", "../a", "a/../../b", "a//b", "a/.", "a\\b"] { XCTAssertFalse(ModelFileList.isSafe(bad), bad) }
    }

    func testTheCatalogueIsComplete() {
        XCTAssertEqual(SpeechModel.all.map(\.id), ["best", "multilingual", "small", "hinglish"])
        XCTAssertEqual(SpeechModel.best.parts, [.multilingual, .apex])
        XCTAssertTrue(SpeechModel.best.parts.allSatisfy { $0.share != nil })
        XCTAssertNil(SpeechModel.multilingual.share)
        XCTAssertEqual(SpeechModel.small.parts, [.small])
        for model in (SpeechModel.all + [.speakers, .tiny]).flatMap(\.parts) {
            XCTAssertFalse(model.sources.isEmpty)
            XCTAssertGreaterThan(model.downloadSize, 1_000_000)
            for source in model.sources { XCTAssertEqual(source.revision.count, 40) }
        }
        XCTAssertTrue(SpeechModel.speakers.credit.contains("CC BY 4.0"))
    }
}
