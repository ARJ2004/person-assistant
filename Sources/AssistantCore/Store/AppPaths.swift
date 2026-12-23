import Foundation

/// Where the app keeps its data. All of it is outside every project folder (INP-4).
public struct AppPaths: Sendable, Hashable {
    public let root: URL

    public init(root: URL) throws {
        self.root = root.standardizedFileURL
        for folder in [root, backups, requests, runs, empty, meetings, models, worktrees, guides] {
            try Self.makePrivateFolder(folder)
        }
    }

    public static func standard() throws -> AppPaths {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return try AppPaths(root: base.appendingPathComponent("Person Assistant", isDirectory: true))
    }

    public var database: URL { root.appendingPathComponent("assistant.sqlite") }
    public var backups: URL { root.appendingPathComponent("backups", isDirectory: true) }
    public var requests: URL { root.appendingPathComponent("requests", isDirectory: true) }
    public var runs: URL { root.appendingPathComponent("runs", isDirectory: true) }
    /// The working folder for steps that read nothing.
    public var empty: URL { root.appendingPathComponent("empty", isDirectory: true) }
    public var meetings: URL { root.appendingPathComponent("meetings", isDirectory: true) }
    public var models: URL { root.appendingPathComponent("models", isDirectory: true) }
    public var worktrees: URL { root.appendingPathComponent("worktrees", isDirectory: true) }
    /// Project guides the user chose to keep out of the repository.
    public var guides: URL { root.appendingPathComponent("guides", isDirectory: true) }

    public func originals(of request: RowID) -> URL {
        requests.appendingPathComponent(request).appendingPathComponent("originals", isDirectory: true)
    }
    /// The only folder of a request that the engine may read.
    public func material(of request: RowID) -> URL {
        requests.appendingPathComponent(request).appendingPathComponent("material", isDirectory: true)
    }
    public func run(_ id: RowID) -> URL { runs.appendingPathComponent(id, isDirectory: true) }
    public func meeting(_ id: RowID) -> URL { meetings.appendingPathComponent(id, isDirectory: true) }

    public func absolute(_ relative: String) -> URL { root.appendingPathComponent(relative) }
    public func relative(_ url: URL) -> String {
        let path = url.standardizedFileURL.path
        return path.hasPrefix(root.path + "/") ? String(path.dropFirst(root.path.count + 1)) : path
    }

    static func makePrivateFolder(_ url: URL) throws {
        try FileManager.default.createDirectory(
            at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    }

    /// Written under another name first, so a crash never leaves half a file.
    static func writePrivate(_ data: Data, to url: URL) throws {
        try makePrivateFolder(url.deletingLastPathComponent())
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
