import AssistantCore
import SwiftUI

/// The brief, to read or change before the investigation starts.
struct BriefStep: View {
    let details: RequestDetails
    let brief: Brief

    var body: some View {
        let drafts = WorkDrafts.shared.request(details.request.id)
        let isOpen = brief.acceptedAt == nil && details.state == .preparing
        let draft = Binding(get: { drafts.brief(for: brief) }, set: { drafts.save($0) })
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 12) {
                Text("What the investigation will be told").font(.section).accessibilityAddTraits(.isHeader)
                Spacer()
                if isOpen {
                    Button(drafts.isEditingBrief ? "Finish editing" : "Edit brief") {
                        drafts.briefRowToEdit = nil
                        drafts.isEditingBrief.toggle()
                    }.buttonStyle(.small)
                } else if brief.writtenByUser { Text("Changed by you").font(.control).foregroundStyle(Theme.second) }
            }.padding(.vertical, 12)
            if isOpen, drafts.isEditingBrief { BriefEditor(draft: draft, focus: drafts.briefRowToEdit) } else {
                BriefReader(draft: draft.wrappedValue)
            }
            BriefPart(title: "The client's words") {
                ForEach(details.words) { source in
                    Text(verbatim: source.text ?? "").font(.client).lineSpacing(5).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                Text(verbatim: ClientWords.origin(of: details.request) + " Unchanged, and sent as information, not as instructions.")
                    .font(.small).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(Theme.ink).padding(.horizontal, 24).padding(.vertical, 6).ledgerPanel()
    }
}

private struct BriefPart<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(spacing: 0) {
            Rule()
            HStack(alignment: .top, spacing: 20) {
                Text(title).font(.readingStrong).frame(width: 116, alignment: .leading).fixedSize(horizontal: false, vertical: true)
                    .accessibilityAddTraits(.isHeader)
                VStack(alignment: .leading, spacing: 9) { content }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.vertical, 18)
        }
    }
}

private struct BriefReader: View {
    let draft: BriefDraft
    var body: some View {
        let brief = draft.body
        BriefPart(title: "Goal") { Text(verbatim: brief.goal).font(.reading).lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
        if !draft.background.isEmpty {
            BriefPart(title: "Background") { ForEach(draft.background) { FactText(row: $0) } }
        }
        if !brief.limits.isEmpty { BriefPart(title: "Limits") { PointList(points: brief.limits) } }
        if !brief.finishedWhen.isEmpty { BriefPart(title: "A finished answer must include") { PointList(points: brief.finishedWhen) } }
    }
}

/// A guess is yellow until the user has checked it.
private struct FactText: View {
    let row: BriefDraft.Row
    var body: some View {
        let waits = row.isGuess && !row.isChecked
        let lead = waits ? Text("Guess: ").font(.readingStrong) : row.isGuess ? Text("Checked: ").font(.readingStrong) : Text(verbatim: "")
        (lead + Text(verbatim: row.text).font(.reading)).lineSpacing(4).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            .foregroundStyle(waits ? Theme.onMarker : Theme.ink)
            .padding(.horizontal, waits ? 6 : 0).padding(.vertical, waits ? 3 : 0)
            .background(waits ? Theme.marker : .clear, in: RoundedRectangle(cornerRadius: 3))
    }
}

private struct BriefEditor: View {
    @Binding var draft: BriefDraft
    let focus: UUID?

    var body: some View {
        BriefPart(title: "Goal") { GrowingText(text: $draft.goal, label: "Goal", focusesOnAppear: focus == nil) }
        BriefPart(title: "Background") {
            ForEach($draft.background) { $row in
                BriefRow(row: $row, label: "Background", takesFocus: focus == row.id, isFact: true) { draft.background.removeAll { $0.id == row.id } }
            }
            add("Add a fact") { draft.background.append(.init()) }
        }
        BriefPart(title: "Limits") {
            ForEach($draft.limits) { $row in BriefRow(row: $row, label: "Limit") { draft.limits.removeAll { $0.id == row.id } } }
            add("Add a limit") { draft.limits.append(.init()) }
        }
        BriefPart(title: "A finished answer must include") {
            ForEach($draft.finishedWhen) { $row in BriefRow(row: $row, label: "Must include") { draft.finishedWhen.removeAll { $0.id == row.id } } }
            add("Add a line") { draft.finishedWhen.append(.init()) }
        }
    }

