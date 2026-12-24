import Foundation

public enum DatabaseKind: String, Codable, Sendable, CaseIterable {
    case postgres, mysql, sqlite
    public var label: String {
        switch self {
        case .postgres: "PostgreSQL"
        case .mysql: "MySQL"
        case .sqlite: "SQLite"
        }
    }
}

/// A database that a project's own files say it uses.
public struct DatabaseGuess: Codable, Sendable, Hashable {
    /// Nil for one the app recognises and can't read.
    public var kind: DatabaseKind?
    public var name: String
    /// File names only, never what's in them.
    public var seenIn: [String]
    /// A connection string without a password, from example files. A start, never used by itself.
    public var suggestion: String?
    public var isSupported: Bool { kind != nil }
    public init(kind: DatabaseKind?, name: String, seenIn: [String], suggestion: String? = nil) {
        self.kind = kind; self.name = name; self.seenIn = seenIn; self.suggestion = suggestion
    }
}

/// A project's connected database, as far as it may be shown. The password is only in the Keychain.
public struct DatabaseLink: Codable, Sendable, Hashable, Identifiable {
    public var projectID: RowID
    public var kind: DatabaseKind
    /// Empty for SQLite, whose `database` is a path.
    public var host: String
    public var port: Int?
    public var database: String
    public var user: String
    public var sshHost: String?
    public var hiddenColumns: [String]
    /// Nil when it couldn't be told.
    public var canWrite: Bool?
    /// At the last test. Nil for a file, or when it wasn't looked at yet.
    public var isEncrypted: Bool?
    public var testedAt: Date?
    public var problem: String?
    public var id: RowID { projectID }
    public init(projectID: RowID, kind: DatabaseKind, host: String = "", port: Int? = nil, database: String, user: String = "",
                sshHost: String? = nil, hiddenColumns: [String] = [], canWrite: Bool? = nil, isEncrypted: Bool? = nil, testedAt: Date? = nil,
                problem: String? = nil) {
        self.projectID = projectID; self.kind = kind; self.host = host; self.port = port; self.database = database; self.user = user
        self.sshHost = sshHost; self.hiddenColumns = hiddenColumns; self.canWrite = canWrite; self.isEncrypted = isEncrypted; self.testedAt = testedAt
        self.problem = problem
    }

    /// Which database this is, as it's kept with each look-up.
    public var source: String { Self.source(kind, host: host, port: port, database: database, sshHost: sshHost) }
    static func source(_ kind: DatabaseKind, host: String, port: Int?, database: String, sshHost: String?) -> String {
        kind == .sqlite ? database : "\(database) on \(host)\(port.map { ", port \($0)" } ?? "")\(sshHost.map { ", through \($0)" } ?? "")"
    }

    /// What goes over the network can be read on the way: nothing encrypts it, and the server isn't this Mac or reached through SSH.
    public var isExposed: Bool {
        kind != .sqlite && isEncrypted == false && sshHost == nil && !(["localhost", "::1", ""].contains(host.lowercased()) || host.hasPrefix("127."))
    }
}

/// One question to a project's database, with what came back.
public struct Lookup: Codable, Sendable, Hashable, Identifiable {
    public enum State: String, Codable, Sendable { case waiting, done, failed, refused }
    public var id: RowID
    /// "L1", counted within its request or chat.
    public var label: String
    public var requestID: RowID?
    public var chatID: RowID?
    public var projectID: RowID
    public var stage: Stage
    public var sql: String
    public var why: String
    public var state: State
    public var columns: [String]
    public var rows: [[String?]]
    /// There were more rows than the app takes.
    public var isCut: Bool
    /// Columns whose values were left out.
    public var hidden: [String]
    /// The database it was asked of, such as "orders on db.example.com, port 5432". Nil when it was saved before the app kept that.
    public var source: String?
    public var problem: String?
    public var seconds: Double
    public var createdAt: Date
    public var ranAt: Date?
    public init(id: RowID, label: String, requestID: RowID? = nil, chatID: RowID? = nil, projectID: RowID, stage: Stage, sql: String, why: String,
                state: State = .waiting, columns: [String] = [], rows: [[String?]] = [], isCut: Bool = false, hidden: [String] = [],
                source: String? = nil, problem: String? = nil, seconds: Double = 0, createdAt: Date, ranAt: Date? = nil) {
        self.id = id; self.label = label; self.requestID = requestID; self.chatID = chatID; self.projectID = projectID; self.stage = stage
        self.sql = sql; self.why = why; self.state = state; self.columns = columns; self.rows = rows; self.isCut = isCut; self.hidden = hidden
        self.source = source; self.problem = problem; self.seconds = seconds; self.createdAt = createdAt; self.ranAt = ranAt
    }
}

extension Lookup {
    /// Its rows come from another database than this one.
    public func isElsewhere(than link: DatabaseLink?) -> Bool {
        guard let source, let link else { return false }
        return source != link.source
    }
}

/// The same question asked again later.
public struct LookupDifference: Sendable, Hashable, Identifiable {
    public var before: Lookup
    public var now: Lookup
    public var id: RowID { before.id }
    public var hasChanged: Bool { now.state != .done || before.columns != now.columns || before.rows != now.rows || before.isCut != now.isCut }
    /// Asked of another database than before, so a difference may not be a change.
    public var isElsewhere: Bool { before.source != nil && now.source != nil && before.source != now.source }
    public init(before: Lookup, now: Lookup) { self.before = before; self.now = now }
}
