import Darwin
import Foundation

/// Starts a program directly, with no shell, in a process group of its own. Output goes straight to
/// files, so a run keeps its result even if the app goes away (D6).
struct ChildProcess: Sendable {
    let mark: ProcessMark
    private let exit: ExitBox

    static func start(_ program: URL, arguments: [String], environment: [String: String], folder: URL,
                      input: URL?, output: URL, errors: URL) throws -> ChildProcess {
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
        // Nothing the app has open, such as its database, reaches the child.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP | POSIX_SPAWN_CLOEXEC_DEFAULT))

        var argv: [UnsafeMutablePointer<CChar>?] = ([program.path] + arguments).map { strdup($0) } + [nil]
        var envp: [UnsafeMutablePointer<CChar>?] = environment.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer { (argv + envp).forEach { free($0) } }

        var pid: pid_t = 0
        let code = posix_spawn(&pid, program.path, &actions, &attributes, &argv, &envp)
        guard code == 0 else {
            throw RunFailure.crashed("\(program.lastPathComponent) couldn't be started: \(String(cString: strerror(code)))")
        }
        let box = ExitBox()
        let child = pid
        Thread.detachNewThread {
            var status: Int32 = 0
            while waitpid(child, &status, 0) == -1 && errno == EINTR {}
            box.finish((status & 0x7f) == 0 ? (status >> 8) & 0xff : 128 + (status & 0x7f))
        }
        return ChildProcess(mark: ProcessMark(pid: pid, startedAt: startTime(of: pid) ?? 0), exit: box)
    }

    /// The exit code once it has ended.
    var exitCode: Int32? { exit.code }

    /// Asks it to stop, then insists.
    static func stop(_ mark: ProcessMark) {
        guard isRunning(mark) else { return }
        kill(-mark.pid, SIGINT)
        DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
            guard isRunning(mark) else { return }
            kill(-mark.pid, SIGTERM)
            DispatchQueue.global().asyncAfter(deadline: .now() + 5) {
                if isRunning(mark) { kill(-mark.pid, SIGKILL) }
            }
        }
    }

    static func isRunning(_ mark: ProcessMark) -> Bool {
        guard let started = startTime(of: mark.pid) else { return false }
        return mark.startedAt == 0 || started == mark.startedAt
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
        var code: Int32? { lock.withLock { value } }
        func finish(_ code: Int32) { lock.withLock { value = code } }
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
    /// Runs a program to its end. Returns exit code 124 when it takes too long.
    public static func run(_ program: String, _ arguments: [String], folder: URL? = nil,
                           environment: [String: String]? = nil, timeout: Double = 20) async throws -> CommandResult {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("pa-\(newID())", isDirectory: true)
        try AppPaths.makePrivateFolder(scratch)
        defer { try? FileManager.default.removeItem(at: scratch) }
        let output = scratch.appendingPathComponent("out"), errors = scratch.appendingPathComponent("err")
        let began = Date()
        let child = try ChildProcess.start(
            URL(fileURLWithPath: program), arguments: arguments, environment: environment ?? RunEnvironment.base(),
            folder: folder ?? scratch, input: nil, output: output, errors: errors)
        var code = child.exitCode
        while code == nil {
            if Date().timeIntervalSince(began) > timeout || Task.isCancelled {
                ChildProcess.stop(child.mark)
                code = 124
                break
            }
            try? await Task.sleep(for: .milliseconds(20))
            code = child.exitCode
        }
        return CommandResult(exitCode: code ?? 124, output: read(output), errors: read(errors),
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
        if let program {
            // npm installs are scripts that need the node beside them or the one from Homebrew.
            path = [program.deletingLastPathComponent().path, "/opt/homebrew/bin", "/usr/local/bin"] + path
        }
        result["PATH"] = path.joined(separator: ":")
        return result
    }
}
