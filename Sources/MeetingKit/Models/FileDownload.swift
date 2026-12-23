import CryptoKit
import Foundation

/// Downloads one file, going on from where an earlier try stopped.
final class FileDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let destination: URL
    private let onBytes: @Sendable (Int64) -> Void
    private let lock = NSLock()
    // Guarded by the lock until the task starts, then only touched on the session's one delegate thread.
    private var continuation: CheckedContinuation<Void, Error>?
    private var file: FileHandle?
    private var failure: Error?
    private var resumedFrom: Int64 = 0

    private init(destination: URL, onBytes: @escaping @Sendable (Int64) -> Void) {
        self.destination = destination
        self.onBytes = onBytes
    }

    /// - Parameter onBytes: called with the number of bytes that are on disk so far.
    static func run(
        _ url: URL,
        to destination: URL,
        configuration: URLSessionConfiguration,
        onBytes: @escaping @Sendable (Int64) -> Void
    ) async throws {
        let download = FileDownload(destination: destination, onBytes: onBytes)
        let session = URLSession(configuration: configuration, delegate: download, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        let task = session.dataTask(with: download.request(for: url))
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                download.lock.withLock { download.continuation = continuation }
                task.resume()
            }
        } onCancel: {
            task.cancel()
        }
    }

    private func request(for url: URL) -> URLRequest {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        resumedFrom = Self.size(of: destination)
        if resumedFrom > 0 { request.setValue("bytes=\(resumedFrom)-", forHTTPHeaderField: "Range") }
        // Without this, small text files arrive compressed and a range would mean something else.
        request.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        return request
    }

    static func size(of url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }

    // MARK: URLSession

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        // Large files are kept on another host. The range has to go along, and nothing but https will do.
        guard request.url?.scheme == "https" else {
            failure = ModelStoreError.server(response.statusCode)
            completionHandler(nil)
            return
        }
        var request = request
        for header in ["Range", "Accept-Encoding"] {
            request.setValue(task.originalRequest?.value(forHTTPHeaderField: header), forHTTPHeaderField: header)
        }
        completionHandler(request)
    }

    func urlSession(
        _ session: URLSession,
        dataTask: URLSessionDataTask,
        didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        do {
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            switch status {
            case 206 where resumedFrom > 0:
                let range = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Range") ?? ""
                guard range.hasPrefix("bytes \(resumedFrom)-") else { throw ModelStoreError.server(status) }
            case 200:
                // The server sent everything, so start the file again.
                resumedFrom = 0
                FileManager.default.createFile(atPath: destination.path, contents: nil)
            case 416:
                // What's on disk doesn't fit the file. The next try starts clean.
                try? FileManager.default.removeItem(at: destination)
                throw ModelStoreError.server(status)
            default:
                throw ModelStoreError.server(status)
            }
            let file = try FileHandle(forWritingTo: destination)
            try file.seekToEnd()
            self.file = file
            completionHandler(.allow)
        } catch {
            failure = error
            completionHandler(.cancel)
        }
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard failure == nil, let file else { return }
        do {
            try file.write(contentsOf: data)
            resumedFrom += Int64(data.count)
            onBytes(resumedFrom)
        } catch {
            failure = error
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        try? file?.close()
        file = nil
        let continuation = lock.withLock {
            defer { self.continuation = nil }
            return self.continuation
        }
        if let failure {
            continuation?.resume(throwing: failure)
        } else if let error {
            let wasCancelled = (error as? URLError)?.code == .cancelled
            continuation?.resume(throwing: wasCancelled ? CancellationError() : error)
        } else {
            continuation?.resume()
        }
    }
}

enum FileChecksum {
    static func matches(_ expected: ModelFile.Checksum, file url: URL, size: Int64) throws -> Bool {
        switch expected {
        case .sha256(let hex):
            return try digest(url, SHA256()) == hex
        case .gitBlob(let hex):
            var hash = Insecure.SHA1()
            hash.update(data: Data("blob \(size)\0".utf8))
            return try digest(url, hash) == hex
        }
    }

    private static func digest<Hash: HashFunction>(_ url: URL, _ start: Hash) throws -> String {
        var hash = start
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        while try autoreleasepool(invoking: {
            guard let block = try file.read(upToCount: 4 * 1_024 * 1_024), !block.isEmpty else { return false }
            hash.update(data: block)
            return true
        }) {}
        return hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}
