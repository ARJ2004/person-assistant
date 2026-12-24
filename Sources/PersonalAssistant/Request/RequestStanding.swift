import AppKit
import AssistantCore
import SwiftUI

/// The strip under the header: what's going on, and what the user can do about it.
struct RequestStanding: View {
    let details: RequestDetails
    let watch: RunWatch?
    let tab: RequestTab?
    let goBack: () -> Void

    private var isAtHome: Bool { tab == details.firstTab }

    var body: some View {
        switch details.state {
        case .draft: EmptyView()
        case .needsAnswers: if !isAtHome { elsewhere("The questions wait for your answers", "Go to the questions") }
        case .preparing:
            if details.item(.brief) == nil { WorkingBar(details: details, watch: watch) } else if !isAtHome {
                elsewhere("The brief waits for your check", "Go to the brief")
            }
        case .investigating: WorkingBar(details: details, watch: watch)
        case .stuck: StuckBar(details: details)
        case .reportReady, .approved:
            if tab == .report, let report = details.report {
                if details.state == .approved { ApprovedBar(details: details, report: report) } else { DecisionBar(details: details, report: report) }
            } else { elsewhere(details.state == .approved ? "You approved the report" : "The report waits for your decision", "Go to the report") }
        case .changing:
            if details.item(.permission) == nil { WorkingBar(details: details, watch: watch) } else if tab != .change {
                elsewhere("A command waits for your permission", "Go to the change")
            }
        case .changeReady:
            if tab == .change, let change = details.change { ChangeBar(details: details, change: change) } else {
                elsewhere("The change is ready to look at", "Go to the change")
            }
        case .done, .declined, .cancelled: ClosedBar(details: details)
        }
    }

    private func elsewhere(_ title: String, _ button: String) -> some View {
        StandingBar(title: title, needsUser: details.state != .approved) { Button(button, action: goBack).buttonStyle(.normal) }
    }
}

struct WorkingBar: View {
    @Environment(AppModel.self) private var model
    let details: RequestDetails
    let watch: RunWatch?

    private var title: String {
        switch details.state {
        case .preparing: details.briefs.isEmpty && !details.answeredQuestions.isEmpty ? "Writing the brief" : "Getting the brief ready"
        case .changing: "Making the change on a branch of its own"
        default: details.followUps.contains { $0.answer == nil } ? "Looking for the answer to your question"
            : details.report.map { $0.checkedAt == nil } == true ? "Checking the report's claims in a second run" : "Investigating"
        }
    }

    var body: some View {
        if let trouble = model.trouble(with: model.engine(of: details.project)), !isRunning {
            StandingBar(title: trouble.need, detail: trouble.why, needsUser: !trouble.endsByItself) { stopButton } more: {
                EngineFix(trouble: trouble, isMain: true)
            }
        } else {
            StandingBar(title: title, detail: "You can do something else. It carries on, also when this window is closed.") {
                if let watch { LiveLine(live: live(watch), stop: stop) } else {
                    ProgressView().controlSize(.small).accessibilityHidden(true)
                    stopButton
                }
            }
        }
    }

    /// A look-up that's running says more than what the program did last.
    private func live(_ watch: RunWatch) -> LiveRun {
        var live = model.current(watch)
        if let lookup = details.lookups.last, lookup.state == .waiting { live.activity = lookup.headline }
        return live
    }

    /// The program is at work, whatever the last look at it said.
    private var isRunning: Bool { watch.map { model.live[$0.runID] != nil } ?? false }
    private var stopButton: some View {
        Button(action: stop) { Label("Stop", systemImage: "stop.fill") }.buttonStyle(.small).help("Stops this. What was found so far is saved.")
    }
    private func stop() { model.perform { try await model.assistant.stop(details.request.id) } }
}

struct StuckBar: View {
    @Environment(AppModel.self) private var model
    let details: RequestDetails
    @State private var isTrying = false

    private var reason: String {
        details.item(.stuck)?.need ?? details.timeline.last { $0.kind == "stuck" }?.detail ?? "It stopped before it was finished."
    }

