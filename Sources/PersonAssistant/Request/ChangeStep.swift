import AssistantCore
import SwiftUI

/// The change on its branch: what it wants to run, what it changed, and the text of the pull request.
struct ChangeStep: View {
    @Environment(AppModel.self) private var model
    let details: RequestDetails
    let change: CodeChange

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "arrow.triangle.branch").foregroundStyle(Theme.second).accessibilityHidden(true)
            Text(verbatim: change.branch).font(.code).textSelection(.enabled)
            Text("in a separate copy of its own").font(.control).foregroundStyle(Theme.second)
        }.foregroundStyle(Theme.ink).lineLimit(1)

        let asked = details.items.filter { $0.kind == .permission }
        ForEach(asked) { PermissionCard(item: $0) }

        switch change.state {
        case .ready, .pushed: DiffPart(change: change)
        case .editing, .checking:
            if asked.isEmpty {
                EmptyNote(title: details.state == .stuck ? "The change isn't finished" : "The changed files show up here when they're ready",
                          detail: "The AI edits files in the separate copy and runs nothing. The app runs the commands you allow and the project's checks.")
            }
        case .merged: EmptyNote(title: "This change is merged", detail: "Its separate copy was removed from this Mac. The branch is in your repository.")
        case .dropped: EmptyView()
        }

        if let summary = change.summary {
            VStack(alignment: .leading, spacing: 8) {
                Text("What was done").font(.section).accessibilityAddTraits(.isHeader)
                Text(verbatim: summary.summary).font(.reading).lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }.foregroundStyle(Theme.ink).padding(.top, 8)
            VStack(alignment: .leading, spacing: 8) {
                Text("Pull request text").font(.section).accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: summary.pullRequestTitle).font(.readingStrong)
                    Text(verbatim: summary.pullRequestBody).font(.reading).lineSpacing(4)
                }.textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.vertical, 13).frame(maxWidth: .infinity, alignment: .leading).ledgerPanel()
            }.foregroundStyle(Theme.ink).padding(.top, 8)
        }
    }
}

/// One command, exactly as it would run. Allowing it covers these words and nothing else.
private struct PermissionCard: View {
    @Environment(AppModel.self) private var model
    let item: AttentionItem
    @State private var isBusy = false

    var body: some View {
        let asked = try? JSONDecoder().decode(CommandRequest.self, from: Data(item.payload.utf8))
        VStack(alignment: .leading, spacing: 11) {
            MarkerTag(kind: .permission)
            Text("Run this command?").font(.section).accessibilityAddTraits(.isHeader)
            CodeBox(text: asked?.command ?? item.need, maxHeight: 180).clipShape(RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line, lineWidth: 1))
                .accessibilityLabel("The command")
            if !item.why.isEmpty {
                Text(verbatim: "Why: \(item.why)").font(.reading).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let folder = asked?.folder {
                Text(verbatim: "It runs in the separate copy, not in your own folder: \(folder)").font(.control).lineSpacing(2)
                    .foregroundStyle(Theme.second).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Text("A command can still reach the internet and the rest of this Mac, with your rights. Allow only what you'd run yourself.")
                .font(.control).lineSpacing(2).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Allow once") { decide(true) }.buttonStyle(.main)
                Button("Don't allow") { decide(false) }.buttonStyle(.normal)
            }.disabled(isBusy)
        }
        .foregroundStyle(Theme.ink).padding(.horizontal, 18).padding(.vertical, 16).frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.markerSoft).clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line, lineWidth: 1))
    }

    private func decide(_ allow: Bool) {
        isBusy = true
        model.perform {
            defer { isBusy = false }
            try await model.assistant.decideCommand(item.id, allow: allow)
        }
    }
}

struct ChangeAside: View {
    let details: RequestDetails
    let change: CodeChange
    @State private var opened: String?

    var body: some View {
        AsideSection(title: "Checks") {
            if change.checks.isEmpty {
                Text(change.state == .editing ? "They run when the files are ready." : change.state == .checking ? "Running now."
                     : "No checks are set up for this project, so nothing was tested. Add the test command in the project's settings.")
                    .font(.control).lineSpacing(2).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            }
            ForEach(change.checks, id: \.command) { check in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline, spacing: 9) {
                        Image(systemName: check.passed ? "checkmark.circle" : "xmark.circle").foregroundStyle(check.passed ? Theme.good : Theme.risk)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(verbatim: check.command).font(.code).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            Text("\(check.passed ? "Passed" : "Failed with code \(check.exitCode)") in \(Self.words(check.seconds))")
                                .font(.control).foregroundStyle(Theme.second)
                        }
                    }
                    Button(opened == check.command ? "Hide the output" : "See the output") { opened = opened == check.command ? nil : check.command }
                        .buttonStyle(.quiet).padding(.leading, 13)
                    if opened == check.command {
                        CodeBox(text: Self.tail(check.output), maxHeight: 260).clipShape(RoundedRectangle(cornerRadius: 4))
                    }
                }
            }
        }
        if let notes = change.summary?.notes, !notes.isEmpty { AsideSection(title: "Good to know") { PointList(points: notes) } }
        AsideSection(title: "After you merge") {
            PointList(points: details.report?.body.dataChange == nil
                      ? ["Release it the way you always do.", "Send the reply to the client. It's in the report."]
                      : ["A person runs the count script, then the change script. The app has no access to the database.",
                         "Send the reply to the client. It's in the report."], isNumbered: true)
        }
        RequestTimeline(events: details.timeline)
    }

    /// The end of a long output is where the result is. One text view with megabytes in it would be slow.
    private static func tail(_ output: String) -> String {
        output.isEmpty ? "It printed nothing." : output.count > 20_000 ? "...\n" + output.suffix(20_000) : output
    }
    private static func words(_ seconds: Double) -> String { seconds < 90 ? "\(max(1, Int(seconds))) seconds" : Clock.words(seconds).lowercased() }
}
