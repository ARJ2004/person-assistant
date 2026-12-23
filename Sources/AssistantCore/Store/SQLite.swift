import Foundation
import SQLite3

/// One value going into or out of the database.
public enum DBValue: Sendable, Equatable {
    case null, int(Int64), double(Double), text(String)

    init(_ value: String?) { self = value.map(DBValue.text) ?? .null }
    init(_ value: Int?) { self = value.map { .int(Int64($0)) } ?? .null }
    init(_ value: Bool) { self = .int(value ? 1 : 0) }
    init(_ value: Date?) { self = value.map { .int(Int64(($0.timeIntervalSince1970 * 1000).rounded())) } ?? .null }
}

extension DBValue: ExpressibleByStringLiteral, ExpressibleByIntegerLiteral, ExpressibleByNilLiteral {
    public init(stringLiteral value: String) { self = .text(value) }
    public init(integerLiteral value: Int64) { self = .int(value) }
    public init(nilLiteral: ()) { self = .null }
}

struct DBRow {
    fileprivate let values: [String: DBValue]

    func string(_ name: String) -> String? {
        if case .text(let value)? = values[name] { return value }
        return nil
    }
    func text(_ name: String) throws -> String {
        guard let value = string(name) else { throw DatabaseError(message: "Missing value for \(name)") }
        return value
    }
    func int64(_ name: String) -> Int64? {
        switch values[name] {
        case .int(let value)?: value
        case .double(let value)?: Int64(value)
        default: nil
        }
    }
    func int(_ name: String) -> Int? { int64(name).map(Int.init) }
    func double(_ name: String) -> Double? {
        switch values[name] {
        case .double(let value)?: value
        case .int(let value)?: Double(value)
        default: nil
        }
    }
    func bool(_ name: String) -> Bool { (int64(name) ?? 0) != 0 }
    func date(_ name: String) -> Date? { int64(name).map { Date(timeIntervalSince1970: Double($0) / 1000) } }
    func value<T: RawRepresentable>(_ name: String) -> T? where T.RawValue == String { string(name).flatMap(T.init) }
    func required<T: RawRepresentable>(_ name: String) throws -> T where T.RawValue == String {
        guard let value: T = value(name) else { throw DatabaseError(message: "Unknown value in \(name)") }
        return value
    }
    func json<T: Decodable>(_ name: String, as type: T.Type = T.self) throws -> T? {
        guard let text = string(name) else { return nil }
        return try JSON.decode(T.self, from: text)
    }
}

public struct DatabaseError: LocalizedError, Sendable {
    public let message: String
    public var errorDescription: String? { "The app's database reported a problem: \(message)" }
}

public enum JSON {
    public static func encode<T: Encodable>(_ value: T) throws -> String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return String(decoding: try encoder.encode(value), as: UTF8.self)
    }
    public static func decode<T: Decodable>(_ type: T.Type, from text: String) throws -> T {
        try JSONDecoder().decode(type, from: Data(text.utf8))
    }
}

