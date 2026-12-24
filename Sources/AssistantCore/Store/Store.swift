import Foundation

/// Typed reads and writes. Holds no rules: those live in the services.
public struct Store: Sendable {
    public let database: Database

    public init(url: URL?, backupFolder: URL? = nil) throws {
        database = try Database(url: url)
        try Schema.migrate(database, backupFolder: backupFolder)
    }

    @discardableResult
    func write<T>(_ body: () throws -> T) throws -> T { try database.write(body) }

    // MARK: Settings

    public func setting<T: Decodable>(_ key: String, as type: T.Type = T.self) -> T? {
        try? database.query("SELECT value_json FROM setting WHERE key = ?", [.text(key)]).first?.json("value_json")
    }
    public func saveSetting<T: Encodable>(_ key: String, _ value: T) throws {
        let text = try JSON.encode(value)
        try write {
            try database.run("""
                INSERT INTO setting (key, value_json) VALUES (?, ?)
                ON CONFLICT (key) DO UPDATE SET value_json = excluded.value_json
                """, [.text(key), .text(text)])
        }
    }
    public func appSettings() -> AppSettings { setting("app") ?? AppSettings() }

    // MARK: Projects

    public func projects(archived: Bool = false) throws -> [Project] {
        try database.query("""
            SELECT * FROM project WHERE (archived_at IS NOT NULL) = ? ORDER BY name COLLATE NOCASE
            """, [DBValue(archived)]).map(Self.project)
    }
    public func project(_ id: RowID) throws -> Project? {
        try database.query("SELECT * FROM project WHERE id = ?", [.text(id)]).first.map(Self.project)
    }
    public func folders(of project: RowID) throws -> [ProjectFolder] {
        try database.query("""
            SELECT * FROM project_folder WHERE project_id = ? ORDER BY is_primary DESC, path
            """, [.text(project)]).map {
            ProjectFolder(id: try $0.text("id"), projectID: project, path: try $0.text("path"),
                          isPrimary: $0.bool("is_primary"))
        }
    }
    func save(_ project: Project) throws {
        try write {
            try database.run("""
                INSERT INTO project (id, name, words, speech_words_json, engine, guide_path, reply_language, skip_brief_for_questions,
                  editor, blocked_json, checks_json, archived_at, created_at)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT (id) DO UPDATE SET name = excluded.name, words = excluded.words, speech_words_json = excluded.speech_words_json,
                  engine = excluded.engine, guide_path = excluded.guide_path,
                  reply_language = excluded.reply_language,
                  skip_brief_for_questions = excluded.skip_brief_for_questions, editor = excluded.editor,
                  blocked_json = excluded.blocked_json, checks_json = excluded.checks_json,
                  archived_at = excluded.archived_at
                """, [
                .text(project.id), .text(project.name), .text(project.words), .text(try JSON.encode(project.speechWords)), DBValue(project.engine?.rawValue),
                DBValue(project.guidePath), .text(project.replyLanguage.rawValue),
                DBValue(project.skipBriefForQuestions), DBValue(project.editor?.rawValue),
                .text(try JSON.encode(project.blockedFiles)), .text(try JSON.encode(project.checkCommands)),
                DBValue(project.archivedAt), DBValue(project.createdAt)
            ])
        }
    }
    func setFolders(_ paths: [String], of project: RowID) throws {
        try write {
            try database.run("DELETE FROM project_folder WHERE project_id = ?", [.text(project)])
            for (index, path) in paths.enumerated() {
                try database.run("INSERT INTO project_folder (id, project_id, path, is_primary) VALUES (?,?,?,?)",
                                 [.text(newID()), .text(project), .text(path), DBValue(index == 0)])
            }
        }
    }
    private static func project(_ row: DBRow) throws -> Project {
        Project(
            id: try row.text("id"), name: try row.text("name"), words: try row.text("words"),
            speechWords: try row.json("speech_words_json") ?? [], engine: row.value("engine"), guidePath: row.string("guide_path"),
            replyLanguage: row.value("reply_language") ?? .english,
            skipBriefForQuestions: row.bool("skip_brief_for_questions"), editor: row.value("editor"),
            blockedFiles: try row.json("blocked_json") ?? [], checkCommands: try row.json("checks_json") ?? [],
            archivedAt: row.date("archived_at"), createdAt: row.date("created_at") ?? Date())
    }

