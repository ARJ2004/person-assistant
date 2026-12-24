import AssistantCore
import SwiftUI

struct QuestionsStep: View {
    @Environment(AppModel.self) private var model
    let details: RequestDetails

    var body: some View {
        let drafts = WorkDrafts.shared.request(details.request.id)
        if details.state == .needsAnswers, let item = details.item(.question) {
            let questions = details.questions.filter { $0.itemID == item.id }
            VStack(alignment: .leading, spacing: 2) {
                Text("The brief waits for these, for as long as it takes. Nothing goes ahead by itself.").font(.reading).foregroundStyle(Theme.second)
                Text("Never put a password or key in an answer. Answers go to \(model.engine(of: details.project).subscriptionName).")
                    .font(.control).foregroundStyle(Theme.second)
            }.fixedSize(horizontal: false, vertical: true)
            ForEach(Array(questions.enumerated()), id: \.element.id) { index, question in
                QuestionCard(question: question, place: "Question \(index + 1) of \(questions.count)", drafts: drafts)
            }
        }
        let answered = details.answeredQuestions
        if !answered.isEmpty {
            Text(details.state == .needsAnswers ? "Answered before" : "Your answers").font(.section).padding(.top, 6)
            ForEach(answered) { AnsweredQuestion(question: $0) }
        }
    }
}

/// Stays in view below the questions, because they rarely all fit on the screen.
struct SendAnswersBar: View {
    @Environment(AppModel.self) private var model
    let details: RequestDetails
    @State private var isSending = false

    var body: some View {
        if details.state == .needsAnswers, let item = details.item(.question) {
            let questions = details.questions.filter { $0.itemID == item.id }
            let drafts = WorkDrafts.shared.request(details.request.id)
            let count = drafts.answers.answered(of: questions)
            MainAndActions {
                Text("\(count) of \(questions.count) answered").font(.readingStrong).monospacedDigit().foregroundStyle(Theme.ink)
                WrappingRow {
                    Button("Use the suggestions for the rest") { drafts.answers.useSuggestions(for: questions) }
                        .buttonStyle(.normal)
                        .disabled(!questions.contains { !drafts.answers.isAnswered($0) && !$0.suggestion.isEmpty })
                    Button(isSending ? "Sending…" : "Send answers") { send(questions, item: item, drafts: drafts) }
                        .buttonStyle(.main).keyboardShortcut(.return, modifiers: .command)
                        .disabled(count < questions.count || isSending).help("Send answers (Command-Return)")
                }
            }
            .padding(.horizontal, 36).padding(.vertical, 12).background(Theme.panel).overlay(alignment: .top) { Rule() }
        }
    }

    private func send(_ questions: [Question], item: AttentionItem, drafts: RequestDrafts) {
        guard let replies = drafts.answers.replies(to: questions) else { return }
        isSending = true
        model.perform {
            defer { isSending = false }
            try await model.assistant.answer(item.id, replies: replies)
            drafts.answers = AnswerSheet()
        }
    }
}

private struct QuestionCard: View {
    let question: Question, place: String
    @Bindable var drafts: RequestDrafts

    private var pick: AnswerSheet.Pick? { drafts.answers.pick(for: question) }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(spacing: 10) {
                if drafts.answers.isAnswered(question) {
                    Text(place).font(.smallStrong).foregroundStyle(Theme.second)
                    Label("Answered", systemImage: "checkmark").font(.smallStrong).foregroundStyle(Theme.good)
                } else { WaitingTag(title: place) }
            }
            Text(verbatim: question.text).font(.system(size: 17, weight: .semibold)).foregroundStyle(Theme.ink)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled).accessibilityAddTraits(.isHeader)
            VStack(spacing: 6) {
                ForEach(AnswerSheet.choices(of: question), id: \.self) { choice in
                    ChoiceRow(title: choice, isOn: pick == .choice(choice), isSuggested: choice == question.suggestion) {
                        drafts.answers.choose(.choice(choice), for: question)
                    }
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Button("Type an answer") { drafts.answers.choose(.typed, for: question) }
                    .buttonStyle(ToggleStyleButton(isOn: pick == .typed)).accessibilityAddTraits(pick == .typed ? [.isSelected] : [])
                Button("You decide") { drafts.answers.choose(.youDecide, for: question) }
                    .buttonStyle(ToggleStyleButton(isOn: pick == .youDecide)).accessibilityAddTraits(pick == .youDecide ? [.isSelected] : [])
                    .disabled(question.suggestion.isEmpty)
                (Text("What depends on it: ").font(.controlStrong).foregroundStyle(Theme.ink)
                    + Text(verbatim: question.depends).font(.control).foregroundStyle(Theme.second))
                    .lineSpacing(2).fixedSize(horizontal: false, vertical: true).padding(.leading, 6)
            }
            if pick == .typed { typed }
            if pick == .youDecide {
                Text("The app uses its suggestion and marks it as a guess in the brief, so you can still change it.")
                    .font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 20).padding(.top, 16).padding(.bottom, 18).frame(maxWidth: .infinity, alignment: .leading).ledgerPanel()
    }

    private var typed: some View {
        VStack(alignment: .leading, spacing: 5) {
            GrowingText(text: Binding(get: { drafts.answers.typed[question.id] ?? "" }, set: { drafts.answers.typed[question.id] = $0 }),
                        label: "Your answer to: \(question.text)", prompt: "Say it in your own words", focusesOnAppear: true)
            if let secret = drafts.answers.secret(in: question) {
                Label("This looks like it holds \(secret). Take it out before you send it.", systemImage: "exclamationmark.triangle")
                    .font(.control).foregroundStyle(Theme.risk)
            }
        }
    }
}

struct ChoiceRow: View {
    let title: String
    let isOn: Bool
    var isSuggested = false
    let pick: () -> Void

    var body: some View {
        Button(action: pick) {
            HStack(alignment: .top, spacing: 11) {
                RadioMark(isOn: isOn).padding(.top, 1)
                Text(verbatim: title).font(.readingStrong).foregroundStyle(Theme.ink).multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if isSuggested {
                    Text("Suggested").font(.smallStrong).foregroundStyle(Theme.second).padding(.horizontal, 6).frame(minHeight: 18)
                        .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(Theme.control, lineWidth: 1)).fixedSize()
                }
            }
            .padding(.horizontal, 12).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
            .background(isOn ? Theme.selected : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isOn ? Theme.ink : Theme.control, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 6)).hoverShade()
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOn ? [.isSelected] : [])
    }
}

private struct AnsweredQuestion: View {
    let question: Question
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(verbatim: question.text).font(.readingStrong).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: question.answer ?? "").font(.reading).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
            Text(question.answerKind == .youDecide ? "You let the app decide, so the brief calls this a guess."
                 : question.answerKind == .typed ? "In your own words" : "Chosen by you").font(.small).foregroundStyle(Theme.second)
        }
        .textSelection(.enabled).padding(.horizontal, 20).padding(.vertical, 14).frame(maxWidth: .infinity, alignment: .leading).ledgerPanel()
    }
}