/// One SQLite connection behind a lock. Reads and writes here take well under a millisecond,
/// so a pool would add risk without a gain anyone could notice.
public final class Database: @unchecked Sendable {
    private var handle: OpaquePointer?
    private let lock = NSRecursiveLock()
    private var depth = 0
    private var statements: [String: OpaquePointer] = [:]
    private var observers: [UUID: @Sendable () -> Void] = [:]
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    /// Pass nil for a database that lives in memory, for tests.
    public init(url: URL?) throws {
        let flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX
        guard sqlite3_open_v2(url?.path ?? ":memory:", &handle, flags, nil) == SQLITE_OK else {
            // The handle is closed by deinit, which also runs when this throws.
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "can't open the file"
            throw DatabaseError(message: message)
        }
        sqlite3_busy_timeout(handle, 5000)
        // Writes are rare, so every one is made fully durable.
        for pragma in ["journal_mode = WAL", "foreign_keys = ON", "synchronous = FULL",
                       "fullfsync = ON", "secure_delete = ON"] {
            try run("PRAGMA \(pragma)")
        }
        let check = try query("PRAGMA quick_check").first?.values.values.first
        guard check == .text("ok") else { throw DatabaseError(message: "the file is damaged") }
        if let url { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path) }
    }

    deinit {
        for statement in statements.values { sqlite3_finalize(statement) }
        sqlite3_close_v2(handle)
    }

    /// Calls back after each saved change, on whichever thread made it.
    @discardableResult
    public func observe(_ action: @escaping @Sendable () -> Void) -> UUID {
        let id = UUID()
        lock.withLock { observers[id] = action }
        return id
    }
    public func stopObserving(_ id: UUID) { lock.withLock { _ = observers.removeValue(forKey: id) } }

    /// Everything inside is saved together or not at all. A nested call joins the outer one, and undoes only
    /// its own part when it throws, so an outer call that carries on never saves half of it.
    @discardableResult
    func write<T>(_ body: () throws -> T) throws -> T {
        lock.lock()
        if depth > 0 {
            defer { lock.unlock() }
            return try nested(body)
        }
        do {
            try run("BEGIN IMMEDIATE")
            depth = 1
            let result = try body()
            try run("COMMIT")
            depth = 0
            let actions = Array(observers.values)
            lock.unlock()
            for action in actions { action() }
            return result
        } catch {
            depth = 0
            if sqlite3_get_autocommit(handle) == 0 { _ = try? run("ROLLBACK") }
            lock.unlock()
            throw error
        }
    }

    private func nested<T>(_ body: () throws -> T) throws -> T {
        let name = "nested_\(depth)"
        try run("SAVEPOINT \(name)")
        depth += 1
        defer { depth -= 1 }
        do {
            let result = try body()
            try run("RELEASE \(name)")
            return result
        } catch {
            _ = try? run("ROLLBACK TO \(name)")
            _ = try? run("RELEASE \(name)")
            throw error
        }
    }

    @discardableResult
    func run(_ sql: String, _ values: [DBValue] = []) throws -> Int {
        try lock.withLock {
            let statement = try prepare(sql, values)
            defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
            var code = sqlite3_step(statement)
            while code == SQLITE_ROW { code = sqlite3_step(statement) }
            guard code == SQLITE_DONE else { throw failure() }
            return Int(sqlite3_changes(handle))
        }
    }

    func query(_ sql: String, _ values: [DBValue] = []) throws -> [DBRow] {
        try lock.withLock {
            let statement = try prepare(sql, values)
            defer { sqlite3_reset(statement); sqlite3_clear_bindings(statement) }
            let count = sqlite3_column_count(statement)
            let names = (0..<count).map { String(cString: sqlite3_column_name(statement, $0)) }
            var rows: [DBRow] = []
            while true {
                switch sqlite3_step(statement) {
                case SQLITE_ROW:
                    var row: [String: DBValue] = [:]
                    for index in 0..<count { row[names[Int(index)]] = column(statement, index) }
                    rows.append(DBRow(values: row))
                case SQLITE_DONE:
                    return rows
                default:
                    throw failure()
                }
            }
        }
    }

    /// Runs several statements at once, for the schema.
    func script(_ sql: String) throws {
        try lock.withLock {
            guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
        }
    }

    func backUp(to url: URL) throws {
        try? FileManager.default.removeItem(at: url)
        try run("VACUUM INTO ?", [.text(url.path)])
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    private func column(_ statement: OpaquePointer, _ index: Int32) -> DBValue {
        switch sqlite3_column_type(statement, index) {
        case SQLITE_INTEGER: return .int(sqlite3_column_int64(statement, index))
        case SQLITE_FLOAT: return .double(sqlite3_column_double(statement, index))
        case SQLITE_NULL: return .null
        default:
            guard let bytes = sqlite3_column_text(statement, index) else { return .null }
            let length = Int(sqlite3_column_bytes(statement, index))
            return .text(String(decoding: UnsafeBufferPointer(start: bytes, count: length), as: UTF8.self))
        }
    }

    private func prepare(_ sql: String, _ values: [DBValue]) throws -> OpaquePointer {
        let statement: OpaquePointer
        if let known = statements[sql] {
            statement = known
        } else {
            var fresh: OpaquePointer?
            guard sqlite3_prepare_v3(handle, sql, -1, UInt32(SQLITE_PREPARE_PERSISTENT), &fresh, nil) == SQLITE_OK,
                  let fresh else { throw failure() }
            statements[sql] = fresh
            statement = fresh
        }
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let code: Int32 = switch value {
            case .null: sqlite3_bind_null(statement, index)
            case .int(let number): sqlite3_bind_int64(statement, index, number)
            case .double(let number): sqlite3_bind_double(statement, index, number)
            case .text(let text): sqlite3_bind_text(statement, index, text, Int32(text.utf8.count), Self.transient)
            }
            guard code == SQLITE_OK else { throw failure() }
        }
        return statement
    }

    private func failure() -> DatabaseError {
        DatabaseError(message: handle.map { String(cString: sqlite3_errmsg($0)) } ?? "no connection")
    }
}
