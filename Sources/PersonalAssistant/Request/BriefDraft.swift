import AssistantCore
import Foundation

/// The brief as the user is changing it. Rows keep an id of their own, so typing in one doesn't move the others.
struct BriefDraft: Codable, Equatable {
    struct Row: Codable, Identifiable, Equatable {
        let id: UUID
        var text: String
        var isGuess = false
        /// A guess the user has said is right.
        var isChecked = false
        init(_ text: String = "", isGuess: Bool = false) { id = UUID(); self.text = text; self.isGuess = isGuess }
    }

    /// The version this began from. A newer one replaces the draft.
    let briefID: RowID
    private let original: BriefBody
    var goal: String
    var background: [Row]
    var limits: [Row]
    var finishedWhen: [Row]

    init(_ brief: Brief) {
        briefID = brief.id
        original = brief.body
        goal = brief.body.goal
        background = brief.body.background.map { Row($0.text, isGuess: $0.status == .guess) }
        limits = brief.body.limits.map { Row($0) }
        finishedWhen = brief.body.finishedWhen.map { Row($0) }
    }

    var guesses: [Row] { background.filter(\.isGuess) }
    var uncheckedGuesses: Int { background.filter { $0.isGuess && !$0.isChecked }.count }

    var body: BriefBody {
        func lines(_ rows: [Row]) -> [String] { rows.map { Self.plain($0.text) }.filter { !$0.isEmpty } }
        return BriefBody(
            goal: Self.plain(goal),
            background: background.filter { !Self.plain($0.text).isEmpty }.map {
                .init(text: Self.plain($0.text), status: $0.isGuess && !$0.isChecked ? .guess : .known)
            },
            limits: lines(limits), finishedWhen: lines(finishedWhen))
    }
    /// Nil when nothing was changed, so the brief isn't saved as edited.
    var edited: BriefBody? { body == original ? nil : body }

    private static func plain(_ text: String) -> String { text.trimmingCharacters(in: .whitespacesAndNewlines) }
}
