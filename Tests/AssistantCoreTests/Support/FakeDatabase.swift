@testable import AssistantCore
import Foundation

/// A database that answers from a list. It remembers what it was asked and how it was reached.
final class FakeDatabase: DatabaseReading, @unchecked Sendable {
    static let password = "Zx9-very%secret"
    static let string = "postgresql://portal_reader:Zx9-very%25secret@db.internal.example.com:5432/orders?sslmode=require"
    static let outline = DatabaseOutline(kind: .postgres, version: "16.4", tables: [
        .init(schema: "public", name: "invoices", rows: 1200, columns: [
            .init(name: "id", type: "integer", isKey: true, isRequired: true), .init(name: "number", type: "text", isRequired: true), .init(name: "status", type: "text")]),
        .init(schema: "public", name: "payments", rows: 900, columns: [
            .init(name: "id", type: "integer", isKey: true), .init(name: "invoice_id", type: "integer"), .init(name: "card_number", type: "text")],
              references: [.init(columns: ["invoice_id"], table: "public.invoices", to: ["id"])])])

    private let lock = NSLock()
    private var answers: [(words: String, result: ReadResult)] = []
    private var trouble: (any Error)?
    private var gate: String?, checkGate: String?, isEncrypted: Bool? = true
    private var seen: [String] = [], targets: [DatabaseTarget] = [], stops = 0, closings: [RowID] = []

    /// What a query that holds these words gets. Anything else gets no rows.
    func answer(_ words: String, _ columns: [String], _ rows: [[String?]], isCut: Bool = false) {
        lock.withLock {
            answers.removeAll { $0.words == words }
            answers.append((words, ReadResult(columns: columns.map { .init(name: $0) }, rows: rows, isCut: isCut)))
        }
    }
    func fail(_ error: (any Error)?) { lock.withLock { trouble = error } }
    /// Queries wait until this file is there.
    func hold(at path: String?) { lock.withLock { gate = path } }
    /// Trying a connection waits until this file is there.
    func holdChecks(at path: String?) { lock.withLock { checkGate = path } }
    func encrypts(_ value: Bool?) { lock.withLock { isEncrypted = value } }
    var asked: [String] { lock.withLock { seen } }
    var reachedWith: [DatabaseTarget] { lock.withLock { targets } }
    var stopped: Int { lock.withLock { stops } }
    var closed: [RowID] { lock.withLock { closings } }

    private func reach(_ target: DatabaseTarget) throws {
        if let error = lock.withLock({ targets.append(target); return trouble }) { throw error }
    }
    func check(_ target: DatabaseTarget, key: RowID) async throws -> DatabaseCheck {
        try reach(target)
        while let path = lock.withLock({ checkGate }), !FileManager.default.fileExists(atPath: path) { try await Task.sleep(for: .milliseconds(5)) }
        return DatabaseCheck(version: "16.4", canWrite: true, isEncrypted: lock.withLock { isEncrypted })
    }
    func outline(_ target: DatabaseTarget, key: RowID) async throws -> DatabaseOutline {
        try reach(target)
        return Self.outline
    }
    func read(_ sql: String, in target: DatabaseTarget, key: RowID, limits: ReadLimits,
              hides: @escaping @Sendable (String) -> Bool) async throws -> ReadResult {
        lock.withLock { seen.append(sql) }
        while let path = lock.withLock({ gate }), !FileManager.default.fileExists(atPath: path) {
            do { try await Task.sleep(for: .milliseconds(5)) } catch { lock.withLock { stops += 1 }; throw error }
        }
        try reach(target)
        return lock.withLock { answers.first { sql.contains($0.words) }?.result } ?? ReadResult(columns: [.init(name: "id")], rows: [], isCut: false)
    }
    func close(_ key: RowID) async { lock.withLock { closings.append(key) } }
    func closeAll() async {}
}
