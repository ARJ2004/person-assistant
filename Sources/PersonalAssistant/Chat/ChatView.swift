import AssistantCore
import SwiftUI

/// Chats with Claude or ChatGPT about a project: the list on the left, one conversation on the right.
struct ChatView: View {
    let chatID: RowID?

    var body: some View {
        HStack(spacing: 0) {
            ChatList(chosen: chatID).frame(width: 236)
            Rectangle().fill(Theme.line).frame(width: 1).accessibilityHidden(true)
            Group {
                if let chatID { ChatScreen(chatID: chatID).id(chatID) } else { NewChatScreen() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(Theme.window)
    }
}

/// Changing and removing a chat, from the list or from the chat itself.
@MainActor
struct ChatActions {
    let model: AppModel

    /// Makes a draft from the user's own words, and opens it.
    func makeRequest(from text: String, in project: RowID) {
        model.perform {
            let id = try model.assistant.saveDraft(nil, text: text, project: project, sender: "", channel: "Chat", receivedAt: Date())
            model.screen = .request(id)
        }
    }
    func rename(_ chat: ChatThread, to title: String) {
        let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty, title != chat.title else { return }
        model.perform { try model.assistant.renameChat(chat.id, to: title) }
    }
    func delete(_ chat: ChatThread) {
        model.perform {
            if model.screen == .chat(chat.id) { model.screen = .chat(nil) }
            WorkDrafts.shared.chats[chat.id] = nil
            try await model.assistant.deleteChat(chat.id)
        }
    }
}

extension View {
    /// The two questions that go with renaming and deleting a chat.
    func chatDialogs(renaming: Binding<ChatThread?>, deleting: Binding<ChatThread?>) -> some View {
        modifier(ChatDialogs(renaming: renaming, deleting: deleting))
    }
}

private struct ChatDialogs: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var renaming: ChatThread?
    @Binding var deleting: ChatThread?
    @State private var title = ""

    func body(content: Content) -> some View {
        content
            .onChange(of: renaming) { title = renaming?.title ?? title }
            .alert("Rename this chat", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { chat in
                TextField("Name", text: $title)
                Button("Rename") { ChatActions(model: model).rename(chat, to: title) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Delete this chat?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { chat in
                Button("Delete chat", role: .destructive) { ChatActions(model: model).delete(chat) }
                Button("Keep it", role: .cancel) {}
            } message: { _ in
                Text("This deletes its messages and the saved conversation from this Mac. Requests made from it stay. It can't be undone.")
            }
    }
}