    var body: some View {
        let missing = details.missingFolders.first
        let isInSettings = missing == nil && reason.localizedCaseInsensitiveContains("settings of") && details.project != nil
        let again = details.item(.stuck)?.isUsersStop == true ? "Carry on" : "Try again"
        StandingBar(title: reason, detail: details.item(.stuck)?.why ?? "What was found so far is saved.", needsUser: true) {
            if let missing {
                Button("Choose folder…") { choose(insteadOf: missing) }.buttonStyle(.main)
            } else if isInSettings, let project = details.project {
                Button("Project settings") { model.screen = .projectSettings(project.id) }.buttonStyle(.main)
            }
            Button(isTrying ? "Starting…" : again, action: tryAgain)
                .buttonStyle(AppButtonStyle(kind: missing != nil || isInSettings ? .normal : .main)).disabled(isTrying)
        }
    }

    private func tryAgain() {
        isTrying = true
        model.perform {
            defer { isTrying = false }
            try await model.assistant.retry(details.request.id)
        }
    }

    private func choose(insteadOf old: ProjectFolder) {
        guard let project = details.project else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.message = "Where is \(old.name) now?"
        panel.prompt = "Use this folder"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        model.perform {
            try model.assistant.setFolders(details.folders(replacing: old, with: folder), of: project.id)
            // With another folder still missing, the next press of Choose folder deals with that one.
            guard details.missingFolders.count == 1 else { return }
            try await model.assistant.retry(details.request.id)
        }
    }
}

struct ClosedBar: View {
    let details: RequestDetails
    var body: some View {
        let when = details.timeline.last { $0.kind == details.state.rawValue }?.createdAt ?? details.request.updatedAt
        let reason = details.decisions.last { $0.kind == .decline }?.note ?? ""
        StandingBar(title: "\(details.state.label), \(when.plain.inSentence)",
                    detail: details.state == .declined ? reason : details.state == .cancelled ? "Nothing more happens here. What was saved stays." : "") {
            EmptyView()
        }
    }
}

// MARK: Before there's anything to read

/// A saved message that hasn't been started.
struct DraftStep: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openDraftInPasteWindow) private var openDraft
    let details: RequestDetails
    @State private var isStarting = false

    var body: some View {
        ClientWords(details: details, title: "What the client sent")
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text("Project").font(.controlStrong)
                Picker("Project", selection: Binding(get: { details.request.projectID }, set: { choose($0) })) {
                    if details.request.projectID == nil { Text("Choose a project").tag(RowID?.none) }
                    ForEach(model.projects) { Text(verbatim: $0.name).tag(RowID?.some($0.id)) }
                }.labelsHidden().fixedSize()
            }
            Text(details.request.projectID == nil ? "Nothing starts until you choose the project it's for."
                 : "Is this the right project? The work starts in its folders.")
                .font(.control).foregroundStyle(Theme.second)
            WrappingRow {
                Button(isStarting ? "Starting…" : "Start") { start() }.buttonStyle(.main).keyboardShortcut(.return, modifiers: .command)
                    .disabled(details.request.projectID == nil || details.sources.isEmpty || isStarting)
                if let openDraft {
                    Button("Change the message") { openDraft(details.request.id) }.buttonStyle(.normal)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading).padding(16).background(Theme.markerSoft)
        .clipShape(RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line, lineWidth: 1))
    }

    private func choose(_ project: RowID?) {
        guard let project else { return }
        model.perform { try model.assistant.setProject(project, of: details.request.id) }
    }
    private func start() {
        isStarting = true
        model.perform {
            defer { isStarting = false }
            try await model.assistant.start(details.request.id)
        }
    }
}

/// While the first steps run: the words, and what comes next.
struct UnderWayStep: View {
    let details: RequestDetails

    let watch: RunWatch?

    var body: some View {
        ClientWords(details: details)
        if !details.lookups.isEmpty {
            AsideSection(title: "Looked up in the database") {
                VStack(spacing: 6) { ForEach(details.lookups) { LookupRow(lookup: $0) } }.environment(\.connectedDatabase, details.databaseLink)
            }.padding(.top, 10)
        }
        if details.state != .stuck { next.padding(.top, 10) }
    }

    private var next: some View {
        AsideSection(title: "What happens next") {
            PointList(points: details.state == .preparing
                      ? ["The app sorts the message and looks through the project, without changing anything.",
                         "If something isn't clear, it asks you up to three questions.",
                         "You check the brief before the investigation starts."]
                      : ["It reads the project's code and writes a report with a file and line for each claim.",
                         "A second run checks those claims.",
                         "The report waits for your decision. Nothing is changed before that."], isNumbered: true)
        }
    }
}
