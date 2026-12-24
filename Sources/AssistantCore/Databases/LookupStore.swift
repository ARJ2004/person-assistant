import Foundation

/// What a step or a chat asks to have looked up. The app gives it an id of its own.
public struct LookupDraft: Codable, Sendable, Hashable {
    public var id: String?
    public var sql: String
    public var why: String
    public init(id: String? = nil, sql: String, why: String) { self.id = id; self.sql = sql; self.why = why }
}

extension Lookup {
    /// Said of one that was cut off. Trying again asks it again.
    static let stopped = "It was stopped before the database answered."

    /// The rows as the AI sees them, one line for each.
    var lines: [String] {
        rows.map { row in row.map { Self.onOneLine($0 ?? "NULL") }.joined(separator: " | ") }
    }
    static func onOneLine(_ value: String) -> String {
        value.replacingOccurrences(of: "\r\n", with: "\\n").replacingOccurrences(of: "\n", with: "\\n")
    }
}

/// What the app keeps about a project's database besides the connection itself.
struct DatabaseState: Equatable {
    var link: DatabaseLink?
    var guesses: [DatabaseGuess]?
    var guessedAt: Date?
    var askedAt: Date?
    var declinedAt: Date?
}

extension Store {
    // MARK: A project's database

    func databaseState(of project: RowID) throws -> DatabaseState {
        guard let row = try database.query("SELECT * FROM project_database WHERE project_id = ?", [.text(project)]).first else { return DatabaseState() }
        var state = DatabaseState(guesses: try row.json("guesses_json"), guessedAt: row.date("guessed_at"), askedAt: row.date("asked_at"),
                                  declinedAt: row.date("declined_at"))
        if let kind: DatabaseKind = row.value("kind") {
            state.link = DatabaseLink(
                projectID: project, kind: kind, host: row.string("host") ?? "", port: row.int("port"), database: row.string("database_name") ?? "",
                user: row.string("user_name") ?? "", sshHost: row.string("ssh_host"), hiddenColumns: try row.json("hidden_json") ?? [],
                canWrite: row.int("can_write").map { $0 != 0 }, isEncrypted: row.int("is_encrypted").map { $0 != 0 }, testedAt: row.date("tested_at"), problem: row.string("problem"))
        }
        return state
    }
    /// The project's own list, which outlasts a connection.
    func hiddenColumns(of project: RowID) throws -> [String] {
        try database.query("SELECT hidden_json FROM project_database WHERE project_id = ?", [.text(project)]).first?.json("hidden_json") ?? []
    }

    func save(_ link: DatabaseLink) throws {
        try setDatabase(link.projectID, [
            ("kind", .text(link.kind.rawValue)), ("host", .text(link.host)), ("port", DBValue(link.port)), ("database_name", .text(link.database)),
            ("user_name", .text(link.user)), ("ssh_host", DBValue(link.sshHost)), ("hidden_json", .text(try JSON.encode(link.hiddenColumns))),
            ("can_write", link.canWrite.map { DBValue($0) } ?? .null), ("is_encrypted", link.isEncrypted.map { DBValue($0) } ?? .null),
            ("tested_at", DBValue(link.testedAt)), ("problem", DBValue(link.problem))])
    }
    func removeLink(of project: RowID) throws {
        try setDatabase(project, ["kind", "host", "port", "database_name", "user_name", "ssh_host", "can_write", "is_encrypted", "tested_at", "problem"].map { ($0, .null) })
    }
    /// The names are the app's own, never anyone's text.
    func setDatabase(_ project: RowID, _ values: [(name: String, value: DBValue)]) throws {
        try write {
            guard try self.project(project) != nil else { return }
            try database.run("INSERT INTO project_database (project_id) VALUES (?) ON CONFLICT (project_id) DO NOTHING", [.text(project)])
            try database.run("UPDATE project_database SET \(values.map { "\($0.name) = ?" }.joined(separator: ", ")) WHERE project_id = ?",
                             values.map(\.value) + [.text(project)])
        }
    }

    // MARK: Look-ups

    public func lookups(of request: RowID) throws -> [Lookup] {
        try database.query("SELECT * FROM lookup WHERE request_id = ? ORDER BY created_at, rowid", [.text(request)]).map(Self.lookup)
    }
    public func lookups(ofChat chat: RowID) throws -> [Lookup] {
        try database.query("SELECT * FROM lookup WHERE chat_id = ? ORDER BY created_at, rowid", [.text(chat)]).map(Self.lookup)
    }
    /// The ones a run waits for, or was given.
    func lookups(forRun run: RowID) throws -> [Lookup] {
        try database.query("SELECT * FROM lookup WHERE run_id = ? ORDER BY created_at, rowid", [.text(run)]).map(Self.lookup)
    }

