import AssistantCore
import SwiftUI

/// The small window for getting a request in, from any app.
struct QuickPasteView: View {
    @Bindable var editor: DraftEditor
    let close: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(spacing: 0) {
            header
            Rule()
            if let cut = editor.cut { SplitView(editor: editor, cut: cut) } else { form }
            Rule()
            footer
        }
        .background(Theme.window).foregroundStyle(Theme.ink)
    }

    private var header: some View {
        HStack(spacing: 10) {
            LedgerMark()
            Text(editor.cut == nil ? "New request" : "Split into requests").font(.system(size: 15, weight: .semibold)).accessibilityAddTraits(.isHeader)
            Spacer()
            Text("Esc closes and keeps a draft").font(.small).foregroundStyle(Theme.second)
            IconButton(title: "Close and keep a draft (Esc)", symbol: "xmark", action: close)
        }.padding(.leading, 20).padding(.trailing, 12).padding(.vertical, 9)
    }

    private var form: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 5) {
                Text("What did the client send?").font(.controlStrong)
                MessageBox(editor: editor, takesFocus: true).frame(minHeight: 110)
                HStack {
                    Button { editor.chooseFiles() } label: { Label("Add a file", systemImage: "plus") }.buttonStyle(.small)
                    Spacer()
                    Button("Split into several requests") { startSplit() }.buttonStyle(.textLink).font(.control)
                        .disabled(editor.text.isEmpty)
                }.padding(.top, 3)
            }
            if filesHeight > 0 { ScrollView { DraftFiles(editor: editor) }.frame(height: filesHeight).scrollBounceBehavior(.basedOnSize) }
            project
            HStack(alignment: .top, spacing: 14) {
                Field(title: "Who sent it") { SenderField(editor: editor) }
                Field(title: "Where") {
                    Picker("Where", selection: $editor.channel) {
                        Text("Not set").tag("")
                        Divider()
                        ForEach(channels, id: \.self) { Text($0).tag($0) }
                    }.labelsHidden()
                }.frame(width: 150)
                Field(title: "When") {
                    DatePicker("When", selection: $editor.receivedAt, displayedComponents: [.date, .hourAndMinute])
                        .labelsHidden().datePickerStyle(.compact)
                }.fixedSize()
            }
            if let problem = editor.problem { ProblemNote(text: problem) }
        }.padding(.horizontal, 20).padding(.vertical, 16)
    }
    private var filesHeight: CGFloat {
        let count = editor.files.count + editor.voiceNotes.count + (editor.filesComing > 0 ? 1 : 0)
        return count == 0 ? 0 : count <= 3 ? 50 : 116
    }
    /// A draft made elsewhere may name a channel that isn't in the list.
    private var channels: [String] {
        DraftEditor.channels + (editor.channel.isEmpty || DraftEditor.channels.contains(editor.channel) ? [] : [editor.channel])
    }

    /// Yellow while it waits for the user to say which project this is.
    private var project: some View {
        let isWaiting = editor.projectID == nil && editor.hasContent
        return VStack(alignment: .leading, spacing: 10) {
            Field(title: "Project") { ProjectPicker(editor: editor).frame(maxWidth: 300) }
            if model.projects.isEmpty {
                Text("Add a project in the main window first. This is kept as a draft until then.").font(.control).foregroundStyle(Theme.second)
            }
            SuggestedProject(editor: editor)
        }
        .padding(12).frame(maxWidth: .infinity, alignment: .leading)
        .background(isWaiting ? Theme.markerSoft : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line, lineWidth: 1))
    }

    private var footer: some View {
        HStack(spacing: 10) {
            Label(footnote.words, systemImage: footnote.symbol).font(.small).foregroundStyle(Theme.second)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            if let cut = editor.cut {
                Button("Back") { editor.cut = nil }.buttonStyle(.normal)
                Button("Save as \(cut.parts.count) drafts") { Task { if await editor.split(start: false) { close() } } }.buttonStyle(.normal)
                    .disabled(cut.parts.count < 2 || !editor.voiceNotes.isEmpty)
                Button("Start \(cut.parts.count) requests") { Task { if await editor.split(start: true) { close() } } }
                    .buttonStyle(.main).keyboardShortcut(.return).disabled(cut.parts.count < 2 || !editor.canStart)
                    .help(editor.whyNotStart ?? "Start them (⌘↩)")
            } else {
                Button("Save as draft") { saveDraft() }.buttonStyle(.normal).keyboardShortcut("s").disabled(!editor.hasContent)
                Button { Task { if await editor.start() { close() } } } label: {
                    HStack(spacing: 8) { Text(editor.isStarting ? "Starting…" : "Start"); Text("⌘↩").fontWeight(.regular).accessibilityHidden(true) }
                }.buttonStyle(.main).keyboardShortcut(.return).disabled(!editor.canStart).help(editor.whyNotStart ?? "Start (⌘↩)")
            }
        }.padding(.horizontal, 20).padding(.vertical, 12)
    }

    /// Why Start can't be pressed, when that isn't plain to see. Otherwise what happens to the message.
    private var footnote: (words: String, symbol: String) {
        if editor.cut != nil && editor.projectID == nil { return ("To start them, go back and choose a project first.", "info.circle") }
        if editor.hasContent, editor.projectID != nil || editor.suggestion == nil, let reason = editor.whyNotStart { return (reason, "info.circle") }
        let engine = model.engine(of: model.project(editor.projectID))
        if editor.canStart, let trouble = model.trouble(with: engine) {
            return ("\(trouble.need). A started request waits until that's fixed.", "exclamationmark.triangle")
        }
        return ("The original is saved on this Mac, outside your code folder.", "lock")
    }

    private func startSplit() {
        editor.cut = MessageCut(editor.text)
        editor.problem = editor.cut == nil ? "This is one short sentence, so there's nowhere to split it." : nil
    }
    /// Puts it away under Drafts on Home, and leaves the window empty for the next one.
    private func saveDraft() {
        guard editor.save() != nil else { return }
        editor.rememberSender()
        editor.reset()
        close()
    }
}

