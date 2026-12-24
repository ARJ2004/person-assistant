import Darwin
import Foundation

/// Starts a program directly, with no shell, in a process group of its own. Output goes straight to
/// files, so a run keeps its result even if the app goes away (D6).
struct ChildProcess: Sendable {
    let mark: ProcessMark
    private let exit: ExitBox

    /// `note` is a file that gets the process's mark at once, for an app that ends before it saves its own record.
    static func start(_ program: URL, arguments: [String], environment: [String: String], folder: URL,
                      input: URL?, output: URL, errors: URL, note: URL? = nil) throws -> ChildProcess {
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, 0, input?.path ?? "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, 1, output.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        if errors == output {
            posix_spawn_file_actions_adddup2(&actions, 1, 2)
        } else {
            posix_spawn_file_actions_addopen(&actions, 2, errors.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        }
        posix_spawn_file_actions_addchdir_np(&actions, folder.path)

        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        posix_spawnattr_setpgroup(&attributes, 0)
        // macOS blocks most signals on the threads Swift's tasks run on, and a child starts with its parent's
        // choice. Without this, a run would never hear that it was asked to stop.
        var none = sigset_t(), all = sigset_t()
        sigemptyset(&none)
        sigfillset(&all)
        sigdelset(&all, SIGKILL)
        sigdelset(&all, SIGSTOP)
        posix_spawnattr_setsigmask(&attributes, &none)
        posix_spawnattr_setsigdefault(&attributes, &all)
        // Nothing the app has open, such as its database, reaches the child.
        let flags = POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF
        posix_spawnattr_setflags(&attributes, Int16(flags))

        var argv: [UnsafeMutablePointer<CChar>?] = ([program.path] + arguments).map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        var pid: pid_t = 0
        let code = posix_spawn(&pid, program.path, &actions, &attributes, &argv, &envp)
        guard code == 0 else {
            throw RunFailure.crashed("\(program.lastPathComponent) couldn't be started: \(String(cString: strerror(code)))")
        }
        let mark = ProcessMark(pid: pid, startedAt: startTime(of: pid) ?? 0)
        if let note { try? Data("\(mark.pid) \(mark.startedAt)".utf8).write(to: note) }
        let box = ExitBox()
        Thread.detachNewThread {
            var status: Int32 = 0
            while waitpid(mark.pid, &status, 0) == -1 && errno == EINTR {}
            box.finish((status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f))
        }
        return ChildProcess(mark: mark, exit: box)
    }

    /// The exit code once it has ended.
    var exitCode: Int32? { exit.code }
    func waitForExit() async -> Int32 { await exit.wait() }

    static func mark(from note: URL) -> ProcessMark? {
        guard let parts = (try? String(contentsOf: note, encoding: .utf8))?.split(separator: " "), parts.count == 2,
              let pid = Int32(parts[0]), let started = Int64(parts[1]) else { return nil }
        return ProcessMark(pid: pid, startedAt: started)
    }

    /// Asks it to stop, then insists. `patience` is the wait before each harder try.
    static func stop(_ mark: ProcessMark, patience: Double = 5) {
        guard signal(mark, SIGINT) else { return }
        DispatchQueue.global().asyncAfter(deadline: .now() + patience) {
            guard signal(mark, SIGTERM) else { return }
            DispatchQueue.global().asyncAfter(deadline: .now() + patience) { _ = signal(mark, SIGKILL) }
        }
    }

    /// Ends it now, with no chance to do anything more.
    static func kill(_ mark: ProcessMark) { _ = signal(mark, SIGKILL) }

    /// Reaches the whole group, so programs it started go too. False when nothing is left to reach, or when
    /// the number belongs to another program by now.
    private static func signal(_ mark: ProcessMark, _ number: Int32) -> Bool {
        if let started = startTime(of: mark.pid), started != mark.startedAt { return false }
        return Darwin.kill(-mark.pid, number) == 0
    }

