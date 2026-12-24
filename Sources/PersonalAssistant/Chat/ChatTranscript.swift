import AssistantCore
import SwiftUI

/// The messages, with the answer that's arriving at the end.
struct ChatTranscript: View {
    @Environment(AppModel.self) private var model
    let chat: ChatThread
    let rows: [ChatMessage]
    var lookups: [Lookup] = []
    let watch: RunWatch?
    let retry: (() -> Void)?
    /// Not observed, because it changes with every move of the scroll bar.
    @State private var memory = ScrollMemory()
    @State private var isFollowing = true

    static let width: CGFloat = 780
    private static let end = "end"

    var body: some View {
        let items = ChatItem.all(rows, lookups)
        GeometryReader { frame in
            ScrollViewReader { reader in
                ScrollView {
                    VStack(spacing: 0) {
                        RowStack(isLazy: items.count > 60) {
                            if rows.isEmpty, watch == nil { ChatWelcome(engine: engine) }
                            ForEach(items) { item in
                                switch item {
                                case .message(let message):
                                    ChatMessageRow(message: message, projectID: chat.projectID, retry: message.id == rows.last?.id ? retry : nil)
                                case .lookup(let lookup): LookupRow(lookup: lookup)
                                }
                            }
                            if let watch { LiveAnswer(watch: watch, projectID: chat.projectID).id(watch.runID) }
                        }
                        .environment(\.connectedDatabase, lookups.isEmpty ? nil : model.databaseLink(of: chat.projectID))
                        .frame(maxWidth: Self.width, alignment: .leading).padding(.horizontal, 28).padding(.vertical, 22)
                        .frame(maxWidth: .infinity)
                        Color.clear.frame(height: 1).id(Self.end)
                    }
                    .background {
                        GeometryReader { content in
                            Color.clear.preference(key: SightKey.self, value: .init(
                                top: -content.frame(in: .named("chat")).minY, content: content.size.height, view: frame.size.height))
                        }
                    }
                }
                .coordinateSpace(name: "chat")
                .onPreferenceChange(SightKey.self) { sight in
                    guard let sight else { return }
                    let goesToEnd = memory.follower.saw(sight)
                    if isFollowing != memory.follower.isFollowing { isFollowing = memory.follower.isFollowing }
                    if goesToEnd { reader.scrollTo(Self.end, anchor: .bottom) }
                }
                .onChange(of: rows.last?.id) {
                    // Whoever just sent something wants to see what comes back.
                    if rows.last?.author == .user { goToEnd(reader) }
                }
                .overlay(alignment: .bottom) {
                    if !isFollowing {
                        Button { goToEnd(reader) } label: { Label("Newest", systemImage: "arrow.down") }
                            .buttonStyle(.small).shadow(color: .black.opacity(0.12), radius: 5, y: 2).padding(.bottom, 10)
                            .help("Go to the newest message")
                    }
                }
            }
        }
    }

    private func goToEnd(_ reader: ScrollViewProxy) {
        memory.follower.follow()
        isFollowing = true
        reader.scrollTo(Self.end, anchor: .bottom)
    }

    private var engine: EngineID { model.engine(of: model.project(chat.projectID)) }
}

/// A lazy stack guesses the height of rows it hasn't drawn. With tall answers and low look-ups side by side it guesses
/// wrong enough to end up beside the newest message, so only a long chat uses one.
private struct RowStack<Content: View>: View {
    let isLazy: Bool
    @ViewBuilder let content: Content
    var body: some View {
        if isLazy { LazyVStack(alignment: .leading, spacing: 20) { content } } else { VStack(alignment: .leading, spacing: 20) { content } }
    }
}

@MainActor private final class ScrollMemory { var follower = ScrollFollower() }

private struct SightKey: PreferenceKey {
    static let defaultValue: ScrollFollower.Sight? = nil
    static func reduce(value: inout ScrollFollower.Sight?, nextValue: () -> ScrollFollower.Sight?) { value = nextValue() ?? value }
}