/// A name, with the ones used before in a menu beside it.
private struct SenderField: View {
    @Bindable var editor: DraftEditor
    @Environment(AppModel.self) private var model
    var body: some View {
        HStack(spacing: 0) {
            TextField("Who sent it", text: $editor.sender, prompt: Text.prompt("Client, purchasing team")).textFieldStyle(.plain).font(.control)
            if !model.settings.senders.isEmpty {
                Menu {
                    ForEach(model.settings.senders, id: \.self) { name in Button(name) { editor.sender = name } }
                } label: { Image(systemName: "chevron.down") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help("People you've named before")
                    .accessibilityLabel("People you've named before")
            }
        }
        .padding(.horizontal, 9).frame(minHeight: 26).background(Theme.panel, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.control, lineWidth: 1))
    }
}

/// The message in pieces, with a switch before each one that makes it start a new request.
private struct SplitView: View {
    let editor: DraftEditor
    let cut: MessageCut

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Mark where each new request starts. The words stay as they came, and each part keeps the sender, the project and the files.")
                .font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(cut.pieces.enumerated()), id: \.offset) { index, piece in
                        PieceRow(text: piece, number: number(at: index), isFirst: index == 0) { editor.cut?.toggle(index) }
                    }
                }.padding(.vertical, 6)
            }.ledgerPanel()
            if let problem = editor.problem { ProblemNote(text: problem) }
        }.padding(.horizontal, 20).padding(.vertical, 16).frame(maxHeight: .infinity)
    }
    /// The number of the request that starts here. Nil when the piece belongs to the one before.
    private func number(at index: Int) -> Int? {
        guard index == 0 || cut.starts.contains(index) else { return nil }
        return cut.starts.filter { $0 <= index }.count + 1
    }
}

private struct PieceRow: View {
    let text: String
    let number: Int?
    let isFirst: Bool
    let toggle: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                if let number {
                    if !isFirst { Rectangle().fill(Theme.ink).frame(width: 18, height: 2) }
                    Text("Request \(number)").font(.smallStrong)
                }
                if !isFirst {
                    Button(number == nil ? "Start a new request here" : "Join with the one above", action: toggle)
                        .buttonStyle(.textLink).font(.small)
                }
            }
            Text(text.trimmingCharacters(in: .whitespacesAndNewlines)).font(.client).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.horizontal, 14).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
    }
}
