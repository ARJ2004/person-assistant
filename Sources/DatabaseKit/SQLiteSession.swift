import AssistantCore
import Foundation
import SQLite3

/// An SQLite file, opened for reading only. SQLite itself is told to refuse everything but reading. A hidden column reads as NULL
/// where it's brought back under its own name, as with SELECT *. Anywhere else, such as in a view or a condition, that would
/// quietly change which rows come back, so there the query is refused.
final class SQLiteSession: DatabaseSession, @unchecked Sendable {
    private let handle: OpaquePointer
    /// SQLite works on one thing at a time, and waits for the disk.
    private let queue = DispatchQueue(label: "sqlite look-ups", qos: .userInitiated)
    private let watch = Watch()

    /// What the callbacks look at while a query runs.
    private final class Watch: @unchecked Sendable {
        private let lock = NSLock()
        private var isOpen = true, isStopped = false, until = Date.distantFuture
        private var hiding: (@Sendable (String) -> Bool)?
        private var hiddenReads: [String] = [], hiddenIn: String?
        var open: Bool { lock.withLock { isOpen } }
        func end() { lock.withLock { isOpen = false; isStopped = true } }
        func begin(_ seconds: Double, _ hides: (@Sendable (String) -> Bool)?) { lock.withLock { isStopped = !isOpen; until = Date().addingTimeInterval(seconds); hiding = hides; hiddenReads = []; hiddenIn = nil } }
        func stop() { lock.withLock { isStopped = true } }
        var mustStop: Bool { lock.withLock { isStopped || Date() > until } }
        var wasStopped: Bool { lock.withLock { isStopped } }
        /// What SQLite may do with a column. `view` is the view, or the part of a WITH, that reads it.
        func reads(_ column: String, in view: String?) -> Int32 {
            guard lock.withLock({ hiding })?(column) == true else { return SQLITE_OK }
            return lock.withLock {
                guard let view else { hiddenReads.append(column); return SQLITE_IGNORE }
                hiddenIn = view
                return SQLITE_DENY
            }
        }
        /// What was hidden in a view, and each time a hidden column was read elsewhere.
        var hidden: (view: String?, reads: [String]) { lock.withLock { (hiddenIn, hiddenReads) } }
    }

    private init(_ handle: OpaquePointer) { self.handle = handle }
    deinit { sqlite3_close_v2(handle) }

    /// Without its rules, only the way the file is opened protects it. That's for a test of just that.
    static func open(_ path: String, withRules: Bool = true) throws -> SQLiteSession {
        var handle: OpaquePointer?
        guard sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK, let handle else {
            sqlite3_close_v2(handle)
            throw DatabaseProblem(.connection, "The database file can't be opened. Check that it's still at \(path).")
        }
        let session = SQLiteSession(handle)
        sqlite3_busy_timeout(handle, 3000)
        sqlite3_limit(handle, SQLITE_LIMIT_LENGTH, 50_000_000)
        sqlite3_limit(handle, SQLITE_LIMIT_ATTACHED, 0)
        let watch = Unmanaged.passUnretained(session.watch).toOpaque()
        sqlite3_progress_handler(handle, 2000, { context in
            context.map { Unmanaged<Watch>.fromOpaque($0).takeUnretainedValue().mustStop } == true ? 1 : 0
        }, watch)
        do {
            _ = try session.rows("PRAGMA query_only = ON", 1, 100)
            // The first read of the file, which finds out whether it's a database at all.
            _ = try session.rows("SELECT count(*) FROM sqlite_master", 1, 100)
        } catch { throw DatabaseProblem(.connection, "The file isn't an SQLite database the app can read. \(error.localizedDescription)") }
        guard withRules else { return session }
        // After the app's own settings, nothing but reading.
        sqlite3_set_authorizer(handle, { context, action, first, second, _, view in
            let first = first.map { String(cString: $0) } ?? "", second = second.map { String(cString: $0) } ?? ""
            guard action == SQLITE_READ, let context else { return SQLiteSession.allows(action, first, second) }
            return Unmanaged<Watch>.fromOpaque(context).takeUnretainedValue().reads(second, in: view.map { String(cString: $0) })
        }, watch)
        return session
    }

    private static func allows(_ action: Int32, _ first: String, _ second: String) -> Int32 {
        switch action {
        case SQLITE_SELECT, SQLITE_RECURSIVE: return SQLITE_OK
        case SQLITE_FUNCTION: return ["load_extension", "readfile", "writefile", "edit", "fts3_tokenizer"].contains(second.lowercased()) ? SQLITE_DENY : SQLITE_OK
        case SQLITE_PRAGMA:
            return ["table_info", "table_xinfo", "table_list", "foreign_key_list", "index_list", "index_info", "index_xinfo"].contains(first.lowercased()) ? SQLITE_OK : SQLITE_DENY
        default: return SQLITE_DENY
        }
    }

    var isOpen: Bool { watch.open }
    func close() { watch.end() }
    func ping() async throws {}

    // MARK: Asking

