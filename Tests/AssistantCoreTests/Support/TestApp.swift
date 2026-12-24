@testable import AssistantCore
import XCTest

/// The whole core on a folder of its own, with fake-claude as a real process in place of Claude Code.
final class TestApp: @unchecked Sendable {
    struct Step: Codable {
        var when: String
        var answer: String?
        var act: String?
        var delay: Double?
        var waitFor: String?
        var edits: [String: String]?
        var message: String?
        var once: Bool?
    }
    private struct Script: Codable {
        var signedIn: Bool?
        var method: String?
        var version: String?
        var steps: [Step]
    }
    struct Sent {
        var prompt: String
        var arguments: [String]
        var session: String
        var folder: String
        var variables: [String]
        var pid: Int32
    }
    struct GaveUp: Error { var what: String }

    let base: URL
    private(set) var root: URL
    let code: URL
    let config: URL
    let script: URL
    let log: URL
    private(set) var assistant: Assistant
    /// Stands for every project's database.
    let database = FakeDatabase()
    let secrets = MemorySecrets()
    private var copies = 0

    var store: Store { assistant.store }

    init() throws {
        base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("core-test-\(newID().prefix(8))", isDirectory: true)
        root = base.appendingPathComponent("data", isDirectory: true)
        code = base.appendingPathComponent("code", isDirectory: true)
        config = base.appendingPathComponent("claude", isDirectory: true)
        script = base.appendingPathComponent("script.json")
        log = base.appendingPathComponent("log.jsonl")
        for folder in [code, config] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        assistant = try Self.make(root, config: config, script: script, log: log, database, secrets)
        try play(Answers.steps())
    }

    static var fakeClaude: URL {
        Bundle(for: TestApp.self).bundleURL.deletingLastPathComponent().appendingPathComponent("fake-claude")
    }

    static func engine(config: URL, script: URL, log: URL) -> ClaudeCodeEngine {
        ClaudeCodeEngine {
            var options = ClaudeCodeEngine.Options(program: fakeClaude, configFolder: config.path)
            options.checksSignature = false
            options.extraEnvironment = ["FAKE_SCRIPT": script.path, "FAKE_LOG": log.path]
            return options
        }
    }
    private static func make(_ root: URL, config: URL, script: URL, log: URL, _ database: FakeDatabase, _ secrets: MemorySecrets) throws -> Assistant {
        try Assistant(paths: AppPaths(root: root), engines: [engine(config: config, script: script, log: log)], databases: database, secrets: secrets)
    }

    /// Ends every process and removes the folder.
    func close() async {
        await assistant.prepareToQuit()
        try? FileManager.default.removeItem(at: base)
    }

    // MARK: Playing a part

    func play(_ steps: [Step], signedIn: Bool = true, method: String? = nil, version: String? = nil) throws {
        for index in 0..<60 { try? FileManager.default.removeItem(atPath: script.path + ".used-\(index)") }
        try JSONEncoder().encode(Script(signedIn: signedIn, method: method, version: version, steps: steps))
            .write(to: script, options: .atomic)
    }

    /// A file that a step waits for. Opening the gate lets the run go on.
    func gate(_ name: String) -> String { base.appendingPathComponent("gate-\(name)").path }
    func open(gate name: String) { FileManager.default.createFile(atPath: gate(name), contents: nil) }

