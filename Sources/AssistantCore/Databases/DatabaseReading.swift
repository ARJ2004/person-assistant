import Foundation

/// How a project's database is reached. Holds the password, so it never prints itself.
public struct DatabaseTarget: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public enum TLS: String, Sendable {
        case off, prefer, require
        /// The server's certificate has to be signed by an authority this Mac, or the string, trusts.
        case checkAuthority
        /// The same, and it has to be for this host.
        case checkAll
    }
    public var kind: DatabaseKind
    public var host: String
    public var port: Int
    /// A name, or for SQLite the path of the file.
    public var database: String
    public var user: String
    public var password: String?
    public var tls: TLS
    /// A file with the authority's certificate, when the string names one.
    public var rootCertificate: String?
    /// The PostgreSQL schemas to look in first, when the string names them.
    public var searchPath: String?
    public var sshHost: String?

    public init(kind: DatabaseKind, host: String = "", port: Int = 0, database: String, user: String = "", password: String? = nil,
                tls: TLS = .prefer, rootCertificate: String? = nil, searchPath: String? = nil, sshHost: String? = nil) {
        self.kind = kind; self.host = host; self.port = port; self.database = database; self.user = user; self.password = password
        self.tls = tls; self.rootCertificate = rootCertificate; self.searchPath = searchPath; self.sshHost = sshHost
    }

    public var description: String { "a \(kind.label) connection" }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: []) }
}

public struct ReadLimits: Sendable, Equatable {
    /// For one statement, held by the server as well.
    public var seconds = 15.0
    public var rows = 50
    public var cellCharacters = 500
    public init(seconds: Double = 15, rows: Int = 50, cellCharacters: Int = 500) {
        self.seconds = seconds; self.rows = rows; self.cellCharacters = cellCharacters
    }
}

public struct ReadResult: Sendable, Equatable {
    public struct Column: Sendable, Equatable {
        public var name: String
        /// The table's own name for it, when the server says, so a new name can't hide what it is.
        public var origin: String?
        public init(name: String, origin: String? = nil) { self.name = name; self.origin = origin }
    }
    public var columns: [Column]
    /// As the database prints them. Nil is NULL. A value can be one character longer than the limit, to show it goes on.
    public var rows: [[String?]]
    public var isCut: Bool
    public init(columns: [Column], rows: [[String?]], isCut: Bool) { self.columns = columns; self.rows = rows; self.isCut = isCut }
}

public struct DatabaseCheck: Sendable, Equatable {
    public var version: String
    public var canWrite: Bool?
    /// Of the connection to the server itself. Nil for a file.
    public var isEncrypted: Bool?
    public init(version: String, canWrite: Bool?, isEncrypted: Bool? = nil) { self.version = version; self.canWrite = canWrite; self.isEncrypted = isEncrypted }
}

/// The tables of a database, without any row.
public struct DatabaseOutline: Codable, Sendable, Equatable {
    public struct Column: Codable, Sendable, Equatable {
        public var name: String
        public var type: String
        public var isKey: Bool
        public var isRequired: Bool
        public init(name: String, type: String, isKey: Bool = false, isRequired: Bool = false) {
            self.name = name; self.type = type; self.isKey = isKey; self.isRequired = isRequired
        }
    }
    public struct Reference: Codable, Sendable, Equatable {
        public var columns: [String]
        /// With its schema, when it has one.
        public var table: String
        public var to: [String]
        public init(columns: [String], table: String, to: [String]) { self.columns = columns; self.table = table; self.to = to }
    }
    public struct Table: Codable, Sendable, Equatable {
        /// Empty when the database has no schemas.
        public var schema: String
        public var name: String
        public var isView: Bool
        /// The server's own estimate.
        public var rows: Int?
        public var columns: [Column]
        public var references: [Reference]
        public init(schema: String = "", name: String, isView: Bool = false, rows: Int? = nil, columns: [Column] = [], references: [Reference] = []) {
            self.schema = schema; self.name = name; self.isView = isView; self.rows = rows; self.columns = columns; self.references = references
        }
        public var fullName: String { schema.isEmpty ? name : "\(schema).\(name)" }
    }
    public var kind: DatabaseKind
    public var version: String
    public var tables: [Table]
    public var madeAt: Date
    public init(kind: DatabaseKind, version: String, tables: [Table], madeAt: Date = Date()) {
        self.kind = kind; self.version = version; self.tables = tables; self.madeAt = madeAt
    }
}

/// What went wrong with a database, in words the user can act on. Never holds a password.
public struct DatabaseProblem: LocalizedError, Sendable, Equatable {
    public enum Kind: Sendable {
        /// It can't be reached or signed in to, so every other look-up would fail the same way.
        case connection
        /// This one query was the problem.
        case query
    }
    public var kind: Kind
    public var message: String
    public init(_ kind: Kind, _ message: String) { self.kind = kind; self.message = message }
    public var errorDescription: String? { message }
}

/// Reads databases, and only reads. DatabaseKit has the real one. `key` stands for one project: it has one connection at
/// a time, which is kept for a while. Every call ends soon after its task is cancelled, and stops its statement on the server.
public protocol DatabaseReading: Sendable {
    func check(_ target: DatabaseTarget, key: RowID) async throws -> DatabaseCheck
    func outline(_ target: DatabaseTarget, key: RowID) async throws -> DatabaseOutline
    /// `hides` says which columns never leave the database, for a driver that can hold them back itself.
    func read(_ sql: String, in target: DatabaseTarget, key: RowID, limits: ReadLimits,
              hides: @escaping @Sendable (String) -> Bool) async throws -> ReadResult
    func close(_ key: RowID) async
    func closeAll() async
    /// Where notes go about programs that a connection needs, such as ssh, so that none of them outlives the app for long.
    func keepNotes(in folder: URL)
}
extension DatabaseReading {
    public func keepNotes(in folder: URL) {}
}

/// A limit on how long something is waited for, whatever the thing itself does. A dead network answers nothing, not even a stop.
public enum Deadline {
    public struct Passed: Error { public init() {} }

    /// Comes back when the work is done, the time is up or the task is cancelled, whichever is first. In the last two cases
    /// the work is told to stop, and isn't waited for.
    public static func run<T: Sendable>(_ seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let gate = Gate<T>(), task = Task { try await work() }
        let timer = Task {
            try await Task.sleep(for: .seconds(seconds))
            gate.finish(.failure(Passed()))
            task.cancel()
        }
        Task {
            gate.finish(await task.result)
            timer.cancel()
        }
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { gate.wait($0) }
        } onCancel: {
            gate.finish(.failure(CancellationError()))
            task.cancel()
            timer.cancel()
        }
    }

    /// Lets the first result through, once.
    private final class Gate<T: Sendable>: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<T, any Error>?
        private var waiting: CheckedContinuation<T, any Error>?

        func finish(_ value: Result<T, any Error>) {
            let continuation = lock.withLock { () -> CheckedContinuation<T, any Error>? in
                guard result == nil else { return nil }
                result = value
                defer { waiting = nil }
                return waiting
            }
            continuation?.resume(with: value)
        }
        func wait(_ continuation: CheckedContinuation<T, any Error>) {
            let ready = lock.withLock { () -> Result<T, any Error>? in
                if result == nil { waiting = continuation }
                return result
            }
            if let ready { continuation.resume(with: ready) }
        }
    }
}
