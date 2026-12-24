import AssistantCore
import SwiftUI

/// Which lines of a transcript are shown.
enum TranscriptFilter: Equatable {
    case all, corrected, unclear

    func shows(_ segment: Segment) -> Bool {
        switch self {
        case .all: true
        case .corrected: segment.fix == .assistant
        case .unclear: segment.unclear != nil
        }
    }
}

/// How the correction of a text went, in a few words.
struct CorrectionSummary: Equatable {
    /// Lines that hold a correction by the AI, checked by the user or not.
    var corrected = 0
    var unclear = 0
    var text = ""
    /// Said quietly, because the text is still there as it was heard.
    var problem: String?

    /// Nil when nothing was tried, so there's nothing to say.
    init?(_ meeting: Meeting, _ segments: [Segment], projects: [Project]) {
        guard let note = meeting.correction else { return nil }
        corrected = segments.filter { $0.fix == .assistant }.count
        unclear = segments.filter { $0.unclear != nil }.count
        let name = note.engine.subscriptionName, withWords = projects.filter { !$0.speechWords.isEmpty }.map(\.name)
        let using = withWords.isEmpty ? "" : " using \(withWords.map { "\($0)'s" }.joinedWithAnd) words"
        if note.isPutBack, corrected == 0 {
            text = "You put every line back to what was heard."
        } else if corrected > 0 {
            text = "\(name) corrected \(corrected == 1 ? "one line" : "\(corrected) lines")\(using)."
        } else if note.problem == nil {
            text = "\(name) read the text\(using.replacingOccurrences(of: " using", with: " with")) and changed nothing."
        }
        if let problem = note.problem {
            self.problem = corrected > 0 ? "The rest of the text is as it was heard. \(problem)" : "The text wasn't corrected, so it's as it was heard. \(problem)"
        }
    }
}

/// The quiet lines above a transcript: what was corrected, what went wrong with it, words the project could use, and one to remember.
struct TranscriptNotes: View {
    @Environment(AppModel.self) private var model
    let meeting: Meeting
    let segments: [Segment]
    let projects: [Project]
    @Binding var filter: TranscriptFilter
    @State private var offers: [Offer] = []
    @State private var editing: Project?
    @State private var asksToPutBack = false

    private struct Offer: Identifiable, Equatable { var project: Project, words: [String]; var id: RowID { project.id } }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if !meeting.isBeingRead, let summary = CorrectionSummary(meeting, segments, projects: projects) { correction(summary) }
            ForEach(offers) { offer in
                line("text.badge.plus", "Remember \(offer.words.map { "\u{201C}\($0)\u{201D}" }.joinedWithAnd) for \(offer.project.name)'s calls?") {
                    Button("Remember") { answer(offer, true) }.buttonStyle(.textLink)
                    Button("No") { answer(offer, false) }.buttonStyle(.textLink)
                }
            }
            if offers.isEmpty, let project = projects.first(where: \.speechWords.isEmpty) {
                line("character.book.closed", "\(project.name) has no names and words for its calls yet. With them, fewer are misheard.") {
                    Button("Add words") { editing = project }.buttonStyle(.textLink)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: model.revision, initial: true) {
            let found = projects.map { Offer(project: $0, words: model.assistant.offeredWords(for: $0.id)) }.filter { !$0.words.isEmpty }
            if found != offers { offers = found }
        }
        .sheet(item: $editing) { SpeechWordsSheet(project: $0) }
        .confirmationDialog("Put every line back to what was heard?", isPresented: $asksToPutBack) {
            Button("Put all back") {
                filter = .all
                model.perform { try model.assistant.putAllBack(in: meeting.id) }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Lines you changed or checked yourself stay. You can let the text be corrected again from the meeting's menu.") }
    }

    @ViewBuilder private func correction(_ summary: CorrectionSummary) -> some View {
        if !summary.text.isEmpty {
            line("text.badge.checkmark", summary.text) {
                if filter == .corrected { showAll } else if summary.corrected > 0 { Button("Show only these") { filter = .corrected }.buttonStyle(.textLink) }
                if summary.corrected > 0 { Button("Put all back") { asksToPutBack = true }.buttonStyle(.textLink).disabled(meeting.isTextBeingMadeAgain) }
            }
        }
        if summary.unclear > 0 || filter == .unclear {
            line("questionmark.circle", summary.unclear == 0 ? "Every line is clear now." : "\(Counted.of(summary.unclear, "line")) \(summary.unclear == 1 ? "needs" : "need") your ear. Listen to \(summary.unclear == 1 ? "it" : "them") once.") {
                if filter == .unclear { showAll } else { Button("Show only these") { filter = .unclear }.buttonStyle(.textLink) }
            }
        }
        if let problem = summary.problem {
            line("exclamationmark.triangle", problem) {
                Button("Try again") { model.perform { try await model.assistant.correctAgain(meeting.id) } }.buttonStyle(.textLink).disabled(meeting.isTextBeingMadeAgain)
            }
        }
    }
    private var showAll: some View { Button("Show all lines") { filter = .all }.buttonStyle(.textLink) }

    private func line(_ symbol: String, _ text: String, @ViewBuilder actions: () -> some View) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).font(.system(size: 12)).frame(width: 16).accessibilityHidden(true)
            WrappingRow(spacing: 12, lineSpacing: 3) {
                Text(verbatim: text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                actions()
            }
        }.font(.control).foregroundStyle(Theme.second)
    }

    private func answer(_ offer: Offer, _ remember: Bool) {
        model.perform { try model.assistant.answerOffer(remember: remember, for: offer.project.id) }
    }
}
