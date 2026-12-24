import Foundation

extension Store {
    public func meetings() throws -> [Meeting] {
        try database.query("SELECT * FROM meeting ORDER BY started_at DESC").map(meeting)
    }
    public func meeting(_ id: RowID) throws -> Meeting? {
        try database.query("SELECT * FROM meeting WHERE id = ?", [.text(id)]).first.map(meeting)
    }
    func save(_ meeting: Meeting) throws {
        try write {
            try database.run("""
                INSERT INTO meeting (id, title, app_name, state, audio_folder, duration, problem, started_at, ended_at,
                  text_setup_json, text_again_json, correction_json)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT (id) DO UPDATE SET title = excluded.title, state = excluded.state,
                  audio_folder = excluded.audio_folder, duration = excluded.duration, problem = excluded.problem,
                  ended_at = excluded.ended_at, text_setup_json = excluded.text_setup_json,
                  text_again_json = excluded.text_again_json, correction_json = excluded.correction_json
                """, [
                .text(meeting.id), .text(meeting.title), .text(meeting.appName), .text(meeting.state.rawValue),
                DBValue(meeting.audioFolder), .double(meeting.duration), DBValue(meeting.problem),
                DBValue(meeting.startedAt), DBValue(meeting.endedAt), DBValue(try meeting.textSetup.map(JSON.encode)),
                DBValue(try meeting.textAgain.map(JSON.encode)), DBValue(try meeting.correction.map(JSON.encode))
            ])
            try database.run("DELETE FROM meeting_project WHERE meeting_id = ?", [.text(meeting.id)])
            for (index, project) in meeting.projectIDs.enumerated() {
                try database.run("INSERT INTO meeting_project (meeting_id, project_id, position) VALUES (?,?,?)",
                                 [.text(meeting.id), .text(project), DBValue(index)])
            }
        }
    }
    /// Takes one project's part out of a meeting it shared with another.
    func deleteSegments(of project: RowID, in meeting: RowID) throws {
        try write {
            try database.run("DELETE FROM segment_search WHERE segment_id IN (SELECT id FROM segment WHERE meeting_id = ? AND project_id = ?)",
                             [.text(meeting), .text(project)])
            try database.run("DELETE FROM segment WHERE meeting_id = ? AND project_id = ?", [.text(meeting), .text(project)])
        }
    }
    func deleteMeetingRow(_ id: RowID) throws {
        try write {
            try database.run("DELETE FROM segment_search WHERE meeting_id = ?", [.text(id)])
            try database.run("DELETE FROM meeting WHERE id = ?", [.text(id)])
        }
    }
    private func meeting(_ row: DBRow) throws -> Meeting {
        let id = try row.text("id")
        let projects = try database.query(
            "SELECT project_id FROM meeting_project WHERE meeting_id = ? ORDER BY position", [.text(id)])
            .map { try $0.text("project_id") }
        return Meeting(
            id: id, title: try row.text("title"), appName: try row.text("app_name"),
            state: try row.required("state"), projectIDs: projects, audioFolder: row.string("audio_folder"),
            duration: row.double("duration") ?? 0, problem: row.string("problem"),
            startedAt: row.date("started_at") ?? Date(), endedAt: row.date("ended_at"),
            textSetup: try row.json("text_setup_json"), textAgain: try row.json("text_again_json"), correction: try row.json("correction_json"))
    }

