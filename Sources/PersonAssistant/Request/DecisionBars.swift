import AppKit
import AssistantCore
import SwiftUI

/// Approve, ask for a change, ask more or decline. What's approved is the version on the screen.
struct DecisionBar: View {
    @Environment(AppModel.self) private var model
    let details: RequestDetails
    let report: Report
    @State private var box: Box?
    @State private var isBusy = false

    private enum Box { case change, decline }

    var body: some View {
        @Bindable var drafts = WorkDrafts.shared.request(details.request.id)
        let index = drafts.option(of: report)
        StandingBar(title: "Your decision: option \(index.optionLetter)", detail: note(for: index), needsUser: true) {
            Button("Approve option \(index.optionLetter)") { decide(.approve, option: index) }.buttonStyle(.main)
                .keyboardShortcut(box == nil && drafts.question.isEmpty ? KeyboardShortcut(.return, modifiers: .command) : nil).disabled(isBusy)
            Button("Ask for a change") { toggle(.change) }.buttonStyle(.normal)
            Button("Ask more") { drafts.askRequests += 1 }.buttonStyle(.normal)
            Button("Decline") { toggle(.decline) }.buttonStyle(.normal)
        } more: {
            switch box {
            case .change?:
                DecisionBox(label: "What should be different?", prompt: "For example: leave out one of the orders as well", button: "Send",
                            text: $drafts.change, isRequired: true, isBusy: isBusy, close: { box = nil }) {
                    decide(.change, note: drafts.change) { drafts.change = "" }
                }
            case .decline?:
                DecisionBox(label: "Why? This is kept with the request, and is optional.", prompt: "For example: the client will do this by hand",
                            button: "Decline request", text: $drafts.declineReason, isRequired: false, isBusy: isBusy, close: { box = nil }) {
                    decide(.decline, note: drafts.declineReason) { drafts.declineReason = "" }
                }
            case nil: EmptyView()
            }
        }
        .onExitCommand { box = nil }
    }

    private func toggle(_ next: Box) { box = box == next ? nil : next }

    private func note(for index: Int) -> String {
        let title = report.body.options.indices.contains(index) ? report.body.options[index].title : ""
        let end = title.last.map { ".?!".contains($0) } == true ? "" : "."
        return "\(title)\(end) Approving records your choice. It runs nothing."
    }

    private func decide(_ kind: DecisionKind, option: Int? = nil, note: String = "", then finish: @escaping () -> Void = {}) {
        isBusy = true
        let shown = report.sha256
        model.perform {
            defer { isBusy = false }
            try await model.assistant.decide(kind, on: details.request.id, option: option, note: note, shown: shown)
            box = nil
            finish()
        }
    }
}

/// A question with a text box, opened below the buttons of a bar.
struct DecisionBox: View {
    let label: String, prompt: String, button: String
    @Binding var text: String
    let isRequired: Bool, isBusy: Bool
    let close: () -> Void
    let send: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(label).font(.controlStrong).foregroundStyle(Theme.ink)
            GrowingText(text: $text, label: label, prompt: prompt, maxHeight: 150, focusesOnAppear: true, onCancel: close)
            HStack(spacing: 8) {
                Button(button, action: send).buttonStyle(.normal).keyboardShortcut(.return, modifiers: .command)
                    .disabled(isBusy || isRequired && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Close", action: close).buttonStyle(.quiet).keyboardShortcut(.cancelAction)
            }
        }
    }
}

struct ApprovedBar: View {
    @Environment(AppModel.self) private var model
    let details: RequestDetails
    let report: Report
    @State private var isBusy = false
    @State private var isMaking = false

    private var letter: String { (details.approvedOption ?? 0).optionLetter }
    /// A person runs a data change or passes on an answer. The rest is code.
    private var isByHand: Bool { details.request.type == .dataChange || details.request.type == .question }