    // MARK: Requests

    public func request(_ id: RowID) throws -> Request? {
        try database.query("SELECT * FROM request WHERE id = ? AND deleting_at IS NULL", [.text(id)])
            .first.map(Self.request)
    }
    public func requests(in project: RowID? = nil, states: [RequestState]? = nil, type: RequestType? = nil,
                         limit: Int = 500) throws -> [Request] {
        var sql = "SELECT * FROM request WHERE deleting_at IS NULL"
        var values: [DBValue] = []
        if let project { sql += " AND project_id = ?"; values.append(.text(project)) }
        if let type { sql += " AND type = ?"; values.append(.text(type.rawValue)) }
        if let states {
            sql += " AND state IN (\(states.map { _ in "?" }.joined(separator: ",")))"
            values += states.map { .text($0.rawValue) }
        }
        return try database.query(sql + " ORDER BY updated_at DESC LIMIT \(limit)", values).map(Self.request)
    }
    func insert(_ request: Request) throws {
        try write {
            try database.run("""
                INSERT INTO request (id, project_id, title, type, state, sender, channel, received_at, created_at, updated_at)
                VALUES (?,?,?,?,?,?,?,?,?,?)
                """, [
                .text(request.id), DBValue(request.projectID), .text(request.title), DBValue(request.type?.rawValue),
                .text(request.state.rawValue), .text(request.sender), .text(request.channel),
                DBValue(request.receivedAt), DBValue(request.createdAt), DBValue(request.updatedAt)
            ])
        }
    }
    /// Saves the plain facts of a request. The state changes only through `RequestFlow`.
    func updateDetails(_ request: Request) throws {
        try write {
            try database.run("""
                UPDATE request SET project_id = ?, title = ?, type = ?, sender = ?, channel = ?, received_at = ?,
                  context_json = ?, updated_at = ? WHERE id = ?
                """, [
                DBValue(request.projectID), .text(request.title), DBValue(request.type?.rawValue),
                .text(request.sender), .text(request.channel), DBValue(request.receivedAt),
                DBValue(try request.context.map(JSON.encode)), DBValue(Date()), .text(request.id)
            ])
        }
    }
    func setState(_ state: RequestState, resume: RequestState?, of request: RowID) throws {
        try database.run("UPDATE request SET state = ?, resume_state = ?, updated_at = ? WHERE id = ?",
                         [.text(state.rawValue), DBValue(resume?.rawValue), DBValue(Date()), .text(request)])
    }
    private static func request(_ row: DBRow) throws -> Request {
        Request(
            id: try row.text("id"), projectID: row.string("project_id"), title: try row.text("title"),
            type: row.value("type"), state: try row.required("state"), resumeState: row.value("resume_state"),
            sender: try row.text("sender"), channel: try row.text("channel"), receivedAt: row.date("received_at"),
            context: try row.json("context_json"), createdAt: row.date("created_at") ?? Date(),
            updatedAt: row.date("updated_at") ?? Date())
    }

    // MARK: Sources

