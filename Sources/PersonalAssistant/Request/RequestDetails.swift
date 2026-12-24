import AssistantCore
import Foundation

enum RequestTab: String, CaseIterable, Identifiable {
    case questions, brief, report, change
    var id: String { rawValue }
    var label: String { rawValue.capitalized }
}

/// Everything saved about one request, read in one go after each change.
struct RequestDetails {
    var request: Request
    var project: Project?
    var folders: [ProjectFolder]
    var sources: [Source]
    var questions: [Question]
    var briefs: [Brief]
    var reports: [Report]
    /// Of the newest report.
    var claims: [Claim]
    var decisions: [Decision]
    var followUps: [FollowUp]
    var timeline: [TimelineEvent]
    var changes: [CodeChange]
    /// What waits on the user for this request.
    var items: [AttentionItem]
    /// What was asked of the project's database for this request, in the order it ran.
    var lookups: [Lookup] = []
    var databaseLink: DatabaseLink?

    static func load(_ id: RowID, from store: Store, items: [AttentionItem]) throws -> RequestDetails? {
        guard let request = try store.request(id) else { return nil }
        let reports = try store.reports(of: id)
        return RequestDetails(
            request: request, project: try request.projectID.flatMap { try store.project($0) },
            folders: try request.projectID.map { try store.folders(of: $0) } ?? [], sources: try store.sources(of: id),
            questions: try store.questions(of: id), briefs: try store.briefs(of: id), reports: reports,
            claims: try reports.last.map { try store.claims(of: $0.id) } ?? [], decisions: try store.decisions(of: id),
            followUps: try store.followUps(of: id), timeline: try store.timeline(of: id), changes: try store.changes(of: id),
            // A database belongs to the project, so it isn't what this request waits for.
            items: items.filter { $0.requestID == id && $0.kind != .database })
    }

    var state: RequestState { request.state }
    var brief: Brief? { briefs.last }
    var report: Report? { reports.last }
    /// The change on its branch. One that was thrown away doesn't count.
    var change: CodeChange? { changes.last.flatMap { $0.state == .dropped ? nil : $0 } }
    func item(_ kind: AttentionKind) -> AttentionItem? { items.first { $0.kind == kind } }

    /// The client's own words, without the files.
    var words: [Source] { sources.filter { !($0.text ?? "").isEmpty } }
    var files: [Source] { sources.filter { $0.relativePath != nil || ($0.text ?? "").isEmpty } }

    /// A new request has no title until it's sorted, so its first words stand in.
    var title: String {
        if !request.title.isEmpty { return request.title }
        let line = words.first?.text?.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        guard !line.isEmpty else { return "Request with no words yet" }
        return line.count > 70 ? line.prefix(67).trimmingCharacters(in: .whitespaces) + "..." : line
    }

    /// Questions that wait for an answer now, and the ones answered before.
    var openQuestions: [Question] { questions.filter { $0.answeredAt == nil } }
    var answeredQuestions: [Question] { questions.filter { $0.answeredAt != nil } }

    var approvedOption: Int? { decisions.last { $0.kind == .approve }?.option }

    // MARK: Tabs

    func has(_ tab: RequestTab) -> Bool {
        switch tab {
        case .questions: !questions.isEmpty
        case .brief: brief != nil
        case .report: report != nil
        case .change: change != nil
        }
    }

    func isDone(_ tab: RequestTab) -> Bool {
        switch tab {
        case .questions: openQuestions.isEmpty && has(tab)
        case .brief: brief?.acceptedAt != nil
        case .report: approvedOption != nil && state != .reportReady && state != .investigating
        case .change: change?.state == .merged
        }
    }

    /// The part to open on. Nil means there's nothing to read yet, only what's going on.
    var firstTab: RequestTab? {
        let wanted: RequestTab? = switch state {
        case .draft: nil
        case .needsAnswers: .questions
        case .preparing: item(.brief) == nil ? nil : .brief
        case .investigating: report == nil ? nil : .report
        case .reportReady, .approved, .declined: .report
        case .changing, .changeReady: .change
        case .stuck: request.resumeState == .changing ? .change : report == nil ? nil : .report
        case .done: change?.state == .merged ? .change : .report
        case .cancelled: RequestTab.allCases.last(where: has)
        }
        guard let wanted else { return nil }
        return has(wanted) ? wanted : RequestTab.allCases.last(where: has)
    }

    // MARK: Folders

    /// Folders that aren't where the project says they are.
    var missingFolders: [ProjectFolder] {
        folders.filter { !FileManager.default.fileExists(atPath: $0.path) }
    }
    /// The project's folders with one of them put right.
    func folders(replacing old: ProjectFolder, with new: URL) -> [URL] {
        folders.map { $0.id == old.id ? new : $0.url }
    }
}

/// The history of a request: what happened, with the look-ups in its database in between. Several in a row are one entry.
enum HistoryEntry: Identifiable, Equatable {
    case event(TimelineEvent)
    case lookups([Lookup])

    var id: String {
        switch self {
        case .event(let event): "event:\(event.id)"
        case .lookups(let lookups): "lookups:\(lookups.first?.id ?? "")"
        }
    }

    static func all(_ events: [TimelineEvent], _ lookups: [Lookup]) -> [HistoryEntry] {
        var result: [HistoryEntry] = [], rest = lookups[...]
        func take(until date: Date?) {
            let next = rest.prefix { lookup in date.map { lookup.createdAt < $0 } ?? true }
            if !next.isEmpty { result.append(.lookups(Array(next))) }
            rest = rest.dropFirst(next.count)
        }
        for event in events {
            take(until: event.createdAt)
            result.append(.event(event))
        }
        take(until: nil)
        return result
    }
}

/// The timeline in plain words.
enum TimelineWords {
    static func words(for event: TimelineEvent) -> String {
        let note = event.detail
        func with(_ text: String) -> String { note.isEmpty ? text : "\(text): \(note)" }
        switch event.kind {
        case "draft": return note.isEmpty ? "Message saved" : "Saved \(note)"
        case "preparing": return note == "answers" ? "Answers sent" : note == "try again" ? "Tried again" : "Started"
        case "needs_answers": return "Questions asked"
        case "investigating":
            switch note {
            case "": return "Brief checked, investigation started"
            case "answers": return "Answers sent"
            case "try again": return "Tried again"
            case "brief edited": return "Brief changed and accepted, investigation started"
            case "brief skipped for a question": return "Investigation started without a brief to check"
            default: return "You asked: \(note)"
            }
        case "report_ready":
            return note == "approval taken back" ? "Approval taken back" : note == "question answered" ? "Your question was answered" : "Report ready"
        case "approved": return note == "change dropped" ? "Change thrown away" : with("Approved")
        case "changing": return note == "try again" ? "Tried again" : note.hasPrefix("assistant/") ? "Change started on \(note)" : with("Change continued")
        case "change_ready": return "Change ready"
        case "done": return "Marked as done"
        case "declined": return with("Declined")
        case "stuck": return with("Stopped")
        case "cancelled": return "Cancelled"
        default: return with(event.kind.replacingOccurrences(of: "_", with: " ").capitalized)
        }
    }
}
