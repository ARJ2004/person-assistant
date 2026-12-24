import Darwin
import Foundation

/// What the user's own terminal knows and an app opened from Finder doesn't. Tools such as nvm, fnm and mise are
/// usually set up in a file that only an interactive shell reads.
enum ShellPath {
    private static let known = Known()
    /// Starting an interactive shell can take a second or more, so its answers are kept for a while.
    private static let keepsFor = 600.0

    /// Where a program is, when it isn't in one of the usual places.
    static func find(_ name: String) async -> URL? {
        if let found = known.program(name, newerThan: keepsFor) { return found }
        // The user's own shell first. zsh too, because it's what most install guides for the Mac set up.
        for shell in shell == "/bin/zsh" ? [shell] : [shell, "/bin/zsh"] {
            let path = await ask("command -v \(name)", shell)?.split(whereSeparator: \.isNewline).map(String.init).last {
                $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0)
            }
            guard let path else { continue }
            known.save(URL(fileURLWithPath: path), as: name)
            return URL(fileURLWithPath: path)
        }
        return nil
    }

    /// The folders the user's terminal looks for programs in. Nil when the shell doesn't say.
    static func folders() async -> String? {
        if let path = known.folders(newerThan: keepsFor) { return path }
        let mark = "personal-assistant-path:"
        guard let output = await ask("echo \"\(mark)$PATH\"", shell), let start = output.range(of: mark, options: .backwards)?.upperBound else { return nil }
        let path = String(output[start...].prefix { !$0.isNewline })
        guard path.contains("/") else { return nil }
        known.save(folders: path)
        return path
    }

    static func forget() { known.forget() }

    /// Volta and mise put a program of their own under each name, which then starts the real one. The real one is
    /// what gets checked and run.
    static func behindShim(_ program: URL) async -> URL {
        let real = program.resolvingSymlinksInPath()
        let manager: URL
        switch real.lastPathComponent {
        case "volta-shim": manager = real.deletingLastPathComponent().appendingPathComponent("volta")
        case "mise": manager = real
        default: return program
        }
        guard program.lastPathComponent != real.lastPathComponent,
              let result = try? await Command.run(manager.path, ["which", program.lastPathComponent],
                                                  environment: RunEnvironment.base(program: program), timeout: 8), result.succeeded else { return program }
        let path = result.output.split(whereSeparator: \.isNewline).map(String.init).last {
            $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0)
        }
        return path.map { URL(fileURLWithPath: $0) } ?? program
    }

    private static func ask(_ question: String, _ shell: String) async -> String? {
        (try? await Command.run(shell, ["-lic", question], timeout: 8))?.output
    }

    /// The shell set for this user, when it's one that takes these options.
    private static var shell: String {
        guard let user = getpwuid(getuid()), let name = user.pointee.pw_shell else { return "/bin/zsh" }
        let path = String(cString: name)
        return ["zsh", "bash", "fish"].contains((path as NSString).lastPathComponent) && FileManager.default.isExecutableFile(atPath: path)
            ? path : "/bin/zsh"
    }

    private final class Known: @unchecked Sendable {
        private let lock = NSLock()
        private var programs: [String: (URL, Date)] = [:]
        private var path: (String, Date)?

        func program(_ name: String, newerThan age: Double) -> URL? {
            guard let (url, saved) = lock.withLock({ programs[name] }), abs(saved.timeIntervalSinceNow) < age,
                  FileManager.default.isExecutableFile(atPath: url.path) else { return nil }
            return url
        }
        func folders(newerThan age: Double) -> String? {
            guard let (text, saved) = lock.withLock({ path }), abs(saved.timeIntervalSinceNow) < age else { return nil }
            return text
        }
        func save(_ url: URL, as name: String) { lock.withLock { programs[name] = (url, Date()) } }
        func save(folders: String) { lock.withLock { path = (folders, Date()) } }
        func forget() { lock.withLock { programs = [:]; path = nil } }
    }
}