    public func sources(of request: RowID) throws -> [Source] {
        try database.query("""
            SELECT s.* FROM source s JOIN request_source r ON r.source_id = s.id
            WHERE r.request_id = ? ORDER BY r.position
            """, [.text(request)]).map(Self.source)
    }
    func insert(_ source: Source, for request: RowID) throws {
        try write {
            try database.run("""
                INSERT INTO source (id, kind, original_name, text, relative_path, readable_path, sha256, detail, created_at)
                VALUES (?,?,?,?,?,?,?,?,?)
                """, [
                .text(source.id), .text(source.kind.rawValue), DBValue(source.originalName), DBValue(source.text),
                DBValue(source.relativePath), DBValue(source.readablePath), .text(source.sha256),
                .text(source.detail), DBValue(source.createdAt)
            ])
            try link(source: source.id, to: request)
        }
    }
    func link(source: RowID, to request: RowID) throws {
        try database.run("""
            INSERT INTO request_source (request_id, source_id, position)
            VALUES (?, ?, (SELECT COALESCE(MAX(position), -1) + 1 FROM request_source WHERE request_id = ?))
            """, [.text(request), .text(source), .text(request)])
    }
    func removeSource(_ source: RowID, from request: RowID) throws {
        try write {
            try database.run("DELETE FROM request_source WHERE request_id = ? AND source_id = ?",
                             [.text(request), .text(source)])
            try removeUnusedSources()
        }
    }
    func removeUnusedSources() throws {
        try database.run("DELETE FROM source WHERE id NOT IN (SELECT source_id FROM request_source)")
    }
    private static func source(_ row: DBRow) throws -> Source {
        Source(
            id: try row.text("id"), kind: try row.required("kind"), originalName: row.string("original_name"),
            text: row.string("text"), relativePath: row.string("relative_path"),
            readablePath: row.string("readable_path"), sha256: try row.text("sha256"),
            detail: try row.text("detail"), createdAt: row.date("created_at") ?? Date())
    }

    // MARK: Conversations

    /// The newest conversation of an owner for one purpose.
    func session(of owner: RowID, purpose: String) throws -> EngineSession? {
        try database.query("""
            SELECT * FROM engine_session WHERE owner_id = ? AND purpose = ? ORDER BY created_at DESC, rowid DESC LIMIT 1
            """, [.text(owner), .text(purpose)]).first.map(Self.session)
    }
    func session(_ id: RowID) throws -> EngineSession? {
        try database.query("SELECT * FROM engine_session WHERE id = ?", [.text(id)]).first.map(Self.session)
    }
    public func sessions(of owner: RowID) throws -> [EngineSession] {
        try database.query("SELECT * FROM engine_session WHERE owner_id = ? ORDER BY created_at", [.text(owner)])
            .map(Self.session)
    }
    func insert(_ session: EngineSession) throws {
        try write {
            try database.run("""
                INSERT INTO engine_session (id, owner_id, engine, external_id, purpose, cwd, replaces_id, created_at)
                VALUES (?,?,?,?,?,?,?,?)
                """, [
                .text(session.id), .text(session.ownerID), .text(session.engine.rawValue), .text(session.externalID),
                .text(session.purpose), .text(session.workingFolder), DBValue(session.replacesID),
                DBValue(session.createdAt)
            ])
        }
    }
    func setExternalID(_ external: String, of session: RowID) throws {
        try write {
            try database.run("UPDATE engine_session SET external_id = ? WHERE id = ?", [.text(external), .text(session)])
        }
    }
    func deleteSessions(of owner: RowID) throws {
        try write { try database.run("DELETE FROM engine_session WHERE owner_id = ?", [.text(owner)]) }
    }
    private static func session(_ row: DBRow) throws -> EngineSession {
        EngineSession(
            id: try row.text("id"), ownerID: try row.text("owner_id"), engine: try row.required("engine"),
            externalID: try row.text("external_id"), purpose: try row.text("purpose"),
            workingFolder: try row.text("cwd"), replacesID: row.string("replaces_id"),
            createdAt: row.date("created_at") ?? Date())
    }

    // MARK: Runs