private struct ChatWelcome: View {
    let engine: EngineID
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Ask anything about this project").font(.readingStrong).foregroundStyle(Theme.ink)
            Text("\(engine.subscriptionName) reads the project's code to answer. It can't change files or run commands, and it uses your own subscription through \(engine.programName).")
                .font(.reading).lineSpacing(3).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct ChatMessageRow: View {
    @Environment(AppModel.self) private var model
    let message: ChatMessage
    let projectID: RowID
    let retry: (() -> Void)?

    var body: some View {
        switch message.author {
        case .user:
            VStack(alignment: .trailing, spacing: 3) {
                Text(verbatim: message.text).font(.reading).lineSpacing(4).foregroundStyle(Theme.ink).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 14).padding(.vertical, 10)
                    .background(Theme.selected, in: RoundedRectangle(cornerRadius: 8))
                HStack(spacing: 0) {
                    time.padding(.trailing, 6)
                    SymbolButton("Make this message a request", symbol: "tray.and.arrow.down") {
                        ChatActions(model: model).makeRequest(from: message.text, in: projectID)
                    }
                    CopyIcon(text: message.text)
                }
            }
            .padding(.leading, 60).frame(maxWidth: .infinity, alignment: .trailing)
            .accessibilityElement(children: .contain).accessibilityLabel("You")
        case .assistant:
            VStack(alignment: .leading, spacing: 5) {
                MarkdownBody(text: ChatText.shown(message.text), projectID: projectID)
                HStack(spacing: 0) {
                    CopyIcon(text: ChatText.shown(message.text))
                    files
                    time.padding(.leading, 6)
                }.padding(.leading, -7)
            }
            .accessibilityElement(children: .contain).accessibilityLabel("Answer")
        case .problem:
            NoticeRow(text: message.text, symbol: "exclamationmark.circle") {
                if let retry { Button("Try again", action: retry).buttonStyle(.small) }
            }
        }
    }

    private var time: some View { Text(verbatim: message.createdAt.plain).font(.small).foregroundStyle(Theme.third) }

    /// The same files as in the text, reachable by keyboard.
    @ViewBuilder private var files: some View {
        let files = FileReference.all(in: message.text)
        if !files.isEmpty {
            Menu {
                ForEach(files, id: \.self) { file in
                    Button { model.openCode(file.path, line: file.line, project: projectID) } label: { Text(verbatim: "\(file.path):\(file.line)") }
                }
            } label: { Image(systemName: "curlybraces").font(.system(size: 12)) }
                .menuStyle(.borderlessButton).menuIndicator(.hidden).foregroundStyle(Theme.second).fixedSize().frame(width: 26, height: 24)
                .accessibilityLabel("Open a file from this answer").help("Open a file from this answer")
        }
    }
}

private struct CopyIcon: View {
    let text: String
    @State private var isCopied = false
    var body: some View {
        SymbolButton(isCopied ? "Copied" : "Copy this message", symbol: isCopied ? "checkmark" : "doc.on.doc") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            isCopied = true
            Task { try? await Task.sleep(for: .seconds(2)); isCopied = false }
        }
    }
}

/// The answer while it arrives. It alone reads the live text, so the rest of the chat isn't drawn again with each word.
private struct LiveAnswer: View {
    @Environment(AppModel.self) private var model
    let watch: RunWatch
    let projectID: RowID
    /// Kept for the moment between the end of the run and the saved message.
    @State private var lastText = ""

    var body: some View {
        let live = model.current(watch)
        let text = ChatText.shown(live.text.isEmpty ? lastText : live.text)
        VStack(alignment: .leading, spacing: 12) {
            if !text.isEmpty { MarkdownBody(text: text, projectID: projectID) }
            LiveLine(live: live)
        }
        .onChange(of: live.text) { if !live.text.isEmpty { lastText = live.text } }
        .accessibilityElement(children: .contain).accessibilityLabel("The answer is arriving")
    }
}
