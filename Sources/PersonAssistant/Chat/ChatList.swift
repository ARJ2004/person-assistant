import AssistantCore
import SwiftUI

struct ChatList: View {
    @Environment(AppModel.self) private var model
    let chosen: RowID?
    /// Nil while nothing is searched for.
    @State private var found: Set<RowID>?
    @State private var renaming: ChatThread?
    @State private var deleting: ChatThread?

    private struct Section: Identifiable { var project: Project, chats: [ChatThread]; var id: RowID { project.id } }

    /// Kept outside, because the window makes this list anew for each chat.
    private var words: String {
        get { WorkDrafts.shared.chatSearch }
        nonmutating set { WorkDrafts.shared.chatSearch = newValue }
    }

    private var sections: [Section] {
        let chats = model.chats.filter { found?.contains($0.id) ?? true }
        let byProject = Dictionary(grouping: chats, by: \.projectID)
        return byProject.compactMap { id, chats in model.project(id).map { Section(project: $0, chats: chats) } }
            .sorted { ($0.chats.first?.updatedAt ?? .distantPast) > ($1.chats.first?.updatedAt ?? .distantPast) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Chats").font(.section).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
                Spacer()
                Button { model.screen = .chat(nil) } label: { Label("New chat", systemImage: "square.and.pencil") }
                    .buttonStyle(.small).disabled(chosen == nil).help("Start a new chat")
            }.padding(.horizontal, 14).padding(.top, 20).padding(.bottom, 12)
            if !model.chats.isEmpty {
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.third).accessibilityHidden(true)
                    TextField("Search chats", text: Binding(get: { words }, set: { words = $0 }), prompt: Text.prompt("Search chats")).textFieldStyle(.plain).font(.control).onExitCommand { words = "" }
                    if !words.isEmpty { SymbolButton("Clear the search", symbol: "xmark.circle.fill") { words = "" } }
                }
                .padding(.horizontal, 9).frame(height: 30).background(Theme.panel, in: RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.control, lineWidth: 1)).padding(.horizontal, 12).padding(.bottom, 8)
            }
            list
        }
        .background(Theme.sidebar.opacity(0.5))
        .task(id: words) { await search() }
        .chatDialogs(renaming: $renaming, deleting: $deleting)
    }

    @ViewBuilder private var list: some View {
        let sections = sections
        if sections.isEmpty {
            Text(model.chats.isEmpty ? "Chats you start are kept here." : "No chat has these words.")
                .font(.control).foregroundStyle(Theme.second).padding(.horizontal, 16).padding(.top, 6)
            Spacer()
        } else {
            ScrollViewReader { reader in ScrollView {
                LazyVStack(alignment: .leading, spacing: 2) {
                    ForEach(sections) { section in
                        Text(verbatim: section.project.name).font(.smallStrong).foregroundStyle(Theme.third).lineLimit(1)
                            .padding(.horizontal, 8).padding(.top, 10).padding(.bottom, 3).accessibilityAddTraits(.isHeader)
                        ForEach(section.chats) { row($0) }
                    }
                }.padding(.horizontal, 8).padding(.bottom, 16)
            }.onAppear { if let chosen { reader.scrollTo(chosen) } } }
        }
    }

    private func row(_ chat: ChatThread) -> some View {
        let isOn = chat.id == chosen
        return Button { model.screen = .chat(chat.id) } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: chat.title).font(.system(size: 13, weight: isOn ? .semibold : .regular)).foregroundStyle(Theme.ink).lineLimit(2)
                    .multilineTextAlignment(.leading)
                Text(verbatim: chat.updatedAt.plain).font(.small).foregroundStyle(Theme.third).lineLimit(1)
            }
            .padding(.horizontal, 8).padding(.vertical, 6).frame(maxWidth: .infinity, alignment: .leading)
            .background(isOn ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 6)).contentShape(RoundedRectangle(cornerRadius: 6))
            .hoverShade().help(chat.title)
        }
        .buttonStyle(.plain).accessibilityAddTraits(isOn ? [.isSelected] : [])
        .contextMenu {
            Button("Rename…") { renaming = chat }
            Button("Delete…", role: .destructive) { deleting = chat }
        }
    }

    private func search() async {
        let wanted = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !wanted.isEmpty else { found = nil; return }
        // Waits for a pause in the typing.
        try? await Task.sleep(for: .milliseconds(150))
        guard !Task.isCancelled else { return }
        let chats = model.chats, store = model.store
        let result = await Task.detached(priority: .userInitiated) { ChatSearch.matches(chats, wanted, in: store) }.value
        if !Task.isCancelled { found = result }
    }
}