    func insert(_ run: Run) throws {
        try write {
            try database.run("""
                INSERT INTO run (id, request_id, chat_id, meeting_id, project_id, session_id, engine, stage, attempt,
                  state, priority, spec_json, code_state, queued_at)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """, [
                .text(run.id), DBValue(run.requestID), DBValue(run.chatID), DBValue(run.meetingID),
                DBValue(run.projectID), DBValue(run.sessionID), .text(run.engine.rawValue), .text(run.stage.rawValue),
                DBValue(run.attempt), .text(run.state.rawValue), DBValue(run.priority),
                .text(try JSON.encode(run.spec)), DBValue(run.codeState), DBValue(run.queuedAt)
            ])
        }
    }
    func update(_ run: Run) throws {
        try write {
            try database.run("""
                UPDATE run SET state = ?, session_id = ?, spec_json = ?, result = ?, failure_json = ?, pid = ?,
                  pid_started_at = ?, engine_version = ?, code_state = ?, started_at = ?, ended_at = ? WHERE id = ?
                """, [
                .text(run.state.rawValue), DBValue(run.sessionID), .text(try JSON.encode(run.spec)), DBValue(run.result),
                DBValue(try run.failure.map(JSON.encode)), DBValue(run.pid.map(Int.init)),
                DBValue(run.pidStartedAt.map { Int($0) }), DBValue(run.engineVersion), DBValue(run.codeState),
                DBValue(run.startedAt), DBValue(run.endedAt), .text(run.id)
            ])
        }
    }
    public func run(_ id: RowID) throws -> Run? {
        try database.query("SELECT * FROM run WHERE id = ?", [.text(id)]).first.map(Self.run)
    }
    public func runs(states: [RunState]) throws -> [Run] {
        try database.query("""
            SELECT * FROM run WHERE state IN (\(states.map { _ in "?" }.joined(separator: ",")))
            ORDER BY priority DESC, queued_at, rowid
            """, states.map { .text($0.rawValue) }).map(Self.run)
    }
    /// All runs of a request, chat, meeting or project, oldest first.
    public func runs(of owner: RowID) throws -> [Run] {
        try database.query("""
            SELECT * FROM run WHERE request_id = ?1 OR chat_id = ?1 OR meeting_id = ?1
              OR (project_id = ?1 AND request_id IS NULL AND chat_id IS NULL AND meeting_id IS NULL)
            ORDER BY queued_at, rowid
            """, [.text(owner)]).map(Self.run)
    }
    public func openRun(of owner: RowID) throws -> Run? { try runs(of: owner).last { $0.state.isOpen } }

    private static func run(_ row: DBRow) throws -> Run {
        guard let spec: RunSpec = try row.json("spec_json") else { throw DatabaseError(message: "a run has no input") }
        return Run(
            id: try row.text("id"), requestID: row.string("request_id"), chatID: row.string("chat_id"),
            meetingID: row.string("meeting_id"), projectID: row.string("project_id"),
            sessionID: row.string("session_id"), engine: try row.required("engine"), stage: try row.required("stage"),
            attempt: row.int("attempt") ?? 1, state: try row.required("state"), priority: row.int("priority") ?? 0,
            spec: spec, result: row.string("result"), failure: try row.json("failure_json"),
            pid: row.int("pid").map(Int32.init), pidStartedAt: row.int64("pid_started_at"),
            engineVersion: row.string("engine_version"), codeState: row.string("code_state"),
            queuedAt: row.date("queued_at") ?? Date(), startedAt: row.date("started_at"), endedAt: row.date("ended_at"))
    }

    // MARK: Attention