    var sent: [Sent] {
        let text = (try? String(contentsOf: log, encoding: .utf8)) ?? ""
        return text.split(separator: "\n").compactMap { line in
            guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any] else { return nil }
            return Sent(prompt: object["prompt"] as? String ?? "", arguments: object["arguments"] as? [String] ?? [],
                        session: object["session"] as? String ?? "",
                        folder: URL(fileURLWithPath: object["folder"] as? String ?? "").resolvingSymlinksInPath().path,
                        variables: object["variables"] as? [String] ?? [], pid: Int32(object["pid"] as? Int ?? 0))
        }
    }
    func sent(with words: String) -> [Sent] { sent.filter { $0.prompt.contains(words) } }

    // MARK: Projects and requests

    static let orders = """
    from db import query

    def order_total(order):
        return sum(line.amount for line in order.lines)

    def move_delivery(order, day):
        order.delivery_date = day
        order.save()
    """

    @discardableResult
    func addProject(_ name: String = "Orders Portal", words: String = "", files: [String: String]? = nil, git: Bool = false) async throws -> Project {
        let folder = code.appendingPathComponent(name.replacingOccurrences(of: " ", with: "-").lowercased(), isDirectory: true)
        for (path, text) in files ?? ["src/orders.py": Self.orders] {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        if git { try await Repository.start(folder) }
        let id = try assistant.addProject(name: name, folders: [folder], words: words)
        return try XCTUnwrap(try store.project(id))
    }

    func draft(_ text: String = Answers.words, in project: Project) throws -> RowID {
        try assistant.saveDraft(nil, text: text, project: project.id, sender: "Client", channel: "Email", receivedAt: Date())
    }
    func start(_ text: String = Answers.words, in project: Project) async throws -> RowID {
        let id = try draft(text, in: project)
        try await assistant.start(id)
        return id
    }

    func state(of id: RowID) throws -> RequestState? { try store.request(id)?.state }
    func item(_ kind: AttentionKind, of id: RowID) throws -> AttentionItem? {
        try store.attention().first { $0.requestID == id && $0.kind == kind }
    }
    func report(of id: RowID) throws -> Report { try XCTUnwrap(try store.reports(of: id).last) }

    /// Takes a new request to its first report, accepting the brief on the way.
    func reachReport(_ text: String = Answers.words, in project: Project) async throws -> RowID {
        let id = try await start(text, in: project)
        try await waitForItem(.brief, of: id)
        try await assistant.acceptBrief(of: id)
        try await waitForItem(.report, of: id)
        return id
    }
    func approve(_ id: RowID, option: Int = 0) async throws {
        try await assistant.decide(.approve, on: id, option: option, shown: report(of: id).sha256)
    }
    func answerAll(_ id: RowID, _ reply: Assistant.Reply = .init(.typed, "Only the open ones")) async throws {
        let item = try XCTUnwrap(try item(.question, of: id))
        try await assistant.answer(item.id, replies: Dictionary(
            uniqueKeysWithValues: try store.questions(ofItem: item.id).map { ($0.id, reply) }))
    }

    // MARK: Waiting

    func wait(_ what: String, seconds: Double = 20, until isTrue: () throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(seconds)
        while Date() < deadline {
            if try isTrue() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        let states = try store.requests().map { "\($0.title): \($0.state.rawValue)" }
        let items = try store.attention().map { "\($0.kind.rawValue): \($0.need) \($0.why)" }
        XCTFail("Waited too long for \(what). Requests: \(states). Items: \(items). Runs: \(try runs())")
        throw GaveUp(what: what)
    }
    @discardableResult
    func waitForItem(_ kind: AttentionKind, of id: RowID) async throws -> AttentionItem {
        try await wait("a \(kind.rawValue) item") { try item(kind, of: id) != nil }
        return try XCTUnwrap(try item(kind, of: id))
    }
    func wait(for state: RequestState, of id: RowID) async throws {
        try await wait("the state \(state.rawValue)") { try self.state(of: id) == state }
    }
    /// The run of a stage once its process is there and it has read its prompt.
    @discardableResult
    func waitForRun(_ stage: Stage, of owner: RowID) async throws -> Run {
        var found: Run?
        try await wait("a running \(stage.rawValue)") {
            found = try store.runs(of: owner).last { $0.stage == stage && $0.state == .running }
            return found.map { run in sent.contains { $0.pid == run.pid } } ?? false
        }
        return try XCTUnwrap(found)
    }
    func waitUntilIdle() async throws {
        let deadline = Date().addingTimeInterval(20)
        while await assistant.activeRuns > 0 {
            if Date() > deadline { XCTFail("Still running: \(try runs())"); throw GaveUp(what: "idle") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    private func runs() throws -> [String] {
        try store.runs(states: [.queued, .starting, .running, .stopping, .succeeded, .failed, .cancelled, .interrupted]).map {
            "\($0.stage.rawValue) \($0.state.rawValue)\($0.failure.map { " \($0)" } ?? "")"
        }
    }

    static func isAlive(_ pid: Int32) -> Bool { kill(pid, 0) == 0 }

    // MARK: Leaving and coming back

    /// A clean quit and a new launch.
    func restart() async throws {
        await assistant.prepareToQuit()
        assistant = try Self.make(root, config: config, script: script, log: log, database, secrets)
        await assistant.open()
    }

    /// The app disappears in the middle of its work, and its runs go on without it. The new launch opens a copy
    /// of the database as it was at that moment, on the same files, while the old one saves only to its own.
    func crash(meanwhile: () async throws -> Void = {}) async throws {
        copies += 1
        let old = assistant, next = base.appendingPathComponent("data-\(copies)", isDirectory: true)
        try FileManager.default.createDirectory(at: next, withIntermediateDirectories: true)
        try old.store.database.backUp(to: next.appendingPathComponent("assistant.sqlite"))
        for folder in ["runs", "requests", "worktrees", "guides", "meetings", "empty", "databases"] {
            try FileManager.default.createSymbolicLink(
                at: next.appendingPathComponent(folder), withDestinationURL: root.appendingPathComponent(folder))
        }
        Task {
            await old.changeFlow.checks.close(stopping: true)
            await old.finishThenStop()
        }
        try await meanwhile()
        root = next
        assistant = try Self.make(next, config: config, script: script, log: log, database, secrets)
        await assistant.open()
    }
}

/// Opens a TestApp for each test and closes it afterwards.
class AppTestCase: XCTestCase {
    private(set) var app: TestApp!

    override func setUp() async throws {
        try await super.setUp()
        app = try TestApp()
        await app.assistant.open()
    }
    override func tearDown() async throws {
        await app.close()
        app = nil
        try await super.tearDown()
    }

    /// The error's words, or a failure when nothing is thrown.
    func problem(file: StaticString = #filePath, line: UInt = #line, _ action: () async throws -> Void) async -> String {
        do { try await action() } catch { return error.localizedDescription }
        XCTFail("Nothing was refused", file: file, line: line)
        return ""
    }
}

enum Repository {
    static func start(_ folder: URL) async throws {
        for arguments in [["init", "-q", "-b", "main"], ["config", "user.name", "Test"], ["config", "user.email", "test@example.com"],
                          ["add", "-A"], ["commit", "-q", "-m", "Start"]] { try await run(arguments, in: folder) }
    }
    @discardableResult
    static func run(_ arguments: [String], in folder: URL) async throws -> String {
        let result = try await Command.run("/usr/bin/git", arguments, folder: folder)
        guard result.succeeded else { throw AssistantError("git \(arguments.joined(separator: " ")): \(result.errors)") }
        return result.output.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
