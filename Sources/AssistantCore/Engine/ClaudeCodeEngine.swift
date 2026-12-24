import Foundation
import Security

/// Runs the user's own Claude Code, with the sign-in they made in it. The flags, environment names and
/// event formats live only here and in `ClaudeStream`.
public struct ClaudeCodeEngine: Engine {
    public struct Options: Sendable {
        /// Chosen by the user, or a stand-in for tests.
        public var program: URL?
        public var configFolder: String?
        /// Turned off only by tests, which run a program Anthropic didn't sign.
        public var checksSignature = true
        public var extraEnvironment: [String: String] = [:]
        public init(program: URL? = nil, configFolder: String? = nil) {
            self.program = program; self.configFolder = configFolder
        }
    }

    public let id = EngineID.claudeCode
    private let options: @Sendable () -> Options

    /// The first version that knows every flag below. `--permission-prompts` came last, in 2.1.259.
    static let oldest = [2, 1, 259]
    static let newestTested = [2, 1, 357]

    public init(options: @escaping @Sendable () -> Options) { self.options = options }

    // MARK: Finding it and checking the sign-in

    public func probe() async -> EngineProbe {
        var first: EngineProbe?
        // An old or broken copy in one place doesn't hide a good one in another.
        for place in usualPlaces() {
            let probe = await look(at: await ShellPath.behindShim(place))
            if Self.canBeUsed(probe) { return await withSignIn(probe) }
            first = first ?? probe
        }
        if options().program == nil, let program = await ShellPath.find("claude") {
            let probe = await look(at: await ShellPath.behindShim(program))
            if Self.canBeUsed(probe) { return await withSignIn(probe) }
            first = first ?? probe
        }
        guard let first else { return .missing }
        return first.version == nil ? first : await withSignIn(first)
    }

    private static func canBeUsed(_ probe: EngineProbe) -> Bool { probe.version != nil && probe.fit != .tooOld }

    private func withSignIn(_ probe: EngineProbe) async -> EngineProbe {
        guard let program = probe.program else { return probe }
        var result = probe
        result.signIn = await signIn(program)
        return result
    }

    /// Whose it is and which version, before anything else is asked of it.
    private func look(at program: URL) async -> EngineProbe {
        if options().checksSignature {
            // Before the first time it's run, not only before a step.
            do { try CodeSignature.check(program, team: "Q6L2SF6YDW", name: "Claude Code") } catch {
                return EngineProbe(program: program, version: nil, fit: .tested, signIn: .unknown(Self.words(of: error)))
            }
        }
        let version = try? await Command.run(program.path, ["--version"], environment: environment(program))
        guard let version, version.succeeded,
              let number = version.output.firstMatch(of: /(\d+)\.(\d+)\.(\d+)/) else {
            return EngineProbe(program: program, version: nil, fit: .tested,
                               signIn: .unknown("Claude Code didn't say which version it is."))
        }
        let parts = [number.1, number.2, number.3].compactMap { Int($0) }
        let fit: EngineProbe.Fit = parts.lexicographicallyPrecedes(Self.oldest) ? .tooOld
            : Self.newestTested.lexicographicallyPrecedes(parts) ? .newer : .tested
        return EngineProbe(program: program, version: String(number.0), fit: fit, signIn: .signedOut)
    }

    private static func words(of error: any Error) -> String {
        if case .notAllowed(let reason)? = error as? RunFailure { return reason }
        return error.localizedDescription
    }

    private func signIn(_ program: URL) async -> EngineProbe.SignIn {
        // Right after the Mac wakes, or while it's busy, the first answer can take too long.
        for patience in [20.0, 40] {
            if let result = try? await Command.run(program.path, ["auth", "status"], environment: environment(program), timeout: patience),
               let start = result.output.firstIndex(of: "{"),
               let status = try? JSONSerialization.jsonObject(with: Data(result.output[start...].utf8)) as? [String: Any] {
                return Self.signIn(from: status)
            }
        }
        return .unknown("Claude Code didn't answer when asked who is signed in.")
    }

    static func signIn(from status: [String: Any]) -> EngineProbe.SignIn {
        let method = status["authMethod"] as? String ?? "none"
        if status["loggedIn"] as? Bool != true || method == "none" { return .signedOut }
        let otherWays: Set<String> = ["api_key", "api_key_helper", "oauth_token", "third_party"]
        if otherWays.contains(method) || (status["apiProvider"] as? String ?? "firstParty") != "firstParty" {
            return .notSubscription(method)
        }
        return .subscription(expires: ClaudeStream.date(status["loginExpiresAt"])
            ?? (status["loginExpiresAt"] as? String).flatMap { try? Date($0, strategy: .iso8601) })
    }