    public func attention() throws -> [AttentionItem] {
        try database.query("""
            SELECT a.* FROM attention_item a LEFT JOIN request r ON r.id = a.request_id
            WHERE a.state = 'open' AND r.deleting_at IS NULL
            ORDER BY a.blocks_work DESC, a.created_at, a.rowid
            """).map(Self.item)
    }
    public func item(_ id: RowID) throws -> AttentionItem? {
        try database.query("SELECT * FROM attention_item WHERE id = ? AND state = 'open'", [.text(id)])
            .first.map(Self.item)
    }
    /// Opens an item, or refreshes the words of one that is already open for the same thing. When it's now a
    /// different kind of item, such as a guide that's ready after a failed try, it takes the old one's place.
    @discardableResult
    func open(_ item: AttentionItem) throws -> RowID {
        try write {
            let row = try database.query("SELECT id, kind FROM attention_item WHERE dedupe_key = ? AND state = 'open'",
                                         [.text(item.dedupeKey)]).first
            if let row, row.string("kind") != item.kind.rawValue {
                try close(try row.text("id"))
            } else if let row {
                let id = try row.text("id")
                try database.run("UPDATE attention_item SET need = ?, why = ?, payload_json = ? WHERE id = ?",
                                 [.text(item.need), .text(item.why), .text(item.payload), .text(id)])
                return id
            }
            try database.run("""
                INSERT INTO attention_item (id, request_id, meeting_id, project_id, run_id, kind, need, why, blocks_work,
                  payload_json, dedupe_key, created_at)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                """, [
                .text(item.id), DBValue(item.requestID), DBValue(item.meetingID), DBValue(item.projectID),
                DBValue(item.runID), .text(item.kind.rawValue), .text(item.need), .text(item.why),
                DBValue(item.blocksWork), .text(item.payload), .text(item.dedupeKey), DBValue(item.createdAt)
            ])
            return item.id
        }
    }
    func close(dedupeKey: String, as state: String = "resolved") throws {
        try write {
            try database.run("UPDATE attention_item SET state = ?, resolved_at = ? WHERE dedupe_key = ? AND state = 'open'",
                             [.text(state), DBValue(Date()), .text(dedupeKey)])
        }
    }
    func closeItems(of request: RowID, as state: String = "withdrawn") throws {
        try write {
            try database.run("UPDATE attention_item SET state = ?, resolved_at = ? WHERE request_id = ? AND state = 'open'",
                             [.text(state), DBValue(Date()), .text(request)])
        }
    }
    func close(_ item: RowID) throws {
        try write {
            try database.run("UPDATE attention_item SET state = 'resolved', resolved_at = ? WHERE id = ?",
                             [DBValue(Date()), .text(item)])
        }
    }
    public func markNotified(_ item: RowID) throws {
        try database.run("UPDATE attention_item SET notified_at = ? WHERE id = ?", [DBValue(Date()), .text(item)])
    }
    private static func item(_ row: DBRow) throws -> AttentionItem {
        AttentionItem(
            id: try row.text("id"), requestID: row.string("request_id"), meetingID: row.string("meeting_id"),
            projectID: row.string("project_id"), runID: row.string("run_id"), kind: try row.required("kind"),
            need: try row.text("need"), why: try row.text("why"), blocksWork: row.bool("blocks_work"),
            payload: try row.text("payload_json"), dedupeKey: try row.text("dedupe_key"),
            createdAt: row.date("created_at") ?? Date(), notifiedAt: row.date("notified_at"))
    }

    // MARK: Questions

    public func questions(of request: RowID) throws -> [Question] {
        try database.query("SELECT * FROM question WHERE request_id = ? ORDER BY number", [.text(request)])
            .map(Self.question)
    }
    public func questions(ofItem item: RowID) throws -> [Question] {
        try database.query("SELECT * FROM question WHERE item_id = ? ORDER BY number", [.text(item)])
            .map(Self.question)
    }
    func insert(_ question: Question) throws {
        try database.run("""
            INSERT INTO question (id, item_id, request_id, number, text, depends, choices_json, suggestion)
            VALUES (?,?,?,?,?,?,?,?)
            """, [
            .text(question.id), .text(question.itemID), .text(question.requestID), DBValue(question.number),
            .text(question.text), .text(question.depends), .text(try JSON.encode(question.choices)),
            .text(question.suggestion)
        ])
    }
    func answer(_ question: RowID, kind: AnswerKind, text: String) throws {
        try database.run("UPDATE question SET answer_kind = ?, answer = ?, answered_at = ? WHERE id = ?",
                         [.text(kind.rawValue), .text(text), DBValue(Date()), .text(question)])
    }
    private static func question(_ row: DBRow) throws -> Question {
        Question(
            id: try row.text("id"), itemID: try row.text("item_id"), requestID: try row.text("request_id"),
            number: row.int("number") ?? 1, text: try row.text("text"), depends: try row.text("depends"),
            choices: try row.json("choices_json") ?? [], suggestion: try row.text("suggestion"),
            answerKind: row.value("answer_kind"), answer: row.string("answer"), answeredAt: row.date("answered_at"))
    }

    // MARK: Briefs and reports

