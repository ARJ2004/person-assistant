import Foundation

/// Runs the user's own Codex with their ChatGPT sign-in. Codex reads files by running commands in its own
/// sandbox, which stops writing and the network but not reading elsewhere on the Mac. That's weaker than
/// Claude Code's limits, so nothing starts until the user has accepted it (ENG-8).
public struct CodexEngine: Engine {
    public struct Options: Sendable {
        public var program: URL?
        public var acceptedLimits: Bool
        public var extraEnvironment: [String: String] = [:]
        public init(program: URL? = nil, acceptedLimits: Bool) {
            self.program = program; self.acceptedLimits = acceptedLimits
        }
    }

    public static let limits = """
    Codex can't change files or go online while it investigates. But it can read any file on this Mac that you \
    can, not only the project's, and it doesn't skip secret files.
    """

    public let id = EngineID.codex
    private let options: @Sendable () -> Options

    public init(options: @escaping @Sendable () -> Options) { self.options = options }

    // MARK: Finding it and checking the sign-in

    public func probe() async -> EngineProbe {
        guard let program = await find() else { return .missing }
        let environment = environment(program)
        guard let version = try? await Command.run(program.path, ["--version"], environment: environment),
              version.succeeded, let number = version.output.firstMatch(of: /(\d+)\.(\d+)\.(\d+)/) else {
            return EngineProbe(program: program, version: nil, fit: .tested,
                               signIn: .unknown("Codex didn't say which version it is."))
        }
        let minor = Int(number.2) ?? 0
        let status = try? await Command.run(program.path, ["login", "status"], environment: environment)
        return EngineProbe(program: program, version: String(number.0),
                           fit: minor < 150 && number.1 == "0" ? .tooOld : minor > 180 ? .newer : .tested,
                           signIn: Self.signIn(from: (status?.output ?? "") + (status?.errors ?? "")))
    }

    static func signIn(from text: String) -> EngineProbe.SignIn {
        let lower = text.lowercased()
        if lower.contains("not logged in") { return .signedOut }
        if lower.contains("chatgpt") { return .subscription(expires: nil) }
        if lower.contains("api key") || lower.contains("access token") { return .notSubscription("api_key") }
        return .unknown("Codex didn't answer when asked who is signed in.")
    }

    private func find() async -> URL? {
        if let chosen = options().program {
            return FileManager.default.isExecutableFile(atPath: chosen.path) ? chosen : nil
        }
        for path in ["/opt/homebrew/bin/codex", "/usr/local/bin/codex", NSHomeDirectory() + "/.local/bin/codex"]
        where FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return await ShellPath.find("codex")
    }

    private func environment(_ program: URL) -> [String: String] {
        RunEnvironment.base(program: program).merging(options().extraEnvironment) { _, new in new }
    }

    static func arguments(for spec: RunSpec, folder: URL) -> [String] {
        let shared = ["--json", "--ignore-user-config", "--ignore-rules", "--skip-git-repo-check",
                      "--web-search", "disabled"]
        var list: [String]
        if case .resume(let id) = spec.conversation {
            list = ["exec", "resume", id] + shared + ["-c", "sandbox_mode=\"read-only\""]
        } else {
            list = ["exec"] + shared + ["--sandbox", "read-only", "--no-subagents", "-C", spec.workingFolder]
            if case .oneOff = spec.conversation { list.append("--ephemeral") }
        }
        if spec.schema != nil { list += ["--output-schema", folder.appendingPathComponent("schema.json").path] }
        if let model = spec.model { list += ["--model", model] }
        for image in spec.images { list += ["--image", image] }
        return list + ["-"]
    }

    public func launch(_ spec: RunSpec, folder: URL, probe: EngineProbe) async throws -> RunHandle {
        guard let program = probe.program else { throw RunFailure.notInstalled }
        guard options().acceptedLimits else {
            throw RunFailure.notAllowed("Codex has weaker limits than Claude Code. Read and accept them in Settings first.")
        }
        guard spec.access != .editCopy else {
            throw RunFailure.notAllowed("Codex can't be kept from running commands, so it isn't used to change code.")
        }
        let prompt = "\(spec.rules)\n\n\(spec.prompt)"
        try AppPaths.writePrivate(Data(prompt.utf8), to: folder.appendingPathComponent("prompt.md"))
        if let schema = spec.schema {
            try AppPaths.writePrivate(Data(StrictSchema.convert(schema).utf8), to: folder.appendingPathComponent("schema.json"))
        }
        let child = try ChildProcess.start(
            program, arguments: Self.arguments(for: spec, folder: folder), environment: environment(program),
            folder: URL(fileURLWithPath: spec.workingFolder, isDirectory: true),
            input: folder.appendingPathComponent("prompt.md"),
            output: folder.appendingPathComponent("stream.jsonl"), errors: folder.appendingPathComponent("stderr.log"),
            note: folder.appendingPathComponent(processNote))
        return follow(spec, folder: folder, mark: child.mark,
                      isRunning: { child.exitCode == nil }, exitCode: { child.exitCode })
    }

