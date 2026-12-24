import Foundation

struct History: Sendable {
    let store: Store
    let paths: AppPaths
    let center: RunCenter
    let changes: ChangeFlow
    let databases: DatabaseFlow

    // MARK: Export

    /// One request as Markdown: the client's words, the answers, the brief, the report and every decision.
    func markdown(for id: RowID) throws -> String {
        guard let request = try store.request(id) else { throw AssistantError("That request no longer exists.") }
        let project = try request.projectID.flatMap { try store.project($0) }
        func date(_ date: Date) -> String { date.formatted(date: .abbreviated, time: .shortened) }
        func list(_ lines: [String]) -> String { lines.isEmpty ? "None." : lines.map { "- \($0)" }.joined(separator: "\n") }
        func quote(_ text: String) -> String { text.components(separatedBy: "\n").map { "> \($0)" }.joined(separator: "\n") }

        var parts = ["# \(request.title.isEmpty ? "Untitled request" : request.title)"]
        parts.append(list([
            "Project: \(project?.name ?? "None")", "Type: \(request.type?.label ?? "Not sorted")", "State: \(request.state.label)",
            request.sender.isEmpty ? nil : "From: \(request.sender)", request.channel.isEmpty ? nil : "Sent through: \(request.channel)",
            request.receivedAt.map { "Received: \(date($0))" }, "Added: \(date(request.createdAt))"].compactMap { $0 }))

        let sources = try store.sources(of: id)
        parts.append("## The client's words\n\n" + sources.compactMap(\.text).map(quote).joined(separator: "\n\n"))
        let files = sources.compactMap(\.originalName)
        if !files.isEmpty { parts.append("Files: " + files.joined(separator: ", ")) }

        let questions = try store.questions(of: id)
        if !questions.isEmpty {
            parts.append("## Questions\n\n" + questions.map {
                "**\($0.text)**\n\n\($0.answer.map { "\($0)" } ?? "Not answered.")\($0.answerKind == .youDecide ? " (the app's suggestion)" : "")"
            }.joined(separator: "\n\n"))
        }
        if let brief = try store.briefs(of: id).last {
            parts.append("""
            ## Brief

            \(brief.body.goal)

            \(list(brief.body.background.map { ($0.status == .guess ? "Guess: " : "") + $0.text }))

            Limits:

            \(list(brief.body.limits))
            """)
        }
        if let report = try store.reports(of: id).last {
            let claims = try store.claims(of: report.id)
            parts.append("## Report\n\n\(report.body.oneLine)")
            parts += try database(report.body, of: request)
            parts.append("### Statements about the code\n\n" + list(claims.map { claim in
                let places = claim.evidence.filter { !$0.fromCheck }.map { "`\($0.placeName)`" }.joined(separator: ", ")
                return "\(claim.text) \(places) **\(claim.verdict == .confirmed ? "Confirmed" : "Not confirmed")**"
            }))
            parts.append("### What would change\n\n" + list(report.body.changes.map { "\($0.area.label): \($0.text)" }))
            parts.append("### Options\n\n" + report.body.options.enumerated().map { index, option in
                "**\(index + 1). \(option.title)** (\(option.risk.label.lowercased()): \(option.riskWhy))\n\n\(list(option.steps))"
            }.joined(separator: "\n\n"))
            parts.append("### Test\n\n\(list(report.body.test))\n\n### Undo\n\n\(list(report.body.undo))")
            if let data = report.body.dataChange {
                parts.append("""
                ### Data change

                Expected rows: \(data.expectedRows)

                \(Markdown.code(data.countQuery, "sql"))

                \(Markdown.code(data.script, "sql"))

                \(Markdown.code(data.undoScript, "sql"))
                """)
            }
            if !report.body.openQuestions.isEmpty { parts.append("### Open questions\n\n" + list(report.body.openQuestions)) }
            parts.append("### Reply to the client\n\n\(quote(report.body.reply.english))\n\n\(quote(report.body.reply.hinglish))")
        }
        let followUps = try store.followUps(of: id)
        if !followUps.isEmpty {
            parts.append("## Asked later\n\n" + followUps.map { "**\($0.question)**\n\n\($0.answer ?? "Not answered.")" }.joined(separator: "\n\n"))
        }
        let decisions = try store.decisions(of: id)
        if !decisions.isEmpty {
            parts.append("## Decisions\n\n" + list(decisions.map { decision in
                "\(date(decision.createdAt)): \(decision.kind.rawValue.replacingOccurrences(of: "_", with: " "))"
                    + (decision.option.map { " option \($0 + 1)" } ?? "") + (decision.note.isEmpty ? "" : ". \(decision.note)")
            }))
        }
        return parts.joined(separator: "\n\n") + "\n"
    }

    /// What the report says about the database, then each look-up with its query and its rows.
    private func database(_ body: ReportBody, of request: Request) throws -> [String] {
        let lookups = try store.lookups(of: request.id), findings = body.data ?? []
        guard !lookups.isEmpty || !findings.isEmpty else {
            guard let project = request.projectID else { return [] }
            let state = try store.databaseState(of: project)
            let isMissing = state.link == nil && state.declinedAt == nil && state.guesses?.isEmpty == false
            return isMissing ? ["### In the database now\n\nThe project's database isn't connected, so nobody has looked at what's in it."] : []
        }
        let link = try request.projectID.flatMap { try store.databaseState(of: $0).link }
        func time(_ lookup: Lookup?) -> String { lookup?.ranAt.map { "read \($0.formatted(date: .abbreviated, time: .shortened))" } ?? "time not known" }
        var parts = ["### In the database now"]
        if !findings.isEmpty {
            parts.append(findings.map { finding in
                "- \(Markdown.plain(finding.text)) (\(finding.lookup), \(time(lookups.last { $0.label == finding.lookup })))"
            }.joined(separator: "\n"))
        }
        for lookup in lookups {
            var lines = ["**\(lookup.label). \(lookup.why.isEmpty ? "One query" : Markdown.plain(lookup.why))**", Markdown.code(lookup.sql, "sql")]
            if lookup.state != .done {
                lines.append("\(lookup.state == .refused ? "Not run" : lookup.state == .waiting ? "Not asked yet" : "Failed"). \(Markdown.plain(lookup.problem ?? ""))")
            } else if lookup.rows.isEmpty { lines.append("No rows, \(time(lookup)).") } else {
                lines.append((["| \(lookup.columns.map(Markdown.plain).joined(separator: " | ")) |", "|\(lookup.columns.map { _ in " --- |" }.joined())"]
                              + lookup.rows.map { "| \($0.map { Markdown.plain($0 ?? "NULL") }.joined(separator: " | ")) |" }).joined(separator: "\n"))
                lines.append("\(lookup.isCut ? "The first \(lookup.rows.count) rows" : lookup.rows.count == 1 ? "1 row" : "\(lookup.rows.count) rows"), \(time(lookup)).")
            }
            if lookup.isElsewhere(than: link) { lines.append("From another database than the one that's connected now.") }
            parts.append(lines.joined(separator: "\n\n"))
        }
        return parts
    }

    // MARK: Delete

    /// Marked first, so a delete that's cut off is finished at the next launch.
    func deleteRequest(_ id: RowID) async throws {
        try store.write {
            try store.database.run("UPDATE request SET deleting_at = ? WHERE id = ?", [DBValue(Date()), .text(id)])
        }
        for chat in try store.chats() where chat.requestID == id { try await deleteChat(chat.id) }
        await changes.clearAway(id, dropping: true)
        try await forgetConversations(of: id)
        removeRunFolders(of: id)
        try? FileManager.default.removeItem(at: paths.requests.appendingPathComponent(id))
        try store.write {
            try store.database.run("DELETE FROM request_search WHERE request_id = ?", [.text(id)])
            try store.database.run("DELETE FROM request WHERE id = ?", [.text(id)])
            try store.removeUnusedSources()
        }
        emptyWriteAheadFile()
    }

    func finishDeletes() async {
        let rows = (try? store.database.query("SELECT id FROM request WHERE deleting_at IS NOT NULL")) ?? []
        for id in rows.compactMap({ $0.string("id") }) { try? await deleteRequest(id) }
    }

    func deleteChat(_ id: RowID) async throws {
        try await stopRuns(of: id)
        try await forgetConversations(of: id)
        removeRunFolders(of: id)
        try store.write { try store.database.run("DELETE FROM chat WHERE id = ?", [.text(id)]) }
        emptyWriteAheadFile()
    }

    func deleteMeeting(_ id: RowID) async throws {
        try await stopRuns(of: id)
        try await forgetConversations(of: id)
        removeRunFolders(of: id)
        try? FileManager.default.removeItem(at: paths.meeting(id))
        try store.deleteMeetingRow(id)
        emptyWriteAheadFile()
    }

    /// A correction's conversation holds the whole text of the call, and nothing continues it once the last batch is back.
    func forgetCorrection(of meeting: RowID) async {
        guard let runs = try? store.runs(of: meeting), !runs.contains(where: { $0.stage == .correct && $0.state.isOpen }) else { return }
        try? await forgetConversations(of: meeting)
    }

    /// The project's own folder isn't touched (PRJ-1).
    func deleteProject(_ id: RowID) async throws {
        let ids = try store.database.query("SELECT id FROM request WHERE project_id = ?", [.text(id)]).compactMap { $0.string("id") }
        for request in ids { try await deleteRequest(request) }
        for chat in try store.chats(in: id) { try await deleteChat(chat.id) }
        for meeting in try store.meetings() where meeting.projectIDs.contains(id) {
            if meeting.projectIDs == [id] {
                try await deleteMeeting(meeting.id)
            } else {
                // Only this project's part goes. Left behind, it would count as the other project's.
                for run in try store.runs(of: meeting.id) where run.projectID == id {
                    if run.state.isOpen { await center.stopAndWait(run.id) }
                    try? FileManager.default.removeItem(at: paths.run(run.id))
                }
                try store.deleteSegments(of: id, in: meeting.id)
            }
        }
        try await stopRuns(of: id)
        try await forgetConversations(of: id)
        removeRunFolders(of: id)
        // The connection goes from the Keychain first. If that fails, the project stays, so it can be tried again.
        try await databases.disconnect(id)
        let knowledge = ProjectKnowledge(store: store, paths: paths)
        try? FileManager.default.removeItem(at: knowledge.localGuide(of: id))
        try? FileManager.default.removeItem(at: knowledge.codeMap(of: id))
        try store.write {
            for key in [SetupFlow.key(id), SpeechWords.key(id)] { try store.database.run("DELETE FROM setting WHERE key = ?", [.text(key)]) }
            try store.database.run("DELETE FROM project WHERE id = ?", [.text(id)])
        }
        // A connection made while the rest was deleted goes too. From here on, none can be saved.
        try? databases.forget(id)
        emptyWriteAheadFile()
    }

    /// Waits for each process to end, because a run that's still going writes its conversation again.
    private func stopRuns(of owner: RowID) async throws {
        for run in try store.runs(of: owner) where run.state.isOpen { await center.stopAndWait(run.id) }
    }
    private func forgetConversations(of owner: RowID) async throws {
        for session in try store.sessions(of: owner) { await center.engine(session.engine)?.forget(session.externalID) }
        try store.deleteSessions(of: owner)
    }
    private func removeRunFolders(of owner: RowID) {
        for run in (try? store.runs(of: owner)) ?? [] { try? FileManager.default.removeItem(at: paths.run(run.id)) }
    }
    /// Deleted text would otherwise stay readable in it.
    private func emptyWriteAheadFile() { _ = try? store.database.run("PRAGMA wal_checkpoint(TRUNCATE)") }

    // MARK: Clean-up

    /// Run files hold parts of the user's code, so they go a while after a request is closed.
    func cleanUp(olderThan days: Int) {
        if days > 0 {
            let limit = DBValue(Date().addingTimeInterval(-Double(days) * 86400))
            let rows = (try? store.database.query("""
                SELECT u.id FROM run u LEFT JOIN request r ON r.id = u.request_id
                WHERE u.ended_at < ? AND (r.id IS NULL OR (r.state IN ('done','declined','cancelled') AND r.updated_at < ?))
                """, [limit, limit])) ?? []
            for id in rows.compactMap({ $0.string("id") }) { try? FileManager.default.removeItem(at: paths.run(id)) }
        }
        // Folders with no row are left from a crash. New ones may be from a save that's still going on.
        removeStrays(in: paths.runs, table: "run")
        removeStrays(in: paths.requests, table: "request")
        removeStrays(in: paths.worktrees, table: "code_change")
        removeStrays(in: paths.databases, table: "project")
        let month = Date().addingTimeInterval(-30 * 86400)
        for copy in contents(of: paths.backups) where copy.changed < month { try? FileManager.default.removeItem(at: copy.url) }
    }

    private func removeStrays(in folder: URL, table: String) {
        // Without the list, everything would look like it has no row.
        guard let rows = try? store.database.query("SELECT id FROM \(table)") else { return }
        let known = Set(rows.compactMap { $0.string("id") }), day = Date().addingTimeInterval(-86400)
        for item in contents(of: folder) where !known.contains(item.url.deletingPathExtension().lastPathComponent) && item.changed < day {
            try? FileManager.default.removeItem(at: item.url)
        }
    }
    private func contents(of folder: URL) -> [(url: URL, changed: Date)] {
        ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? [])
            .map { ($0, (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? Date()) }
    }
}

/// Text from elsewhere, put into Markdown so that it's shown and does nothing.
enum Markdown {
    /// On one line, with no link, picture, HTML, table or style of its own.
    static func plain(_ text: String) -> String {
        // Sign by sign, because an accent on a bracket would hide the bracket.
        let signs = Array(text.split(whereSeparator: \.isNewline).joined(separator: " ").unicodeScalars)
        var result = String.UnicodeScalarView()
        func isPartOfName(_ index: Int) -> Bool { signs.indices.contains(index) && (signs[index].properties.isAlphabetic || signs[index].properties.numericType != nil) }
        for (index, sign) in signs.enumerated() {
            let isMark = switch sign {
            case "\\", "`", "*", "[", "]", "<", ">", "|", "~", "@", "#": true
            // Inside a name, as in due_date, it's only a letter.
            case "_": !isPartOfName(index - 1) || !isPartOfName(index + 1)
            // An entity, such as &lt;
            case "&": isPartOfName(index + 1) || (index + 1 < signs.count && signs[index + 1] == "#")
            // An address that some programs make a link of by themselves.
            case "/": index > 0 && signs[index - 1] == ":"
            case ".": index > 2 && signs[(index - 3)..<index].allSatisfy { $0 == "w" || $0 == "W" }
            default: false
            }
            if isMark { result.append("\\") }
            result.append(sign)
        }
        return String(result)
    }

    /// In a block whose fence is longer than any inside it.
    static func code(_ text: String, _ language: String) -> String {
        var longest = 0, run = 0
        for sign in text.unicodeScalars { run = sign == "`" ? run + 1 : 0; longest = max(longest, run) }
        let fence = String(repeating: "`", count: max(3, longest + 1))
        return "\(fence)\(language)\n\(text)\n\(fence)"
    }
}