    public func briefs(of request: RowID) throws -> [Brief] {
        try database.query("SELECT * FROM brief WHERE request_id = ? ORDER BY version", [.text(request)]).map { row in
            guard let body: BriefBody = try row.json("body_json") else { throw DatabaseError(message: "a brief is empty") }
            return Brief(id: try row.text("id"), requestID: request, version: row.int("version") ?? 1,
                         writtenByUser: row.bool("by_user"), body: body, acceptedAt: row.date("accepted_at"),
                         createdAt: row.date("created_at") ?? Date())
        }
    }
    func addBrief(_ body: BriefBody, byUser: Bool, accepted: Bool, to request: RowID) throws {
        try write {
            try database.run("""
                INSERT INTO brief (id, request_id, version, by_user, body_json, accepted_at, created_at)
                VALUES (?, ?, (SELECT COALESCE(MAX(version), 0) + 1 FROM brief WHERE request_id = ?), ?, ?, ?, ?)
                """, [
                .text(newID()), .text(request), .text(request), DBValue(byUser), .text(try JSON.encode(body)),
                DBValue(accepted ? Date() : nil), DBValue(Date())
            ])
        }
    }
    func acceptBrief(_ id: RowID) throws {
        try database.run("UPDATE brief SET accepted_at = ? WHERE id = ?", [DBValue(Date()), .text(id)])
    }

    public func reports(of request: RowID) throws -> [Report] {
        try database.query("SELECT * FROM report WHERE request_id = ? ORDER BY version", [.text(request)]).map { row in
            guard let body: ReportBody = try row.json("body_json") else {
                throw DatabaseError(message: "a report is empty")
            }
            return Report(id: try row.text("id"), requestID: request, briefID: try row.text("brief_id"),
                          version: row.int("version") ?? 1, body: body, sha256: try row.text("sha256"),
                          codeState: row.string("code_state"), checkedAt: row.date("checked_at"),
                          createdAt: row.date("created_at") ?? Date())
        }
    }
    public func claims(of report: RowID) throws -> [Claim] {
        try database.query("SELECT * FROM claim WHERE report_id = ? ORDER BY position", [.text(report)]).map { row in
            Claim(id: try row.text("id"), reportID: report, key: try row.text("key"), text: try row.text("text"),
                  status: try row.required("status"), verdict: try row.required("verdict"),
                  note: try row.text("note"), evidence: try row.json("evidence_json") ?? [])
        }
    }
    func insert(_ report: Report, claims: [Claim]) throws {
        try write {
            try database.run("""
                INSERT INTO report (id, request_id, brief_id, version, body_json, sha256, code_state, created_at)
                VALUES (?,?,?,?,?,?,?,?)
                """, [
                .text(report.id), .text(report.requestID), .text(report.briefID), DBValue(report.version),
                .text(try JSON.encode(report.body)), .text(report.sha256), DBValue(report.codeState),
                DBValue(report.createdAt)
            ])
            for (index, claim) in claims.enumerated() {
                try database.run("""
                    INSERT INTO claim (id, report_id, key, text, status, verdict, note, evidence_json, position)
                    VALUES (?,?,?,?,?,?,?,?,?)
                    """, [
                    .text(claim.id), .text(report.id), .text(claim.key), .text(claim.text),
                    .text(claim.status.rawValue), .text(claim.verdict.rawValue), .text(claim.note),
                    .text(try JSON.encode(claim.evidence)), DBValue(index)
                ])
            }
        }
    }
    func update(_ claim: Claim) throws {
        try database.run("UPDATE claim SET verdict = ?, note = ?, evidence_json = ? WHERE id = ?",
                         [.text(claim.verdict.rawValue), .text(claim.note), .text(try JSON.encode(claim.evidence)),
                          .text(claim.id)])
    }
    func markChecked(_ report: RowID) throws {
        try database.run("UPDATE report SET checked_at = ? WHERE id = ?", [DBValue(Date()), .text(report)])
    }

    // MARK: Decisions, follow-ups and the timeline

