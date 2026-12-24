import Foundation

/// A program that runs for as long as a connection needs it. A note says which process it is, so that one left behind by an app
/// that crashed or was forced to quit can be ended at the next launch.
public final class KeptProcess: Sendable {
    private let child: ChildProcess
    private let ended = Ended()

    private final class Ended: @unchecked Sendable {
        private let lock = NSLock()
        private var value: String?
        var words: String? { lock.withLock { value } }
        func set(_ words: String) { lock.withLock { value = words } }
    }

    /// Starts the program before this returns, so there's always something to stop.
    public init(_ program: String, _ arguments: [String], environment: [String: String], notes: URL?) throws {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("pa-\(newID())", isDirectory: true)
        try AppPaths.makePrivateFolder(scratch)
        if let notes { try AppPaths.makePrivateFolder(notes) }
        let note = notes?.appendingPathComponent(newID()), errors = scratch.appendingPathComponent("err")
        do {
            child = try ChildProcess.start(URL(fileURLWithPath: program), arguments: arguments, environment: environment, folder: scratch, input: nil,
                                           output: scratch.appendingPathComponent("out"), errors: errors, note: note)
        } catch {
            try? FileManager.default.removeItem(at: scratch)
            throw error
        }
        let child = child, ended = ended
        Task.detached {
            _ = await child.waitForExit()
            ended.set(String(decoding: (try? Data(contentsOf: errors))?.suffix(20_000) ?? Data(), as: UTF8.self))
            try? FileManager.default.removeItem(at: scratch)
            if let note { try? FileManager.default.removeItem(at: note) }
        }
    }

    /// What it said on its way out. Nil while it runs.
    public var lastWords: String? { ended.words }
    /// Asks it to end, and insists after a second.
    public func stop() { ChildProcess.stop(child.mark, patience: 1) }
    public func waitForExit() async { _ = await child.waitForExit() }

    /// Ends what the notes in this folder still stand for. A process counts only when it also began at the time in its note,
    /// because its number may belong to another program by now.
    public static func endLeftovers(in notes: URL) {
        for note in (try? FileManager.default.contentsOfDirectory(at: notes, includingPropertiesForKeys: nil)) ?? [] {
            if let mark = ChildProcess.mark(from: note), ChildProcess.isRunning(mark) { ChildProcess.stop(mark, patience: 1) }
            try? FileManager.default.removeItem(at: note)
        }
    }
}
