import AssistantCore
import SwiftUI

/// One conversation. It's saved message by message, and the program's own conversation is continued by its id.
struct ChatScreen: View {
    @Environment(AppModel.self) private var model
    let chatID: RowID
    @State private var chat: ChatThread?
    @State private var messages: [ChatMessage] = []
    @State private var lookups: [Lookup] = []
    @State private var watch: RunWatch?
    @State private var isGone = false
    @State private var isSending = false
    @State private var renaming: ChatThread?
    @State private var deleting: ChatThread?

    var body: some View {
        VStack(spacing: 0) {
            if let chat {
                header(chat)
                ChatTranscript(chat: chat, rows: ChatRows.visible(messages), lookups: lookups, watch: watch,
                               retry: watch == nil ? ChatRows.questionToRetry(messages).map { question in { send(question) } } : nil)
                if watch != nil || ChatRows.questionToRetry(messages) != nil, let trouble = model.trouble(with: model.engine(of: model.project(chat.projectID))),
                   !isRunning {
                    EngineNotice(trouble: trouble).frame(maxWidth: ChatTranscript.width).padding(.horizontal, 28).padding(.top, 8)
                }
                composer(chat)
            } else if isGone {
                EmptyNote(title: "This chat was deleted", detail: "Choose another one, or start a new chat.").padding(28)
                Spacer()
            }
        }
        .onChange(of: model.revision, initial: true) { read() }
        .chatDialogs(renaming: $renaming, deleting: $deleting)
    }

    private var isRunning: Bool { watch.map { model.live[$0.runID] != nil } ?? false }

    private func read() {
        do {
            chat = try model.store.chat(chatID)
            isGone = chat == nil
            let saved = try model.store.messages(of: chatID)
            if saved != messages { messages = saved }
            let asked = model.lookups(ofChat: chatID)
            if asked != lookups { lookups = asked }
            watch = model.runWatch(chatID)
        } catch { model.problem = error.localizedDescription }
    }

    private func header(_ chat: ChatThread) -> some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: chat.title).font(.section).foregroundStyle(Theme.ink).lineLimit(2).truncationMode(.tail).help(chat.title)
                    .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    Text(verbatim: model.project(chat.projectID)?.name ?? "").foregroundStyle(Theme.second).lineLimit(1)
                    if let request = model.request(chat.requestID) {
                        Text("about").foregroundStyle(Theme.third)
                        Button { model.screen = .request(request.id) } label: {
                            Text(verbatim: request.title.isEmpty ? "a request" : request.title).foregroundStyle(Theme.link).lineLimit(1)
                        }.buttonStyle(.textLink).help("Open the request")
                    }
                }.font(.control)
            }
            Spacer(minLength: 0)
            if let last = messages.last(where: { $0.author == .user }) {
                Button("Make this a request") { ChatActions(model: model).makeRequest(from: last.text, in: chat.projectID) }.buttonStyle(.small).fixedSize()
                    .help("Saves your last message as a new request, for you to check and start")
            }
            MoreMenu(label: "More for this chat") {
                Button("Rename…") { renaming = chat }
                Button("Delete…", role: .destructive) { deleting = chat }
            }
        }
        .padding(.horizontal, 28).padding(.vertical, 13).overlay(alignment: .bottom) { Rule() }
    }

    private func composer(_ chat: ChatThread) -> some View {
        let text = Binding(get: { WorkDrafts.shared.chats[chatID] ?? "" }, set: { WorkDrafts.shared.chats[chatID] = $0 })
        return ChatComposer(text: text, prompt: messages.isEmpty ? "Ask about the project" : "Write a message",
                            isAnswering: watch != nil, isSending: isSending, send: { send(text.wrappedValue) },
                            stop: { model.perform { try await model.assistant.stopChat(chatID) } })
    }

    private func send(_ words: String) {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !isSending, watch == nil else { return }
        isSending = true
        let isTyped = WorkDrafts.shared.chats[chatID]?.trimmingCharacters(in: .whitespacesAndNewlines) == words
        if isTyped { WorkDrafts.shared.chats[chatID] = nil }
        model.perform {
            defer { isSending = false }
            do { try await model.assistant.send(words, in: chatID) } catch {
                // Nothing typed is lost when it couldn't be sent.
                if isTyped, (WorkDrafts.shared.chats[chatID] ?? "").isEmpty { WorkDrafts.shared.chats[chatID] = words }
                throw error
            }
        }
    }
}

struct ChatComposer: View {
    @Binding var text: String
    let prompt: String
    let isAnswering: Bool, isSending: Bool
    let send: () -> Void
    let stop: () -> Void

    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .bottom, spacing: 10) {
                GrowingText(text: $text, label: "Message", prompt: prompt, minHeight: 38, maxHeight: 220, sendsOnReturn: true,
                            focusesOnAppear: true, onSend: send)
                if isAnswering {
                    Button(action: stop) { Label("Stop", systemImage: "stop.fill") }.buttonStyle(.normal).padding(.bottom, 3)
                        .keyboardShortcut(".", modifiers: .command).help("Stop the answer (Command-period)")
                } else {
                    Button("Send", action: send).buttonStyle(.main).disabled(isEmpty || isSending).padding(.bottom, 3).help("Send (Return)")
                }
            }
            HStack(spacing: 6) {
                Image(systemName: "lock").font(.system(size: 10)).accessibilityHidden(true)
                Text("Saved on this Mac, also what you haven't sent yet.")
                Spacer(minLength: 8)
                Text(isAnswering ? "You can send the next one when this answer is done" : "Return sends, Shift-Return makes a new line")
            }.font(.small).foregroundStyle(Theme.third)
        }
        .frame(maxWidth: ChatTranscript.width).padding(.horizontal, 28).padding(.top, 10).padding(.bottom, 14).frame(maxWidth: .infinity)
    }
}