    public func segments(of meeting: RowID) throws -> [Segment] {
        try database.query("SELECT * FROM segment WHERE meeting_id = ? ORDER BY starts, rowid", [.text(meeting)])
            .map(Self.segment)
    }
    func replaceSegments(_ segments: [Segment], of meeting: RowID) throws {
        try write {
            try database.run("DELETE FROM segment WHERE meeting_id = ?", [.text(meeting)])
            try database.run("DELETE FROM segment_search WHERE meeting_id = ?", [.text(meeting)])
            for segment in segments { try save(segment) }
        }
    }
    func save(_ segment: Segment) throws {
        try write {
            try database.run("""
                INSERT INTO segment (id, meeting_id, starts, ends, speaker, text, project_id, confirmed, other_text, heard_text, fix, unclear)
                VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT (id) DO UPDATE SET speaker = excluded.speaker, text = excluded.text,
                  project_id = excluded.project_id, confirmed = excluded.confirmed, other_text = excluded.other_text,
                  heard_text = excluded.heard_text, fix = excluded.fix, unclear = excluded.unclear
                """, [
                .text(segment.id), .text(segment.meetingID), .double(segment.start), .double(segment.end),
                .text(segment.speaker), .text(segment.text), DBValue(segment.projectID), DBValue(segment.confirmed),
                DBValue(segment.otherText), DBValue(segment.heardText), DBValue(segment.fix?.rawValue), DBValue(segment.unclear)
            ])
            try database.run("DELETE FROM segment_search WHERE segment_id = ?", [.text(segment.id)])
            try database.run("INSERT INTO segment_search (segment_id, meeting_id, text) VALUES (?,?,?)",
                             [.text(segment.id), .text(segment.meetingID), .text(Self.searchable(segment.text))])
        }
    }
    /// Only which project a line is for. The text can have been corrected since the caller read it.
    func saveMarks(_ segments: [Segment], of meeting: RowID) throws {
        try write {
            for segment in segments {
                try database.run("UPDATE segment SET project_id = ? WHERE id = ? AND meeting_id = ?",
                                 [DBValue(segment.projectID), .text(segment.id), .text(meeting)])
            }
        }
    }
    func renameSpeaker(_ old: String, to new: String, in meeting: RowID) throws {
        try write {
            try database.run("UPDATE segment SET speaker = ? WHERE meeting_id = ? AND speaker = ?",
                             [.text(new), .text(meeting), .text(old)])
            try database.run("UPDATE heard_request SET speaker = ? WHERE meeting_id = ? AND speaker = ?",
                             [.text(new), .text(meeting), .text(old)])
        }
    }

    /// What was said about this in the project's meetings (BRF-3). A meeting tagged to two projects
    /// gives only the parts the user marked for this one.
    func quotes(for text: String, project: RowID, limit: Int = 8) throws -> [(segment: Segment, meeting: Meeting)] {
        guard let match = Self.matchExpression(text, joinedBy: " OR ") else { return [] }
        let rows = try database.query("""
            SELECT g.* FROM segment_search s
            JOIN segment g ON g.id = s.segment_id
            JOIN meeting_project p ON p.meeting_id = g.meeting_id AND p.project_id = ?
            WHERE segment_search MATCH ?
              AND (g.project_id = ? OR (g.project_id IS NULL AND
                   (SELECT COUNT(*) FROM meeting_project q WHERE q.meeting_id = g.meeting_id) = 1))
            ORDER BY bm25(segment_search) LIMIT ?
            """, [.text(project), .text(match), .text(project), DBValue(limit)])
        return try rows.map(Self.segment).compactMap { segment in
            try meeting(segment.meetingID).map { (segment, $0) }
        }
    }
    private static func segment(_ row: DBRow) throws -> Segment {
        Segment(id: try row.text("id"), meetingID: try row.text("meeting_id"), start: row.double("starts") ?? 0,
                end: row.double("ends") ?? 0, speaker: try row.text("speaker"), text: try row.text("text"),
                projectID: row.string("project_id"), confirmed: row.bool("confirmed"), otherText: row.string("other_text"),
                heardText: row.string("heard_text"), fix: row.value("fix"), unclear: row.string("unclear"))
    }

    /// Without those that a search is replacing just now.
    public func heardRequests(of meeting: RowID) throws -> [HeardRequest] {
        try allHeardRequests(of: meeting).filter { $0.state != .replaced }
    }
    func allHeardRequests(of meeting: RowID) throws -> [HeardRequest] {
        try database.query("SELECT * FROM heard_request WHERE meeting_id = ? ORDER BY starts, rowid", [.text(meeting)])
            .map { row in
                HeardRequest(
                    id: try row.text("id"), meetingID: meeting, projectID: try row.text("project_id"),
                    title: try row.text("title"), summary: try row.text("summary"), quote: try row.text("quote"),
                    speaker: try row.text("speaker"), start: row.double("starts") ?? 0,
                    state: try row.required("state"), requestID: row.string("request_id"))
            }
    }
    func deleteHeard(_ id: RowID) throws {
        try write { try database.run("DELETE FROM heard_request WHERE id = ?", [.text(id)]) }
    }
    func save(_ heard: HeardRequest) throws {
        try write {
            try database.run("""
                INSERT INTO heard_request (id, meeting_id, project_id, title, summary, quote, speaker, starts, state, request_id)
                VALUES (?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT (id) DO UPDATE SET project_id = excluded.project_id, title = excluded.title,
                  summary = excluded.summary, quote = excluded.quote, speaker = excluded.speaker, starts = excluded.starts, state = excluded.state,
                  request_id = excluded.request_id
                """, [
                .text(heard.id), .text(heard.meetingID), .text(heard.projectID), .text(heard.title),
                .text(heard.summary), .text(heard.quote), .text(heard.speaker), .double(heard.start),
                .text(heard.state.rawValue), DBValue(heard.requestID)
            ])
        }
    }
}