    static func isRunning(_ mark: ProcessMark) -> Bool {
        mark.startedAt != 0 && startTime(of: mark.pid) == mark.startedAt
    }

    private static func startTime(of pid: pid_t) -> Int64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size, info.pbi_status != UInt32(SZOMB) else {
            return nil
        }
        return Int64(info.pbi_start_tvsec) * 1_000_000 + Int64(info.pbi_start_tvusec)
    }

    private final class ExitBox: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Int32?
        private var waiting: [CheckedContinuation<Int32, Never>] = []
        var code: Int32? { lock.withLock { value } }
        func finish(_ code: Int32) {
            let list = lock.withLock {
                value = code
                defer { waiting = [] }
                return waiting
            }
            for item in list { item.resume(returning: code) }
        }
        func wait() async -> Int32 {
            await withCheckedContinuation { continuation in
                let done: Int32? = lock.withLock {
                    if value == nil { waiting.append(continuation) }
                    return value
                }
                if let done { continuation.resume(returning: done) }
            }
        }
    }
}

/// Short commands the app itself runs, such as git and version checks.
public struct CommandResult: Sendable {
    public var exitCode: Int32
    public var output: String
    public var errors: String
    public var seconds: Double
    public var succeeded: Bool { exitCode == 0 }
}

public enum Command {
    /// Runs a program to its end. Returns exit code 124 when it takes too long or the task is cancelled, and by then
    /// the program is gone. With `joinsErrors`, both kinds of output come back in `output`, in the order they came.
    /// With `endsLeftovers`, anything it left running in the background goes too.
    public static func run(_ program: String, _ arguments: [String], folder: URL? = nil, environment: [String: String]? = nil,
                           timeout: Double = 20, joinsErrors: Bool = false, endsLeftovers: Bool = false) async throws -> CommandResult {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("pa-\(newID())", isDirectory: true)
        try AppPaths.makePrivateFolder(scratch)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let output = scratch.appendingPathComponent("out")
        let errors = joinsErrors ? output : scratch.appendingPathComponent("err")
        let began = Date()
        let child = try ChildProcess.start(
            URL(fileURLWithPath: program), arguments: arguments, environment: environment ?? RunEnvironment.base(),
            folder: folder ?? scratch, input: nil, output: output, errors: errors)
        let cutOff = Flag()
        let end: @Sendable () -> Void = { cutOff.set(); ChildProcess.stop(child.mark, patience: 1) }
        let timer = Task.detached {
            try await Task.sleep(for: .seconds(timeout))
            end()
        }
        let code = await withTaskCancellationHandler { await child.waitForExit() } onCancel: { end() }
        timer.cancel()
        if endsLeftovers { ChildProcess.kill(child.mark) }
        return CommandResult(exitCode: cutOff.isSet ? 124 : code, output: read(output), errors: joinsErrors ? "" : read(errors),
                             seconds: Date().timeIntervalSince(began))
    }

    private static func read(_ url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        return String(decoding: (try? handle.read(upToCount: 8_000_000)) ?? Data(), as: UTF8.self)
    }
}

enum RunEnvironment {
    /// A list of what's allowed, not of what's removed, so a new key variable can't slip through (ENG-5).
    static func base(program: URL? = nil) -> [String: String] {
        let own = ProcessInfo.processInfo.environment
        var result: [String: String] = [:]
        for name in ["HOME", "USER", "LOGNAME", "TMPDIR", "LANG"] { result[name] = own[name] }
        if result["HOME"] == nil { result["HOME"] = NSHomeDirectory() }
        if result["LANG"] == nil { result["LANG"] = "en_US.UTF-8" }
        var path = ["/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        let home = result["HOME"] ?? NSHomeDirectory()
        if let program {
            // npm installs are scripts that need the node beside them, from Homebrew or from a version manager.
            path = [program.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin"] + path
                + ["\(home)/.volta/bin", "\(home)/.local/share/mise/shims", "\(home)/.asdf/shims"]
        }
        result["PATH"] = path.joined(separator: ":")
        return result
    }
}