    /// An app opened from Finder doesn't get the shell's PATH, so the usual places are tried first. Only when none
    /// of them has a good copy is the shell asked, which also finds nvm, fnm, Volta, mise, asdf, pnpm and Bun.
    private func usualPlaces() -> [URL] {
        let home = NSHomeDirectory()
        let places = options().program.map { [$0] } ?? [
            "\(home)/.local/bin/claude", "/opt/homebrew/bin/claude", "/usr/local/bin/claude", "\(home)/.claude/local/claude"
        ].map { URL(fileURLWithPath: $0) }
        return places.filter { FileManager.default.isExecutableFile(atPath: $0.path) }
    }

    // MARK: Running a step

    static func tools(for access: Access) -> [String] {
        switch access {
        case .nothing: []
        case .readProject: ["Read", "Grep", "Glob"]
        case .editCopy: ["Read", "Grep", "Glob", "Edit", "Write"]
        }
    }

    static func arguments(for spec: RunSpec, folder: URL) -> [String] {
        var list = ["-p", "--output-format", "stream-json", "--verbose",
                    // No commands, no web, and no settings, hooks or helpers from the repository or the user.
                    "--restricted", "--strict-mcp-config", "--disable-slash-commands", "--no-chrome",
                    "--tools", tools(for: spec.access).joined(separator: ","),
                    "--disallowedTools", "mcp__*",
                    "--permission-mode", spec.access == .editCopy ? "acceptEdits" : "dontAsk",
                    "--permission-prompts", "none",
                    "--settings", folder.appendingPathComponent("settings.json").path,
                    "--append-system-prompt-file", folder.appendingPathComponent("rules.md").path,
                    "--max-turns", String(spec.maxTurns),
                    // The only sign of life while a long answer is being written.
                    "--include-partial-messages"]
        if let schema = spec.schema { list += ["--json-schema", schema] }
        if let model = spec.model { list += ["--model", model] }
        switch spec.conversation {
        case .new(let id): list += ["--session-id", id]
        case .resume(let id): list += ["--resume", id]
        case .oneOff: list += ["--no-session-persistence"]
        }
        if !spec.extraFolders.isEmpty { list += ["--add-dir"] + spec.extraFolders }
        return list
    }

    static func settings(for spec: RunSpec) throws -> Data {
        var blocked = spec.blockedFiles.flatMap { pattern in
            (spec.access == .editCopy ? ["Read", "Edit"] : ["Read"]).map { "\($0)(//**/\(pattern))" }
        }
        // Whatever the project's list says: a changed link to the repository could make Git run a program.
        if spec.access == .editCopy { blocked += ["Edit(//**/.git)", "Edit(//**/.git/**)"] }
        return try JSONSerialization.data(withJSONObject: [
            "disableAllHooks": true,
            // Without this, our run could apply the 30-day clean-up to the user's own conversations.
            "cleanupPeriodDays": 3650,
            "permissions": ["blockReadsOutsideWorkingDirectories": true, "deny": blocked]
        ] as [String: Any], options: [.prettyPrinted, .sortedKeys])
    }

    private func environment(_ program: URL) -> [String: String] {
        let options = options()
        var result = RunEnvironment.base(program: program)
        result["CLAUDE_CONFIG_DIR"] = options.configFolder
        result["CLAUDE_CODE_DISABLE_AUTO_MEMORY"] = "1"
        result["CLAUDE_CODE_DISABLE_CLAUDE_MDS"] = "1"
        result["CLAUDE_CODE_DISABLE_ARTIFACT"] = "1"
        result["ENABLE_CLAUDEAI_MCP_SERVERS"] = "false"
        result["CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC"] = "1"
        result.merge(options.extraEnvironment) { _, new in new }
        return result
    }

    public func launch(_ spec: RunSpec, folder: URL, probe: EngineProbe) async throws -> RunHandle {
        guard let program = probe.program else { throw RunFailure.notInstalled }
        if options().checksSignature { try CodeSignature.check(program, team: "Q6L2SF6YDW", name: "Claude Code") }
        try AppPaths.writePrivate(Data(spec.prompt.utf8), to: folder.appendingPathComponent("prompt.md"))
        try AppPaths.writePrivate(Data(spec.rules.utf8), to: folder.appendingPathComponent("rules.md"))
        try AppPaths.writePrivate(Self.settings(for: spec), to: folder.appendingPathComponent("settings.json"))
        let child = try ChildProcess.start(
            program, arguments: Self.arguments(for: spec, folder: folder), environment: environment(program),
            folder: URL(fileURLWithPath: spec.workingFolder, isDirectory: true),
            // Client text goes in here and not in an argument, so it never shows in the Mac's process list.
            input: folder.appendingPathComponent("prompt.md"),
            output: folder.appendingPathComponent("stream.jsonl"), errors: folder.appendingPathComponent("stderr.log"),
            note: folder.appendingPathComponent(processNote))
        return follow(spec, folder: folder, mark: child.mark,
                      isRunning: { child.exitCode == nil }, exitCode: { child.exitCode })
    }