    var body: some View {
        StandingBar(title: "You approved option \(letter)", detail: detail) {
            if isMaking { ProgressView().controlSize(.small) }
            Button(isMaking ? "Getting the copy ready" : "Make the change here") { make() }
                .buttonStyle(AppButtonStyle(kind: isByHand ? .normal : .main)).disabled(isBusy)
                .help("The change is made on a branch of its own, in a separate copy. Your working files aren't touched.")
            Button("Mark as done") { act { try model.assistant.markDone(details.request.id) } }
                .buttonStyle(AppButtonStyle(kind: isByHand ? .main : .normal)).disabled(isBusy)
            Button("Take back approval") {
                act { try await model.assistant.decide(.takeBack, on: details.request.id, shown: report.sha256) }
            }.buttonStyle(.normal).disabled(isBusy)
        }
    }

    private var detail: String {
        if report.body.dataChange != nil {
            return "Nothing has changed yet. Copy the script and the reply below, then mark this as done once a person has run the script."
        }
        return isByHand ? "Copy the reply below and send it, then mark this as done."
            : "Nothing has changed yet. The app can make the change on a branch of its own, or you make it yourself and mark this as done."
    }

    private func make() {
        isMaking = true
        act { try await model.assistant.startChange(details.request.id) }
    }
    private func act(_ action: @escaping @MainActor () async throws -> Void) {
        isBusy = true
        model.perform {
            defer { isBusy = false; isMaking = false }
            try await action()
        }
    }
}

struct ChangeBar: View {
    @Environment(AppModel.self) private var model
    let details: RequestDetails
    let change: CodeChange
    @State private var isAskingForFix = false
    @State private var asksDrop = false
    @State private var isBusy = false
    @State private var isPushing = false

    private var link: URL? {
        change.pullRequestURL.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil }
    }

    var body: some View {
        @Bindable var drafts = WorkDrafts.shared.request(details.request.id)
        let isPushed = change.state == .pushed
        StandingBar(title: isPushed ? "The branch is on your Git host" : "Send this branch and open a pull request?",
                    detail: isPushed ? "Review it and merge it there yourself. Then say here that it's merged."
                        : !drafts.canSeeChange ? "The changed files can't be shown below, so there's nothing to say yes to yet."
                        : "It covers the files as shown below. You review and merge it yourself.",
                    needsUser: true) {
            if isPushing { ProgressView().controlSize(.small) }
            if isPushed {
                if let link { Button("Open the pull request") { NSWorkspace.shared.open(link) }.buttonStyle(.main) } else {
                    Button("Open pull request", action: push).buttonStyle(.main).disabled(isBusy)
                }
                Button("It's merged") { act { try await model.assistant.markMerged(details.request.id) } }.buttonStyle(.normal).disabled(isBusy)
                    .help("Marks the request as done and removes the separate copy")
            } else {
                Button(isPushing ? "Sending the branch" : "Open pull request", action: push).buttonStyle(.main).disabled(isBusy || !drafts.canSeeChange)
            }
            Button("Ask for a fix") { isAskingForFix.toggle() }.buttonStyle(.normal).disabled(isBusy)
            Button("Throw away…") { asksDrop = true }.buttonStyle(.normal).disabled(isBusy)
        } more: {
            if isAskingForFix {
                DecisionBox(label: "What should be different?", prompt: "For example: use the existing date helper", button: "Send",
                            text: $drafts.fix, isRequired: true, isBusy: isBusy, close: { isAskingForFix = false }) {
                    act {
                        try await model.assistant.askForFix(details.request.id, note: drafts.fix)
                        drafts.fix = ""
                        isAskingForFix = false
                    }
                }
            }
        }
        .confirmationDialog("Throw this change away?", isPresented: $asksDrop) {
            Button("Throw away", role: .destructive) { act { try await model.assistant.dropChange(details.request.id) } }
            Button("Keep it", role: .cancel) {}
        } message: {
            Text("This deletes the branch \(change.branch) and its separate copy from this Mac.\(isPushed ? " The branch on your Git host stays." : "") The report and your approval stay.")
        }
    }

    private func push() {
        isPushing = true
        act { NSWorkspace.shared.open(try await model.assistant.openPullRequest(details.request.id)) }
    }
    private func act(_ action: @escaping @MainActor () async throws -> Void) {
        isBusy = true
        model.perform {
            defer { isBusy = false; isPushing = false }
            try await action()
        }
    }
}