    private func working<T: Sendable>(seconds: Double, hides: (@Sendable (String) -> Bool)? = nil, _ work: @escaping @Sendable () throws -> T) async throws -> T {
        let watch = watch
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async {
                    watch.begin(seconds, hides)
                    continuation.resume(with: Result { try work() })
                    watch.begin(0, nil)
                }
            }
        } onCancel: { watch.stop() }
    }

    private func problem() -> DatabaseProblem {
        if sqlite3_errcode(handle) == SQLITE_AUTH, let view = watch.hidden.view {
            return DatabaseProblem(.query, "\(view) uses a column that the app hides, so it can't be read. Read the tables behind it, and name the columns you need.")
        }
        if sqlite3_errcode(handle) == SQLITE_INTERRUPT {
            return DatabaseProblem(.query, watch.wasStopped ? "The query was stopped." : "The query took too long, so it was stopped. Ask for less.")
        }
        let words = String(cString: sqlite3_errmsg(handle))
        switch sqlite3_errcode(handle) {
        case SQLITE_AUTH, SQLITE_READONLY: return DatabaseProblem(.query, "The database refused it, because the app's connection only reads.")
        case SQLITE_BUSY, SQLITE_LOCKED: return DatabaseProblem(.query, "Another program is writing to the database file. Try again in a moment.")
        case SQLITE_CANTOPEN, SQLITE_IOERR, SQLITE_CORRUPT, SQLITE_NOTADB: return DatabaseProblem(.connection, "The database file can't be read: \(words)")
        default: return DatabaseProblem(.query, words)
        }
    }

    private func rows(_ sql: String, _ most: Int, _ characters: Int) throws -> ReadResult {
        var statement: OpaquePointer?, rest: UnsafePointer<CChar>?
        defer { sqlite3_finalize(statement) }
        let isAlone = try sql.withCString { text in
            guard sqlite3_prepare_v2(handle, text, -1, &statement, &rest) == SQLITE_OK else { throw problem() }
            return rest.map { String(cString: $0).trimmingCharacters(in: CharacterSet(charactersIn: "; \n\t\r")).isEmpty } ?? true
        }
        guard isAlone else { throw DatabaseProblem(.query, "One statement in each look-up.") }
        guard let statement else { throw DatabaseProblem(.query, "The query is empty.") }
        let count = sqlite3_column_count(statement)
        let columns = (0..<count).map { ReadResult.Column(name: sqlite3_column_name(statement, $0).map { String(cString: $0) } ?? "") }
        for (column, reads) in Dictionary(grouping: watch.hidden.reads, by: { $0.lowercased() }) where reads.count > columns.filter({ $0.name.lowercased() == column }).count {
            throw DatabaseProblem(.query, "The query uses \(column), which the app hides, for more than bringing it back. Leave it out.")
        }
        var rows: [[String?]] = []
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW:
                if rows.count == most { return ReadResult(columns: columns, rows: rows, isCut: true) }
                rows.append((0..<count).map { Self.value(statement, $0, characters) })
            case SQLITE_DONE: return ReadResult(columns: columns, rows: rows, isCut: false)
            default: throw problem()
            }
        }
    }

    private static func value(_ statement: OpaquePointer, _ index: Int32, _ characters: Int) -> String? {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_NULL: return nil
        case SQLITE_FLOAT:
            // SQLite's own text has 15 digits. This one has as many as it takes to tell the number from any other.
            let number = sqlite3_column_double(statement, index)
            return number.isInfinite ? (number < 0 ? "-Inf" : "Inf") : "\(number)"
        case SQLITE_BLOB:
            let bytes = UnsafeRawBufferPointer(start: sqlite3_column_blob(statement, index), count: Int(sqlite3_column_bytes(statement, index)))
            return String(("X'" + bytes.prefix(characters / 2 + 1).map { String(format: "%02X", $0) }.joined() + (bytes.count > characters / 2 + 1 ? "" : "'")).prefix(characters))
        default:
            guard let text = sqlite3_column_text(statement, index) else { return nil }
            let bytes = UnsafeBufferPointer(start: text, count: min(Int(sqlite3_column_bytes(statement, index)), characters * 4))
            return String(String(decoding: bytes, as: UTF8.self).prefix(characters))
        }
    }

    func read(_ sql: String, _ limits: ReadLimits, hides: @escaping @Sendable (String) -> Bool) async throws -> ReadResult {
        try await working(seconds: limits.seconds, hides: hides) { try self.rows(sql, limits.rows, limits.cellCharacters + 1) }
    }

    // MARK: What the database is like

    func check() async throws -> DatabaseCheck { DatabaseCheck(version: String(cString: sqlite3_libversion()), canWrite: false) }

    func outline() async throws -> DatabaseOutline {
        try await working(seconds: 20) {
            func quoted(_ name: String) -> String { "\"" + name.replacingOccurrences(of: "\"", with: "\"\"") + "\"" }
            var tables: [DatabaseOutline.Table] = []
            for row in try self.rows("SELECT name, type FROM sqlite_master WHERE type IN ('table', 'view') AND name NOT LIKE 'sqlite\\_%' ESCAPE '\\' ORDER BY name", 5000, 1000).rows {
                var table = DatabaseOutline.Table(name: row[0] ?? "", isView: row[1] == "view")
                // cid, name, type, notnull, dflt_value, pk
                for column in try self.rows("PRAGMA table_info(\(quoted(table.name)))", 5000, 1000).rows {
                    table.columns.append(.init(name: column[1] ?? "", type: column[2] ?? "", isKey: column[5] != "0", isRequired: column[3] == "1"))
                }
                // id, seq, table, from, to
                var before = ""
                for key in try self.rows("PRAGMA foreign_key_list(\(quoted(table.name)))", 5000, 1000).rows {
                    table.add(column: key[3] ?? "", to: key[2] ?? "", key[4] ?? "", joins: key[0] == before)
                    before = key[0] ?? ""
                }
                tables.append(table)
            }
            return DatabaseOutline(kind: .sqlite, version: String(cString: sqlite3_libversion()), tables: tables)
        }
    }
}