    /// Saves what was asked for, for the run that goes on with the answers.
    func insert(_ drafts: [LookupDraft], for run: Run, project: RowID) throws {
        let count = try run.requestID.map { try lookups(of: $0).count } ?? run.chatID.map { try lookups(ofChat: $0).count } ?? 0
        // After the message or the step that asked, in an order that lasts.
        let now = Date()
        for (index, draft) in drafts.enumerated() {
            try insert(Lookup(
                id: newID(), label: "L\(count + index + 1)", requestID: run.requestID, chatID: run.chatID, projectID: project, stage: run.stage,
                sql: draft.sql.trimmingCharacters(in: .whitespacesAndNewlines),
                why: String(draft.why.split(whereSeparator: \.isNewline).joined(separator: " ").prefix(200)),
                createdAt: now.addingTimeInterval(Double(index + 1) / 1000)), run: run.id)
        }
    }
    func insert(_ lookup: Lookup, run: RowID?) throws {
        try write {
            try database.run("""
                INSERT INTO lookup (id, label, project_id, request_id, chat_id, run_id, stage, sql_text, why, state, columns_json, rows_json,
                  is_cut, hidden_json, source, problem, seconds, created_at, ran_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """, [
                .text(lookup.id), .text(lookup.label), .text(lookup.projectID), DBValue(lookup.requestID), DBValue(lookup.chatID), DBValue(run),
                .text(lookup.stage.rawValue), .text(lookup.sql), .text(lookup.why), .text(lookup.state.rawValue), .text(try JSON.encode(lookup.columns)),
                .text(try JSON.encode(lookup.rows)), DBValue(lookup.isCut), .text(try JSON.encode(lookup.hidden)), DBValue(lookup.source),
                DBValue(lookup.problem), .double(lookup.seconds), DBValue(lookup.createdAt), DBValue(lookup.ranAt)
            ])
        }
    }
    func update(_ lookup: Lookup) throws {
        try write {
            try database.run("""
                UPDATE lookup SET state = ?, columns_json = ?, rows_json = ?, is_cut = ?, hidden_json = ?, source = ?, problem = ?, seconds = ?,
                  ran_at = ? WHERE id = ?
                """, [
                .text(lookup.state.rawValue), .text(try JSON.encode(lookup.columns)), .text(try JSON.encode(lookup.rows)), DBValue(lookup.isCut),
                .text(try JSON.encode(lookup.hidden)), DBValue(lookup.source), DBValue(lookup.problem), .double(lookup.seconds), DBValue(lookup.ranAt), .text(lookup.id)
            ])
        }
    }
    /// The run was stopped, so nothing waits for these any more.
    func stopLookups(ofRun run: RowID) throws {
        try database.run("UPDATE lookup SET state = 'failed', problem = ? WHERE run_id = ? AND state = 'waiting'", [.text(Lookup.stopped), .text(run)])
    }
    /// Another run takes the place of one that was stopped while its look-ups were going on.
    func moveLookups(from old: RowID, to new: RowID) throws {
        try database.run("UPDATE lookup SET state = 'waiting', problem = NULL WHERE run_id = ? AND state = 'failed' AND problem = ?",
                         [.text(old), .text(Lookup.stopped)])
        try database.run("UPDATE lookup SET run_id = ? WHERE run_id = ?", [.text(new), .text(old)])
    }
    private static func lookup(_ row: DBRow) throws -> Lookup {
        Lookup(
            id: try row.text("id"), label: try row.text("label"), requestID: row.string("request_id"), chatID: row.string("chat_id"),
            projectID: try row.text("project_id"), stage: try row.required("stage"), sql: try row.text("sql_text"), why: try row.text("why"),
            state: try row.required("state"), columns: try row.json("columns_json") ?? [], rows: try row.json("rows_json") ?? [],
            isCut: row.bool("is_cut"), hidden: try row.json("hidden_json") ?? [], source: row.string("source"), problem: row.string("problem"),
            seconds: row.double("seconds") ?? 0,
            createdAt: row.date("created_at") ?? Date(), ranAt: row.date("ran_at"))
    }
}
