import Foundation

/// Git, with the repository's own hooks and helpers turned off.
enum Git {
    static func run(_ arguments: [String], in folder: URL, timeout: Double = 60, usesAgent: Bool = false) async throws -> CommandResult {
        var environment = RunEnvironment.base(program: URL(fileURLWithPath: "/usr/bin/git"))
        // Lets a push use the keys the user has unlocked. Nothing else gets this.
        if usesAgent { environment["SSH_AUTH_SOCK"] = ProcessInfo.processInfo.environment["SSH_AUTH_SOCK"] }
        environment["GIT_TERMINAL_PROMPT"] = "0"
        environment["GIT_OPTIONAL_LOCKS"] = "0"
        return try await Command.run(
            "/usr/bin/git", ["-c", "core.hooksPath=/dev/null", "-c", "core.fsmonitor=false"] + arguments,
            folder: folder, environment: environment, timeout: timeout)
    }

    /// The commit, and whether there were unsaved changes. Nil outside a repository.
    static func codeState(of folder: URL) async -> String? {
        guard let head = try? await run(["rev-parse", "--short=12", "HEAD"], in: folder, timeout: 10), head.succeeded else {
            return nil
        }
        let status = try? await run(["status", "--porcelain", "--untracked-files=no"], in: folder, timeout: 20)
        let commit = head.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return (status?.output.isEmpty ?? true) ? commit : commit + "+changes"
    }

    static func branch(of folder: URL) async -> String? {
        guard let result = try? await run(["branch", "--show-current"], in: folder, timeout: 10), result.succeeded else {
            return nil
        }
        let name = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? nil : name
    }
}