    public func reattach(_ spec: RunSpec, folder: URL, process: ProcessMark?) async -> RunHandle? {
        let alive = process.map(ChildProcess.isRunning) ?? false
        guard alive || StreamFollower.hasLine(with: ["\"turn.completed\"", "\"turn.failed\""], in: folder) else { return nil }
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
        ).follow { CodexStream(wantsJSON: spec.schema != nil) }
        return RunHandle(process: mark, events: events, stop: { stopped.set(); end() })
    }

    private func transcripts(of conversation: String) -> [URL] {
        guard UUID(uuidString: conversation) != nil else { return [] }
        let home = options().extraEnvironment["CODEX_HOME"] ?? NSHomeDirectory() + "/.codex"
        let root = URL(fileURLWithPath: home, isDirectory: true).appendingPathComponent("sessions", isDirectory: true)
        guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil) else { return [] }
        return files.compactMap { $0 as? URL }.filter { $0.lastPathComponent.contains(conversation) }
    }
    public func canResume(_ conversation: String) async -> Bool { !transcripts(of: conversation).isEmpty }
    public func forget(_ conversation: String) async {
        for file in transcripts(of: conversation) { try? FileManager.default.removeItem(at: file) }
    }
}

/// Reads `codex exec --json`.
struct CodexStream: StreamReader {
    let wantsJSON: Bool
    private var lastMessage = ""

    init(wantsJSON: Bool) { self.wantsJSON = wantsJSON }

    mutating func read(_ line: Data) -> [RunEvent] {
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = object["type"] as? String else { return [] }
        switch type {
        case "thread.started":
            guard let id = object["thread_id"] as? String else { return [] }
            return [.started(conversation: id, version: nil), .activity("Getting started")]
        case "item.started", "item.completed":
            guard let item = object["item"] as? [String: Any] else { return [] }
            switch item["type"] as? String {
            case "agent_message":
                guard type == "item.completed", let text = item["text"] as? String else { return [] }
                let isFirst = lastMessage.isEmpty
                lastMessage = text
                return wantsJSON ? [] : [.text((isFirst ? "" : "\n\n") + text)]
            case "command_execution": return [.activity("Searching the project")]
            case "file_change": return [.activity("Editing files")]
            case "reasoning": return [.activity("Thinking it through")]
            default: return []
            }
        case "turn.completed":
            let answer = lastMessage.trimmingCharacters(in: .whitespacesAndNewlines)
            return [.finished(answer.isEmpty ? .failed(.noAnswer) : .answer(answer))]
        case "turn.failed":
            let message = (object["error"] as? [String: Any])?["message"] as? String ?? ""
            return [.finished(.failed(Self.classify(message)))]
        default:
            return []
        }
    }

    static func classify(_ text: String) -> RunFailure {
        let lower = text.lowercased()
        if lower.contains("not logged in") || lower.contains("codex login") || lower.contains("401") { return .signedOut }
        if lower.contains("usage limit") || lower.contains("limit reached") {
            return .planLimit(resets: ClaudeStream.resetTime(in: text))
        }
        if lower.contains("no rollout found") || lower.contains("thread not found") || lower.contains("no session") {
            return .conversationGone
        }
        if lower.contains("overloaded") || lower.contains("503") || lower.contains("stream disconnected") { return .serviceBusy }
        return .other(text.isEmpty ? "Codex stopped without saying why." : String(text.prefix(600)))
    }

    func failure(errors: String, exitCode: Int32?) -> RunFailure {
        let text = errors.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .crashed("Codex ended early\(exitCode.map { " with code \($0)" } ?? "").") }
        let known = Self.classify(text)
        if case .other = known { return .crashed(String(text.suffix(600))) }
        return known
    }
}

/// Codex wants every property listed as required, so optional ones become "this or null".
enum StrictSchema {
    static func convert(_ schema: String) throws -> String {
        guard let root = try JSONSerialization.jsonObject(with: Data(schema.utf8)) as? [String: Any] else { return schema }
        let data = try JSONSerialization.data(withJSONObject: tighten(root), options: [.sortedKeys])
        return String(decoding: data, as: UTF8.self)
    }

    private static func tighten(_ node: [String: Any]) -> [String: Any] {
        var result = node
        result["maxLength"] = nil
        if let items = node["items"] as? [String: Any] { result["items"] = tighten(items) }
        guard let properties = node["properties"] as? [String: [String: Any]] else { return result }
        let required = Set(node["required"] as? [String] ?? [])
        var tightened: [String: Any] = [:]
        for (name, value) in properties {
            var property = tighten(value)
            if !required.contains(name) {
                property = ["anyOf": [property, ["type": "null"]]]
            }
            tightened[name] = property
        }
        result["properties"] = tightened
        result["required"] = properties.keys.sorted()
        result["additionalProperties"] = false
        return result
    }
}
