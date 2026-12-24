import AppKit
import AssistantCore
import SwiftUI
import UniformTypeIdentifiers

struct RequestHeader: View {
    @Environment(AppModel.self) private var model
    let details: RequestDetails
    let current: RequestTab?
    let pick: (RequestTab) -> Void

    @State private var isRenaming = false
    @State private var newTitle = ""
    @State private var isSavingTest = false
    @State private var asksCancel = false
    @State private var asksDelete = false
    @FocusState private var isTitleFocused: Bool

    private var request: Request { details.request }

    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            facts
            title
            if !tabs.isEmpty { TabRow(items: tabs, current: current, pick: pick) } else { Color.clear.frame(height: 9) }
        }
        .padding(.horizontal, 36).padding(.top, 22).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rule() }
        .sheet(isPresented: $isSavingTest) { ScoreCaseSheet(details: details) }
        .confirmationDialog("Cancel this request?", isPresented: $asksCancel) {
            Button("Cancel request", role: .destructive) { model.perform { try await model.assistant.cancel(request.id) } }
            Button("Keep it", role: .cancel) {}
        } message: {
            Text("What's running stops, and a change that isn't merged yet loses its working copy. The message, answers and report stay in Past requests.")
        }
        .confirmationDialog("Delete this request?", isPresented: $asksDelete) {
            Button("Delete request", role: .destructive) { delete() }
            Button("Keep it", role: .cancel) {}
        } message: {
            Text("This deletes the message, its files, the answers, briefs, reports and chats about it from this Mac. Your project folder isn't touched. It can't be undone.")
        }
    }

    private var facts: some View {
        HStack(alignment: .center, spacing: 14) {
            WrappingRow(spacing: 14, lineSpacing: 6) {
                // What waits says more than the state, and beside "Brief to check" a "Preparing" would sound like a contradiction.
                if let item = details.items.first { WaitingTag(title: item.label, symbol: item.symbol) } else { StateLabel(state: request.state) }
                if let project = details.project {
                    Button(project.name) { model.screen = .project(project.id) }.buttonStyle(.plain).font(.control).foregroundStyle(Theme.second)
                        .help("Show everything of \(project.name)")
                }
                if let type = request.type { Text(type.label).font(.control).foregroundStyle(Theme.second) }
            }
            Spacer(minLength: 0)
            MoreMenu(label: "More for this request") { menu }
        }
    }

    @ViewBuilder private var title: some View {
        if isRenaming {
            TextField("Title", text: $newTitle).textFieldStyle(.plain).font(.screenTitle).focused($isTitleFocused)
                .onSubmit(rename).onExitCommand { isRenaming = false }
                .onChange(of: isTitleFocused) { if !isTitleFocused { rename() } }
                .onAppear { isTitleFocused = true }
                .padding(.bottom, 2).overlay(alignment: .bottom) { Rectangle().fill(Theme.link).frame(height: 2) }
        } else {
            Text(verbatim: details.title).font(.screenTitle).foregroundStyle(Theme.ink).textSelection(.enabled)
                .lineLimit(3).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                .contextMenu { Button("Rename", action: startRenaming) }
        }
    }

    private var tabs: [TabRow<RequestTab>.Item] {
        RequestTab.allCases.filter(details.has).map { .init(tab: $0, title: $0.label, isDone: details.isDone($0)) }
    }

    // MARK: Menu

    @ViewBuilder private var menu: some View {
        Button("Rename", action: startRenaming)
        Menu("Kind of request") {
            ForEach(RequestType.allCases) { type in
                Button { model.perform { try model.assistant.setType(type, of: request.id) } } label: {
                    if request.type == type { Label(type.label, systemImage: "checkmark") } else { Text(type.label) }
                }
            }
        }
        if let project = details.project {
            Button("Chat about this request") { chat(in: project) }
        }
        Divider()
        Button("Export as Markdown…", action: export)
        Button("Save as a test…") { isSavingTest = true }.disabled(details.report == nil)
        Divider()
        if !request.state.isClosed { Button("Cancel request…") { asksCancel = true } }
        Button("Delete request…", role: .destructive) { asksDelete = true }
    }

    private func startRenaming() {
        newTitle = details.title
        isRenaming = true
    }
    private func rename() {
        guard isRenaming else { return }
        isRenaming = false
        let title = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != details.title else { return }
        model.perform { try model.assistant.rename(request.id, to: title) }
    }
    private func chat(in project: Project) {
        model.perform {
            // An empty one from before is used again, so looking twice doesn't leave two.
            let open = try model.store.chats(in: project.id).first { try $0.requestID == request.id && model.store.messages(of: $0.id).isEmpty }
            model.screen = .chat(try open?.id ?? model.assistant.newChat(in: project.id, about: request.id))
        }
    }
    private func export() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = details.title.map { "/:\\".contains($0) ? "-" : String($0) }.joined() + ".md"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        model.perform { try Data(try model.assistant.markdown(for: request.id).utf8).write(to: file, options: .atomic) }
    }
    private func delete() {
        model.perform {
            model.screen = .home
            try await model.assistant.deleteRequest(request.id)
            WorkDrafts.shared.forget(request: request.id)
        }
    }
}

/// Keeps a finished request as a test of the project's guide.
struct ScoreCaseSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let details: RequestDetails
    @State private var chosen: Set<String> = []
    @State private var more = ""
    @State private var problem: String?

    /// Files the report found something in, offered as a start.
    private var files: [String] {
        var seen: Set<String> = []
        return details.claims.filter { $0.verdict == .confirmed }.flatMap(\.evidence).map(\.file).filter { seen.insert($0).inserted }
    }
    private var expected: [String] {
        files.filter(chosen.contains) + more.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Save as a test").font(.section)
            Text("The test asks the same thing again, with and without the project's guide, and counts how many of these parts the answer names. Choose only what was really affected.")
                .font(.control).lineSpacing(2).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            if !files.isEmpty {
                ScrollView {
                    VStack(alignment: .leading, spacing: 7) {
                        ForEach(files, id: \.self) { file in
                            Toggle(isOn: Binding(get: { chosen.contains(file) }, set: { if $0 { chosen.insert(file) } else { chosen.remove(file) } })) {
                                Text(verbatim: file).font(.code)
                            }
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                }.frame(maxHeight: 180).fixedSize(horizontal: false, vertical: true).ledgerPanel()
            }
            Text("Other parts, one on each line").font(.controlStrong)
            GrowingText(text: $more, label: "Other parts, one on each line", prompt: "A file, a table or a screen", minHeight: 70, maxHeight: 140)
            if let problem { ProblemNote(text: problem) }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.normal).keyboardShortcut(.cancelAction)
                Button("Save test") {
                    do {
                        try model.assistant.addScoreCase(from: details.request.id, expected: expected)
                        dismiss()
                    } catch { problem = error.localizedDescription }
                }.buttonStyle(.main).keyboardShortcut(.return, modifiers: .command).disabled(expected.isEmpty)
            }
        }
        .padding(22).frame(width: 500).background(Theme.window)
    }
}
