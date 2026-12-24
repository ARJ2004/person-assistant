import AssistantCore
import SwiftUI

struct NewChatScreen: View {
    @Environment(AppModel.self) private var model
    @AppStorage("chatProject") private var lastProject = ""
    @State private var isStarting = false

    private static let draftKey = "new"
    private static let starts = [
        "What does this project do, and how is it laid out?", "Where should I start reading the code?",
        "Which parts talk to other systems?"
    ]

    private var project: Project? { model.projects.first { $0.id == lastProject } ?? model.projects.first }

    var body: some View {
        if let project { start(in: project) } else {
            VStack(alignment: .leading, spacing: 12) {
                EmptyNote(title: "Add a project first", detail: "A chat is about one project, so the app needs to know where its code is.")
                Button("Add a project") { model.isAddingProject = true }.buttonStyle(.main)
                Spacer()
            }.padding(28)
        }
    }

    private func start(in project: Project) -> some View {
        let text = Binding(get: { WorkDrafts.shared.chats[Self.draftKey] ?? "" }, set: { WorkDrafts.shared.chats[Self.draftKey] = $0 })
        let engine = model.engine(of: project)
        return VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("New chat").font(.screenTitle).accessibilityAddTraits(.isHeader)
                    HStack(spacing: 10) {
                        Text("About").font(.controlStrong)
                        Picker("Project", selection: Binding(get: { project.id }, set: { lastProject = $0 })) {
                            ForEach(model.projects) { Text(verbatim: $0.name).tag($0.id) }
                        }.labelsHidden().fixedSize()
                    }
                    Text("\(engine.subscriptionName) reads this project's code to answer. It can't change files or run commands, and it uses your own subscription through \(engine.programName).")
                        .font(.reading).lineSpacing(3).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
                    if let trouble = model.trouble(with: engine) { EngineNotice(trouble: trouble) }
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Some ways to start").font(.controlStrong).padding(.top, 8)
                        ForEach(Self.starts, id: \.self) { question in
                            Button { send(question, in: project) } label: {
                                Text(question).font(.reading).foregroundStyle(Theme.ink).multilineTextAlignment(.leading)
                                    .padding(.horizontal, 13).padding(.vertical, 9).frame(maxWidth: .infinity, alignment: .leading)
                                    .contentShape(Rectangle()).ledgerPanel().hoverShade()
                            }.buttonStyle(.plain).disabled(isStarting)
                        }
                    }
                }
                .foregroundStyle(Theme.ink).frame(maxWidth: ChatTranscript.width, alignment: .leading).padding(28).frame(maxWidth: .infinity)
            }
            ChatComposer(text: text, prompt: "Ask about \(project.name)", isAnswering: false, isSending: isStarting,
                         send: { send(text.wrappedValue, in: project) }, stop: {})
        }
    }

    private func send(_ words: String, in project: Project) {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty, !isStarting else { return }
        isStarting = true
        model.perform {
            defer { isStarting = false }
            let id = try model.assistant.newChat(in: project.id)
            if WorkDrafts.shared.chats[Self.draftKey]?.trimmingCharacters(in: .whitespacesAndNewlines) == words {
                WorkDrafts.shared.chats[Self.draftKey] = nil
            }
            do { try await model.assistant.send(words, in: id) } catch {
                // The words go along to the new chat's box, to send again there.
                WorkDrafts.shared.chats[id] = words
                model.screen = .chat(id)
                throw error
            }
            model.screen = .chat(id)
        }
    }
}
