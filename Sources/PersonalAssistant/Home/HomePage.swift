import AssistantCore
import Foundation

/// Everything the home screen shows, read once after each saved change.
@MainActor
struct HomePage {
    struct Waiting: Identifiable {
        let item: AttentionItem
        let title: String
        let detail: String
        let why: String
        let project: String
        let action: Action
        var id: RowID { item.id }
    }
    enum Action {
        /// Goes to the screen where the item is dealt with.
        case open(String)
        case engine(EngineTrouble)
        case guideLine
        case database(RowID)
    }
    struct Working: Identifiable {
        let request: Request
        let title: String
        let project: String
        /// Where to find what it's doing now in `AppModel.live`.
        let liveID: RowID?
        let activity: LiveRun?
        var id: RowID { request.id }
    }
    struct Row: Identifiable {
        let request: Request
        let title: String
        let project: String
        var id: RowID { request.id }
    }

    var waiting: [Waiting] = []
    var working: [Working] = []
    var approved: [Row] = []
    var drafts: [Row] = []
    var done: [Row] = []

    var isEmpty: Bool { waiting.isEmpty && working.isEmpty && approved.isEmpty && drafts.isEmpty && done.isEmpty }

    init() {}

    init(_ model: AppModel, project: RowID?) {
        func belongs(_ request: Request) -> Bool { project == nil || request.projectID == project }
        func name(_ id: RowID?) -> String { model.project(id)?.name ?? "" }
        func row(_ request: Request) -> Row { Row(request: request, title: model.store.name(of: request), project: name(request.projectID)) }

        waiting = model.attention.filter { project == nil || model.projectID(of: $0) == project }.map { item in
            Self.waiting(item, model: model, project: name(model.projectID(of: item)))
        }
        working = model.working.filter(belongs).map { request in
            let run = try? model.store.openRun(of: request.id)
            return Working(request: request, title: model.store.name(of: request), project: name(request.projectID),
                           liveID: run?.id ?? (try? model.store.changes(of: request.id))?.last?.id, activity: model.activity(of: request.id))
        }
        drafts = model.drafts.filter(belongs).map(row)
        approved = ((try? model.store.requests(in: project, states: [.approved])) ?? []).map(row)
        let closed = project == nil ? model.recent : (try? model.store.requests(in: project, states: [.done, .declined, .cancelled], limit: 12)) ?? []
        done = closed.filter { $0.state.isClosed }.map(row)
    }

    private static func waiting(_ item: AttentionItem, model: AppModel, project: String) -> Waiting {
        if item.kind == .database, let id = model.projectID(of: item) {
            return Waiting(item: item, title: item.need, detail: item.why, why: "", project: project,
                           action: model.databaseLink(of: id) == nil ? .database(id) : .open("See what to do"))
        }
        if let request = model.request(item.requestID) {
            return Waiting(item: item, title: model.store.name(of: request), detail: item.need, why: item.why, project: project,
                           action: .open(actionTitle(item, model: model)))
        }
        if let trouble = EngineTrouble(item) {
            return Waiting(item: item, title: item.need, detail: item.why, why: "", project: "Every project", action: .engine(trouble))
        }
        if item.dedupeKey.hasPrefix("guide-line:") {
            return Waiting(item: item, title: item.need, detail: item.why, why: "Every later request in this project would read it.",
                           project: project, action: .guideLine)
        }
        if let meeting = item.meetingID.flatMap({ id in model.meetings.first { $0.id == id } }) {
            return Waiting(item: item, title: meeting.title, detail: item.need, why: item.why, project: project,
                           action: .open(actionTitle(item, model: model)))
        }
        return Waiting(item: item, title: item.need, detail: item.why, why: "", project: project, action: .open(actionTitle(item, model: model)))
    }

    private static func actionTitle(_ item: AttentionItem, model: AppModel) -> String {
        switch item.kind {
        case .question:
            let count = (try? model.store.questions(ofItem: item.id).count) ?? 0
            return count == 0 ? "Answer" : "Answer \(Counted.of(count, "question"))"
        case .brief: return "Check brief"
        case .report: return "Review report"
        case .stuck: return item.isUsersStop ? "Open" : item.dedupeKey.hasPrefix("setup:") ? "Open setup" : "See what to do"
        case .permission: return "Review the step"
        case .heardRequests: return "Sort requests"
        case .change: return "Review change"
        case .guide: return "Open guide"
        case .database: return "Connect"
        }
    }
}