    public func decisions(of request: RowID) throws -> [Decision] {
        try database.query("SELECT * FROM decision WHERE request_id = ? ORDER BY created_at, rowid", [.text(request)])
            .map { row in
                Decision(id: try row.text("id"), requestID: request, reportID: row.string("report_id"),
                         kind: try row.required("kind"), option: row.int("option"), note: try row.text("note"),
                         createdAt: row.date("created_at") ?? Date())
            }
    }
    func insert(_ decision: Decision, shown: String) throws {
        try database.run("""
            INSERT INTO decision (id, request_id, report_id, kind, option, note, shown_sha256, created_at)
            VALUES (?,?,?,?,?,?,?,?)
            """, [
            .text(decision.id), .text(decision.requestID), DBValue(decision.reportID), .text(decision.kind.rawValue),
            DBValue(decision.option), .text(decision.note), .text(shown), DBValue(decision.createdAt)
        ])
    }
    public func followUps(of request: RowID) throws -> [FollowUp] {
        try database.query("SELECT * FROM follow_up WHERE request_id = ? ORDER BY created_at, rowid", [.text(request)])
            .map { row in
                FollowUp(id: try row.text("id"), requestID: request, question: try row.text("question"),
                         answer: row.string("answer"), createdAt: row.date("created_at") ?? Date(),
                         answeredAt: row.date("answered_at"))
            }
    }
    func addFollowUp(_ question: String, to request: RowID) throws {
        try database.run("INSERT INTO follow_up (id, request_id, question, created_at) VALUES (?,?,?,?)",
                         [.text(newID()), .text(request), .text(question), DBValue(Date())])
    }
    func answerFollowUps(_ answer: String, of request: RowID) throws {
        try database.run("UPDATE follow_up SET answer = ?, answered_at = ? WHERE request_id = ? AND answer IS NULL",
                         [.text(answer), DBValue(Date()), .text(request)])
    }
    public func timeline(of request: RowID) throws -> [TimelineEvent] {
        try database.query("SELECT * FROM event WHERE request_id = ? ORDER BY id", [.text(request)]).map { row in
            TimelineEvent(id: row.int64("id") ?? 0, requestID: request, kind: try row.text("kind"),
                          detail: try row.text("detail"), createdAt: row.date("created_at") ?? Date())
        }
    }
    func log(_ kind: String, _ detail: String = "", for request: RowID) throws {
        try database.run("INSERT INTO event (request_id, kind, detail, created_at) VALUES (?,?,?,?)",
                         [.text(request), .text(kind), .text(detail), DBValue(Date())])
    }

    // MARK: Chats

    public func chats(in project: RowID? = nil) throws -> [ChatThread] {
        let rows = try project.map {
            try database.query("SELECT * FROM chat WHERE project_id = ? ORDER BY updated_at DESC", [.text($0)])
        } ?? database.query("SELECT * FROM chat ORDER BY updated_at DESC")
        return try rows.map(Self.chat)
    }
    public func chat(_ id: RowID) throws -> ChatThread? {
        try database.query("SELECT * FROM chat WHERE id = ?", [.text(id)]).first.map(Self.chat)
    }
    func save(_ chat: ChatThread) throws {
        try write {
            try database.run("""
                INSERT INTO chat (id, project_id, request_id, title, created_at, updated_at) VALUES (?,?,?,?,?,?)
                ON CONFLICT (id) DO UPDATE SET title = excluded.title, updated_at = excluded.updated_at
                """, [.text(chat.id), .text(chat.projectID), DBValue(chat.requestID), .text(chat.title),
                      DBValue(chat.createdAt), DBValue(chat.updatedAt)])
        }
    }
    public func messages(of chat: RowID) throws -> [ChatMessage] {
        try database.query("SELECT * FROM chat_message WHERE chat_id = ? ORDER BY created_at, rowid", [.text(chat)])
            .map { row in
                ChatMessage(id: try row.text("id"), chatID: chat, author: try row.required("author"),
                            text: try row.text("text"), runID: row.string("run_id"),
                            createdAt: row.date("created_at") ?? Date())
            }
    }
    func insert(_ message: ChatMessage) throws {
        try write {
            try database.run("INSERT INTO chat_message (id, chat_id, author, text, run_id, created_at) VALUES (?,?,?,?,?,?)",
                             [.text(message.id), .text(message.chatID), .text(message.author.rawValue),
                              .text(message.text), DBValue(message.runID), DBValue(message.createdAt)])
            try database.run("UPDATE chat SET updated_at = ? WHERE id = ?",
                             [DBValue(message.createdAt), .text(message.chatID)])
        }
    }
    private static func chat(_ row: DBRow) throws -> ChatThread {
        ChatThread(id: try row.text("id"), projectID: try row.text("project_id"), title: try row.text("title"),
                   requestID: row.string("request_id"), createdAt: row.date("created_at") ?? Date(),
                   updatedAt: row.date("updated_at") ?? Date())
    }

