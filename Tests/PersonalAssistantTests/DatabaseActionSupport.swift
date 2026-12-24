import DatabaseKit
import Foundation
import SQLite3
import XCTest
@testable import AssistantCore
@testable import PersonalAssistant

/// The real reader for SQLite files, and a made-up server for strings that name one.
final class DatabaseStandIn: DatabaseReading, @unchecked Sendable {
    static let refusal = "The server doesn't accept the user name or the password."
    private let files = DatabaseReader()
    private let lock = NSLock()
    private var isHeld = false, reached: [DatabaseTarget] = [], stops = 0

    /// The server says nothing until this is false again.
    func hold(_ value: Bool) { lock.withLock { isHeld = value } }
    var targets: [DatabaseTarget] { lock.withLock { reached } }
    var stopped: Int { lock.withLock { stops } }

    private func reach(_ target: DatabaseTarget) async throws {
        lock.withLock { reached.append(target) }
        while lock.withLock({ isHeld }) {
            do { try await Task.sleep(for: .milliseconds(5)) } catch { lock.withLock { stops += 1 }; throw error }
        }
        guard target.password == "right" else { throw DatabaseProblem(.connection, Self.refusal) }
    }

    func check(_ target: DatabaseTarget, key: RowID) async throws -> DatabaseCheck {
        if target.kind == .sqlite { return try await files.check(target, key: key) }
        try await reach(target)
        return DatabaseCheck(version: "16.4", canWrite: true)
    }
    func outline(_ target: DatabaseTarget, key: RowID) async throws -> DatabaseOutline {
        if target.kind == .sqlite { return try await files.outline(target, key: key) }
        try await reach(target)
        return DatabaseOutline(kind: target.kind, version: "16.4", tables: [])
    }
    func read(_ sql: String, in target: DatabaseTarget, key: RowID, limits: ReadLimits,
              hides: @escaping @Sendable (String) -> Bool) async throws -> ReadResult {
        if target.kind == .sqlite { return try await files.read(sql, in: target, key: key, limits: limits, hides: hides) }
        try await reach(target)
        return ReadResult(columns: [.init(name: "id")], rows: [], isCut: false)
    }
    func close(_ key: RowID) async { await files.close(key) }
    func closeAll() async { await files.closeAll() }
}

/// Plays the AI inside the tests: the first words found in the prompt say which answer comes next.
final class ScriptedEngine: Engine, @unchecked Sendable {
    let id = EngineID.claudeCode
    private let lock = NSLock()
    private var answers: [(words: String, answer: String)] = [], seen: [String] = [], conversations: Set<String> = []

    func play(_ answers: [(words: String, answer: String)]) { lock.withLock { self.answers = answers } }
    var prompts: [String] { lock.withLock { seen } }

    func probe() async -> EngineProbe {
        EngineProbe(program: URL(fileURLWithPath: "/usr/bin/true"), version: "2.1.357", fit: .tested, signIn: .subscription(expires: nil))
    }
    func launch(_ spec: RunSpec, folder: URL, probe: EngineProbe) async throws -> RunHandle {
        let answer = lock.withLock {
            seen.append(spec.prompt)
            if case .new(let conversation) = spec.conversation { conversations.insert(conversation) }
            return answers.first { spec.prompt.contains($0.words) }?.answer
        }
        let (events, continuation) = AsyncStream.makeStream(of: RunEvent.self)
        if case .new(let conversation) = spec.conversation { continuation.yield(.started(conversation: conversation, version: nil)) }
        continuation.yield(.finished(answer.map { .answer($0) } ?? .failed(.other("The test has no answer to this: \(spec.prompt.prefix(200))"))))
        continuation.finish()
        return RunHandle(process: nil, events: events) {}
    }
    func reattach(_ spec: RunSpec, folder: URL, process: ProcessMark?) async -> RunHandle? { nil }
    func canResume(_ conversation: String) async -> Bool { lock.withLock { conversations.contains(conversation) } }
    func forget(_ conversation: String) async {}
}

/// Runs statements on an SQLite file the way another program would.
func change(_ file: URL, _ sql: String) throws {
    var handle: OpaquePointer?
    defer { sqlite3_close(handle) }
    guard sqlite3_open(file.path, &handle) == SQLITE_OK, sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else {
        throw AssistantError(String(cString: sqlite3_errmsg(handle)))
    }
}
