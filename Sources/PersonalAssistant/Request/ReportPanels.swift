import AssistantCore
import SwiftUI

/// How to test it and take it back, with the scripts of a data change.
struct TestAndUndo: View {
    let report: Report
    let dependsOn: [Claim]

    var body: some View {
        if !report.body.test.isEmpty {
            Text("To test it").font(.readingStrong)
            PointList(points: report.body.test, isNumbered: true)
        }
        if !report.body.undo.isEmpty {
            Text("To undo it").font(.readingStrong)
            PointList(points: report.body.undo)
        }
        if let change = report.body.dataChange {
            let unsure = dependsOn.filter { $0.verdict == .notConfirmed }
            ForEach(DataChangeCheck.warnings(for: change), id: \.self) {
                NoticeRow(text: $0, detail: "Read the script carefully before anyone runs it, or ask for a change.", symbol: "exclamationmark.triangle", isRisk: true)
            }
            if !unsure.isEmpty {
                NoticeRow(text: "The script relies on something that isn't confirmed", detail: unsure.map(\.text).joined(separator: "\n"),
                          symbol: "exclamationmark.triangle", isRisk: true)
            }
            ScriptPanel(change: change)
        }
    }
}

struct ScriptPanel: View {
    let change: ReportBody.DataChange
    @State private var shown = Script.change

    enum Script: String, CaseIterable, Identifiable {
        case count = "1. Count", change = "2. Change", undo = "3. Undo"
        var id: String { rawValue }
    }

    private var text: String {
        switch shown {
        case .count: change.countQuery
        case .change: change.script
        case .undo: change.undoScript
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 18) {
                TabRow(items: Script.allCases.map { .init(tab: $0, title: $0.rawValue) }, current: shown) { shown = $0 }
                Spacer()
                CopyButton("Copy script", text: text).id(shown).disabled(text.isEmpty)
            }.padding(.leading, 16).padding(.trailing, 8).padding(.vertical, 3)
            Rule()
            CodeBox(text: text.isEmpty ? "The report has none." : text, maxHeight: 316)
            Rule()
            Text(verbatim: "A person runs these on the database. The app never does."
                 + (change.expectedRows.isEmpty ? "" : " Rows that should change: \(change.expectedRows)."))
                .font(.control).foregroundStyle(Theme.second).padding(.horizontal, 16).padding(.vertical, 9)
                .fixedSize(horizontal: false, vertical: true)
        }.ledgerPanel()
    }
}

/// The reply to the client, in both languages. Copying is blocked while it looks like it holds a password.
struct ReplyPanel: View {
    let report: Report
    let first: ReplyLanguage
    @Bindable var drafts: RequestDrafts
    @State private var picked: ReplyLanguage?
    @State private var isEditing = false

    private var language: ReplyLanguage { picked ?? first }
    private var key: String { "\(report.id):\(language.rawValue)" }
    private var original: String { report.body.reply.text(in: language) }
    private var text: String { drafts.replies[key] ?? original }

    var body: some View {
        let secret = SecretFinder.find(in: text)
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text("Reply to the client").font(.readingStrong).padding(.trailing, 6).lineLimit(1)
                ForEach(ReplyLanguage.allCases) { each in
                    Button(each.label) { picked = each }.buttonStyle(ToggleStyleButton(isOn: language == each))
                        .accessibilityAddTraits(language == each ? [.isSelected] : [])
                }
                Spacer(minLength: 0)
                if drafts.replies[key] != nil, text != original {
                    Button("Undo changes") { drafts.replies[key] = nil }.buttonStyle(.quiet)
                }
                Button(isEditing ? "Finish editing" : "Edit") { isEditing.toggle() }.buttonStyle(.small)
                CopyButton("Copy reply", text: text).id(key).disabled(secret != nil || text.isEmpty)
            }.padding(.leading, 16).padding(.trailing, 10).padding(.vertical, 9)
            Rule()
            VStack(alignment: .leading, spacing: 10) {
                if let secret {
                    Label("This looks like it holds \(secret). Take it out before you copy it.", systemImage: "exclamationmark.triangle")
                        .font(.controlStrong).foregroundStyle(Theme.risk)
                }
                if isEditing {
                    GrowingText(text: Binding(get: { text }, set: { drafts.replies[key] = $0 }), label: "Reply in \(language.label)",
                                font: .systemFont(ofSize: 15), minHeight: 120, maxHeight: 420, focusesOnAppear: true).id(key)
                } else {
                    Text(verbatim: text.isEmpty ? "The report has no reply in \(language.label)." : text).font(.system(size: 15)).lineSpacing(5)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
            }.padding(.horizontal, 16).padding(.vertical, 14)
        }.ledgerPanel()
    }
}

/// Questions about the report, with their answers. They go to the same conversation that wrote it.
struct AskMorePart: View {
    @Environment(AppModel.self) private var model
    let details: RequestDetails
    let watch: RunWatch?
    @State private var isSending = false

    var body: some View {
        @Bindable var drafts = WorkDrafts.shared.request(details.request.id)
        let canAsk = details.state == .reportReady
        ReportPart(title: "Ask more", note: details.databaseLink == nil ? "It answers from the project's code. The report only changes when the answer calls for it."
                   : "It answers from the project's code and its database. The report only changes when the answer calls for it.") {
            ForEach(details.followUps) { FollowUpRow(followUp: $0, projectID: details.request.projectID) }
            if details.state == .investigating, let watch {
                LiveLine(live: model.current(watch)) { model.perform { try await model.assistant.stop(details.request.id) } }
            }
            if canAsk {
                VStack(alignment: .leading, spacing: 8) {
                    GrowingText(text: $drafts.question, label: "Ask something about this report",
                                prompt: "What else do you want to know? For example: does the mobile app show this date?",
                                sendsOnReturn: true, focusRequest: drafts.askRequests, onSend: { ask(drafts) })
                    HStack {
                        Text("Return sends, Shift-Return makes a new line").font(.small).foregroundStyle(Theme.third)
                        Spacer()
                        Button("Ask") { ask(drafts) }.buttonStyle(.normal)
                            .disabled(isSending || drafts.question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            } else if details.state != .investigating {
                HStack(spacing: 10) {
                    Text(details.state == .approved ? "Take back the approval to ask more here, or talk about it in a chat."
                         : "You can still talk about this in a chat.").font(.reading).foregroundStyle(Theme.second)
                    if let project = details.project {
                        Button("Start a chat") {
                            model.perform { model.screen = .chat(try model.assistant.newChat(in: project.id, about: details.request.id)) }
                        }.buttonStyle(.small)
                    }
                }
            }
        }
    }

    private func ask(_ drafts: RequestDrafts) {
        let question = drafts.question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !isSending, let report = details.report else { return }
        isSending = true
        model.perform {
            defer { isSending = false }
            try await model.assistant.decide(.askMore, on: details.request.id, note: question, shown: report.sha256)
            drafts.question = ""
        }
    }
}

private struct FollowUpRow: View {
    let followUp: FollowUp
    let projectID: RowID?
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: followUp.question).font(.readingStrong).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            if let answer = followUp.answer { MarkdownBody(text: answer, projectID: projectID) } else {
                Text("Waiting for the answer").font(.control).foregroundStyle(Theme.second)
            }
        }.padding(.horizontal, 16).padding(.vertical, 13).frame(maxWidth: .infinity, alignment: .leading).ledgerPanel()
    }
}