    public func reattach(_ spec: RunSpec, folder: URL, process: ProcessMark?) async -> RunHandle? {
        let alive = process.map(ChildProcess.isRunning) ?? false
        guard alive || StreamFollower.hasLine(with: ["\"type\":\"result\""], in: folder) else { return nil }
        return follow(spec, folder: folder, mark: process,
                      isRunning: { process.map(ChildProcess.isRunning) ?? false }, exitCode: { nil })
    }

    private func follow(_ spec: RunSpec, folder: URL, mark: ProcessMark?, isRunning: @escaping @Sendable () -> Bool,
                        exitCode: @escaping @Sendable () -> Int32?) -> RunHandle {
        let stopped = Flag()
        let end: @Sendable () -> Void = { if let mark { ChildProcess.stop(mark) } }
        let events = StreamFollower(
            output: folder.appendingPathComponent("stream.jsonl"), errors: folder.appendingPathComponent("stderr.log"),
            timeout: spec.timeout, quietTimeout: spec.quietTimeout, isRunning: isRunning, exitCode: exitCode,
            wasStopped: { stopped.isSet }, stop: end, kill: { if let mark { ChildProcess.kill(mark) } }
        ).follow {
            ClaudeStream(allowedTools: Set(Self.tools(for: spec.access)), wantsJSON: spec.schema != nil,
                         projectFolder: spec.workingFolder)
        }
        return RunHandle(process: mark, events: events, stop: { stopped.set(); end() })
    }

    // MARK: Conversations

    private var configFolder: URL {
        URL(fileURLWithPath: options().configFolder ?? NSHomeDirectory() + "/.claude", isDirectory: true)
    }

    /// Checks only that the file is there. Its format is Claude Code's own business.
    private func transcripts(of conversation: String) -> [URL] {
        guard UUID(uuidString: conversation) != nil else { return [] }
        let folders = (try? FileManager.default.contentsOfDirectory(
            at: configFolder.appendingPathComponent("projects", isDirectory: true), includingPropertiesForKeys: nil)) ?? []
        return folders.map { $0.appendingPathComponent("\(conversation).jsonl") }
            .filter { FileManager.default.fileExists(atPath: $0.path) }
    }
    public func canResume(_ conversation: String) async -> Bool { !transcripts(of: conversation).isEmpty }
    /// By exact id, so the user's own conversations are never touched.
    public func forget(_ conversation: String) async {
        for file in transcripts(of: conversation) {
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: file.deletingPathExtension())
        }
        guard UUID(uuidString: conversation) != nil else { return }
        // Claude Code keeps copies of the files a conversation edited, and notes of its own, in folders beside it.
        for name in ["file-history", "session-env"] {
            try? FileManager.default.removeItem(at: configFolder.appendingPathComponent(name).appendingPathComponent(conversation))
        }
    }
}

enum CodeSignature {
    private static let known = KnownFiles()

    /// Refuses a program with the right name from someone else. A script, as npm installs, has no
    /// signature to check, so only programs that carry one are compared. Checked again whenever the file changes.
    static func check(_ program: URL, team: String, name: String) throws {
        let real = program.resolvingSymlinksInPath()
        let facts = try? FileManager.default.attributesOfItem(atPath: real.path)
        let stamp = "\(team) \(real.path) \(facts?[.size] ?? 0) \(facts?[.modificationDate] ?? 0) \(facts?[.systemFileNumber] ?? 0)"
        if known.contains(stamp) { return }
        try compare(real, program: program, team: team, name: name)
        known.add(stamp)
    }

    private final class KnownFiles: @unchecked Sendable {
        private let lock = NSLock()
        private var stamps: Set<String> = []
        func contains(_ stamp: String) -> Bool { lock.withLock { stamps.contains(stamp) } }
        func add(_ stamp: String) { lock.withLock { _ = stamps.insert(stamp) } }
    }

    private static func compare(_ real: URL, program: URL, team: String, name: String) throws {
        guard let handle = try? FileHandle(forReadingFrom: real), let start = try? handle.read(upToCount: 2) else { return }
        try? handle.close()
        if start == Data("#!".utf8) { return }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(real as CFURL, [], &code) == errSecSuccess, let code else { return }
        var requirement: SecRequirement?
        let rule = "anchor apple generic and certificate leaf[subject.OU] = \"\(team)\""
        guard SecRequirementCreateWithString(rule as CFString, [], &requirement) == errSecSuccess,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSDoNotValidateResources), requirement) == errSecSuccess
        else {
            throw RunFailure.notAllowed(
                "The \(name) at \(program.path) isn't signed by its maker, so it wasn't run. Install \(name) again.")
        }
    }
}