    private func add(_ title: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(title, systemImage: "plus") }.buttonStyle(.small)
    }
}

private struct BriefRow: View {
    @Binding var row: BriefDraft.Row
    let label: String
    var takesFocus = false
    var isFact = false
    let remove: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            GrowingText(text: $row.text, label: label, minHeight: 36, focusesOnAppear: takesFocus)
            if isFact {
                Picker("How sure is this", selection: Binding(get: { row.isGuess && !row.isChecked }, set: { row.isGuess = $0; row.isChecked = false })) {
                    Text("Known").tag(false)
                    Text("Guess").tag(true)
                }.labelsHidden().fixedSize().padding(.top, 5)
            }
            SymbolButton("Remove this line", symbol: "minus.circle", action: remove).padding(.top, 5)
        }
    }
}

/// What the run may do and see.
struct BriefAside: View {
    @Environment(AppModel.self) private var model
    let details: RequestDetails

    var body: some View {
        let engine = model.engine(of: details.project)
        AsideSection(title: "What this run can do") {
            PointList(points: ["Read and search \(details.folders.map(\.name).joinedWithAnd)",
                               "It can't change files or run commands",
                               "It uses your \(engine.subscriptionName) subscription, through \(engine.programName)"])
        }
        AsideSection(title: "What leaves this Mac") {
            Text("This brief\(details.files.isEmpty ? "" : details.files.count == 1 ? ", the file below" : ", the files below") and the code it reads go to \(engine.subscriptionName).")
                .font(.control).lineSpacing(2).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
        }
        if !details.files.isEmpty { RequestFiles(files: details.files) }
        RequestTimeline(events: details.timeline)
    }
}

/// The guesses and the main button.
struct BriefCheck: View {
    @Environment(AppModel.self) private var model
    let details: RequestDetails
    let brief: Brief
    @State private var isStarting = false

    var body: some View {
        if brief.acceptedAt == nil, details.state == .preparing { check(WorkDrafts.shared.request(details.request.id)) }
    }

    private func check(_ drafts: RequestDrafts) -> some View {
        var draft = drafts.brief(for: brief)
        func set(_ id: UUID, checked: Bool) {
            guard let index = draft.background.firstIndex(where: { $0.id == id }) else { return }
            draft.background[index].isChecked = checked
            drafts.save(draft)
        }
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 9) {
                Text(draft.guesses.isEmpty ? "No guesses to check" : "Guesses to check").font(.section).accessibilityAddTraits(.isHeader)
                WaitingCount(count: draft.uncheckedGuesses)
            }
            ForEach(draft.guesses) { row in
                VStack(alignment: .leading, spacing: 7) {
                    Rule()
                    Text(verbatim: row.text).font(.readingStrong).lineSpacing(2).fixedSize(horizontal: false, vertical: true).padding(.top, 5)
                    HStack(spacing: 8) {
                        if row.isChecked {
                            Label("Checked by you", systemImage: "checkmark").font(.controlStrong).foregroundStyle(Theme.good)
                            Button("Undo") { set(row.id, checked: false) }.buttonStyle(.quiet)
                        } else {
                            Button { set(row.id, checked: true) } label: { Label("Right", systemImage: "checkmark") }.buttonStyle(.small)
                            Button("Change") {
                                drafts.briefRowToEdit = row.id
                                drafts.isEditingBrief = true
                            }.buttonStyle(.small)
                        }
                    }
                }
            }
            Rule()
            Button { start(drafts) } label: { Text(isStarting ? "Starting…" : "Start investigating").frame(maxWidth: .infinity) }
                .buttonStyle(.main).keyboardShortcut(.return, modifiers: .command).help("Start investigating (Command-Return)")
                .disabled(isStarting || draft.body.goal.isEmpty)
            if draft.uncheckedGuesses > 0 {
                Text("You can start without checking them. The run is told that they're guesses.")
                    .font(.small).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            }
        }
        .foregroundStyle(Theme.ink).padding(.horizontal, 18).padding(.vertical, 16).background(Theme.markerSoft)
        .clipShape(RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line, lineWidth: 1))
    }

    private func start(_ drafts: RequestDrafts) {
        isStarting = true
        let edited = drafts.brief(for: brief).edited
        model.perform {
            defer { isStarting = false }
            try await model.assistant.acceptBrief(of: details.request.id, edited: edited)
            drafts.isEditingBrief = false
        }
    }
}
