import AssistantCore
import Foundation
import Observation

/// A project's guide while the user corrects it.
struct GuideTyping: Codable, Equatable {
    /// The text this began from. A new draft starts over.
    var base = ""
    var text = ""
    var words = ""
    var chosen: Set<String> = []
    var inRepository = false
    /// Opened by the user, and not written by setup.
    var isByHand = false
}

/// Answers to setup's questions before they're sent.
struct SetupTyping: Codable, Equatable {
    var questions: [String]
    var answers: [Int: String] = [:]
    var typed: [Int: String] = [:]
}

/// Text that hasn't been sent yet. It outlives the screen it's typed on, so going to look at something else loses nothing,
/// and it's kept in a file of its own beside the database, so quitting loses nothing either.
@MainActor @Observable
final class WorkDrafts {
    static let shared = WorkDrafts()
    @ObservationIgnored private var requests: [RowID: RequestDrafts] = [:]
    /// What the list of chats is searched for.
    var chatSearch = ""
    /// By chat id. A new chat uses "new".
    var chats: [String: String] = [:]
    /// Guides being corrected, by project.
    var guides: [RowID: GuideTyping] = [:]
    /// Answers for a project's setup, by project.
    var setups: [RowID: SetupTyping] = [:]
    @ObservationIgnored private var lastSaved: Data?

    private struct Saved: Codable {
        var chats: [String: String], guides: [RowID: GuideTyping], setups: [RowID: SetupTyping], requests: [RowID: RequestDrafts.Saved]
        var isEmpty: Bool { chats.isEmpty && guides.isEmpty && setups.isEmpty && requests.isEmpty }
    }
    private static func file(of assistant: Assistant) -> URL { assistant.paths.root.appendingPathComponent("unsent.json") }

    func load(from assistant: Assistant) {
        guard let data = try? Data(contentsOf: Self.file(of: assistant)), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        lastSaved = data
        chats = saved.chats
        guides = saved.guides
        setups = saved.setups
        requests = saved.requests.mapValues { RequestDrafts($0) }
    }

    /// Leaves out what belongs to something that was deleted since.
    func save(for assistant: Assistant) {
        let store = assistant.store
        func has(project id: RowID) -> Bool { ((try? store.project(id)) ?? nil) != nil }
        let saved = Saved(
            chats: chats.filter { !$0.value.isEmpty && ($0.key == "new" || ((try? store.chat($0.key)) ?? nil) != nil) },
            guides: guides.filter { has(project: $0.key) }, setups: setups.filter { has(project: $0.key) },
            requests: requests.compactMapValues { $0.saved }.filter { ((try? store.request($0.key)) ?? nil)?.state.isClosed == false })
        let file = Self.file(of: assistant), encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        guard !saved.isEmpty else {
            try? FileManager.default.removeItem(at: file)
            lastSaved = nil
            return
        }
        guard let data = try? encoder.encode(saved), data != lastSaved, (try? data.write(to: file, options: .atomic)) != nil else { return }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        lastSaved = data
    }

    func forget(request id: RowID) { requests[id] = nil }

    func request(_ id: RowID) -> RequestDrafts {
        if let found = requests[id] { return found }
        let made = RequestDrafts()
        requests[id] = made
        return made
    }
}

@MainActor @Observable
final class RequestDrafts {
    var answers = AnswerSheet()
    private var briefDraft: BriefDraft?
    var isEditingBrief = false
    /// The guess that "Change" was pressed on, so its box takes the focus.
    var briefRowToEdit: UUID?
    var change = ""
    var question = ""
    var declineReason = ""
    var fix = ""
    /// The option looked at, and the report it belongs to. A newer report starts from its first one again.
    private var option: (report: RowID, index: Int)?
    /// Goes up when "Ask more" is pressed at the top, so the box below the report takes the focus.
    var askRequests = 0
    /// The reply as the user changed it, by report and language.
    var replies: [String: String] = [:]
    /// False while the changed files can't be shown, because nobody can say yes to what they can't see.
    var canSeeChange = true

    struct Saved: Codable {
        var answers: AnswerSheet, brief: BriefDraft?
        var change: String, question: String, declineReason: String, fix: String
        var replies: [String: String]
    }
    init() {}
    init(_ saved: Saved) {
        answers = saved.answers
        briefDraft = saved.brief
        change = saved.change
        question = saved.question
        declineReason = saved.declineReason
        fix = saved.fix
        replies = saved.replies
    }
    /// Nil when nothing is typed.
    var saved: Saved? {
        let brief = briefDraft.flatMap { $0.edited == nil ? nil : $0 }
        guard answers != AnswerSheet() || brief != nil || !(change + question + declineReason + fix).isEmpty || !replies.isEmpty else { return nil }
        return Saved(answers: answers, brief: brief, change: change, question: question, declineReason: declineReason, fix: fix, replies: replies)
    }

    func brief(for brief: Brief) -> BriefDraft {
        if let briefDraft, briefDraft.briefID == brief.id { return briefDraft }
        let made = BriefDraft(brief)
        // Later, because this is asked for while a screen is being drawn.
        Task { if self.briefDraft?.briefID != brief.id { self.briefDraft = made } }
        return made
    }
    func save(_ draft: BriefDraft) { briefDraft = draft }

    func option(of report: Report) -> Int {
        guard let option, option.report == report.id, report.body.options.indices.contains(option.index) else { return 0 }
        return option.index
    }
    func choose(_ index: Int, of report: Report) { option = (report.id, index) }
}
