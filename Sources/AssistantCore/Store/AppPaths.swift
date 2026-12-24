import Darwin
import Foundation

/// Where the app keeps its data. All of it is outside every project folder (INP-4).
public struct AppPaths: Sendable, Hashable {
    public let root: URL

    public init(root: URL) throws {
        self.root = root.standardizedFileURL
        for folder in [root, backups, requests, runs, empty, meetings, models, worktrees, guides, databases] {
            try Self.makePrivateFolder(folder)
        }
    }

    public static func standard() throws -> AppPaths {
        let base = try FileManager.default.url(
            for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return try AppPaths(root: moveOldData(in: base))
    }

    /// The app was called Person Assistant for its first day. What it saved then moves to the new name in one step, and a
    /// link stays at the old place, because working copies and waiting runs know their files by their whole path.
    static func moveOldData(in base: URL) throws -> URL {
        let old = base.appendingPathComponent("Person Assistant", isDirectory: true)
        let new = base.appendingPathComponent("Personal Assistant", isDirectory: true)
        let files = FileManager.default
        var isFolder: ObjCBool = false
        let isLink = (try? files.destinationOfSymbolicLink(atPath: old.path)) != nil
        guard !isLink, files.fileExists(atPath: old.path, isDirectory: &isFolder), isFolder.boolValue,
              !files.fileExists(atPath: new.path) else { return new }
        // Never under an app that's still writing to it, such as a recording that's on.
        let lock = Darwin.open(old.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        defer { if lock >= 0 { close(lock) } }
        guard lock >= 0, flock(lock, LOCK_EX | LOCK_NB) == 0 else {
            throw AssistantError("The app under its old name, Person Assistant, is still open. Quit it, then open Personal Assistant again. "
                                 + "Your data moves over by itself.")
        }
        try files.moveItem(at: old, to: new)
        try? files.createSymbolicLink(at: old, withDestinationURL: new)
        return new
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

    /// The lists of tables of connected databases. No rows, and nothing about how they're connected.
    public var databases: URL { root.appendingPathComponent("databases", isDirectory: true) }
    /// The folder with a project's list of tables, which the engine may read.
    func tables(of project: RowID) -> URL { databases.appendingPathComponent(project, isDirectory: true) }
    /// The same list for the app itself.
    func outline(of project: RowID) -> URL { databases.appendingPathComponent("\(project).json") }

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

    /// Keeps the data folder for one program at a time. Two on the same data would start the same runs twice. It uses the
    /// file the app locks, and lets go when the value it returns does.
    public func claim() throws -> DataLock {
        let handle = Darwin.open(root.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard handle >= 0 else { throw AssistantError("The data folder can't be used: \(String(cString: strerror(errno))).") }
        guard flock(handle, LOCK_EX | LOCK_NB) == 0 else {
            close(handle)
            throw AssistantError("Personal Assistant is open on the same data. Quit it first, or use another folder with --data.")
        }
        return DataLock(handle: handle)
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

/// Holds the data folder until it goes away.
public final class DataLock: Sendable {
    private let handle: Int32
    fileprivate init(handle: Int32) { self.handle = handle }
    deinit { close(handle) }
}