    // MARK: Search

    func index(_ request: RowID) throws {
        guard let found = try self.request(request), let project = found.projectID else { return }
        let words = try sources(of: request).compactMap(\.text).joined(separator: "\n")
        let answers = try questions(of: request).map { "\($0.text) \($0.answer ?? "")" }.joined(separator: "\n")
        let report = try reports(of: request).last.map {
            ([$0.body.oneLine] + $0.body.claims.map(\.text) + $0.body.options.map(\.title)).joined(separator: "\n")
        } ?? ""
        let brief = try briefs(of: request).last.map { $0.body.goal } ?? ""
        func plain(_ text: String) -> DBValue { .text(Self.searchable(text)) }
        try write {
            try database.run("DELETE FROM request_search WHERE request_id = ?", [.text(request)])
            try database.run("""
                INSERT INTO request_search (request_id, project_id, title, words, answers, report) VALUES (?,?,?,?,?,?)
                """, [.text(request), .text(project), plain(found.title), plain(words), plain(answers),
                      plain(report + "\n" + brief)])
        }
    }

    /// One spelling for letters that can be written in two ways, such as Hindi ones with a dot below.
    static func searchable(_ text: String) -> String { text.precomposedStringWithCanonicalMapping }

    /// Quotes each word, so nothing the user types can be read as search syntax.
    static func matchExpression(_ text: String, joinedBy: String) -> String? {
        let words = searchable(text).lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.union(.nonBaseCharacters).inverted)
            .filter { $0.unicodeScalars.count > 1 }
        guard !words.isEmpty else { return nil }
        return words.prefix(40).map { "\"\($0)\"*" }.joined(separator: joinedBy)
    }

    public func search(_ text: String, project: RowID? = nil, type: RequestType? = nil,
                       state: RequestState? = nil) throws -> [Request] {
        guard let match = Self.matchExpression(text, joinedBy: " AND ") else {
            return try requests(in: project, states: state.map { [$0] }, type: type)
        }
        return try database.query("""
            SELECT r.* FROM request_search s JOIN request r ON r.id = s.request_id
            WHERE request_search MATCH ?1 AND r.deleting_at IS NULL AND (?2 IS NULL OR r.project_id = ?2)
              AND (?3 IS NULL OR r.type = ?3) AND (?4 IS NULL OR r.state = ?4)
            ORDER BY r.updated_at DESC LIMIT 500
            """, [.text(match), DBValue(project), DBValue(type?.rawValue), DBValue(state?.rawValue)]).map(Self.request)
    }

    /// Past requests that read like this one. Always limited to one project (PRJ-4).
    func similar(to text: String, project: RowID, excluding request: RowID) throws -> [Request] {
        guard let match = Self.matchExpression(text, joinedBy: " OR ") else { return [] }
        return try database.query("""
            SELECT r.* FROM request_search s JOIN request r ON r.id = s.request_id
            WHERE request_search MATCH ? AND s.project_id = ? AND r.id <> ? AND r.deleting_at IS NULL
              AND r.state IN ('approved','changing','change_ready','done','declined','report_ready')
            ORDER BY bm25(request_search) LIMIT 5
            """, [.text(match), .text(project), .text(request)]).map(Self.request)
    }
}
