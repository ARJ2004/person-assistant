import Foundation

/// Chat with Claude or ChatGPT about a project. Each chat keeps the id of its conversation, so it carries on
/// after the app or the Mac restarts. If the conversation is gone, it's rebuilt from the saved messages.
struct ChatFlow: Sendable {
    let store: Store
    let paths: AppPaths
    let flow: RequestFlow

    func send(_ text: String, in id: RowID) throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        guard text.count <= 200_000 else { throw AssistantError("That message is too long to send. Save it as a file in the project and ask about the file.") }
        try store.write {
            guard var chat = try store.chat(id), let project = try store.project(chat.projectID) else {
                throw AssistantError("That chat no longer exists.")
            }
            guard try store.openRun(of: id) == nil else { throw AssistantError("Wait for the answer, or stop it first.") }
            let history = try store.messages(of: id)
            if history.isEmpty {
                chat.title = Self.title(from: text)
                try store.save(chat)
            }
            var folders = try flow.workingFolders(project)
            if let request = chat.requestID {
                let material = paths.material(of: request)
                if FileManager.default.fileExists(atPath: material.path) { folders.append(material.path) }
            }
            let engine = flow.engine(for: project)
            let prompts = Prompts(store: store, paths: paths)
            let whole = try prompts.chat(chat, project, message: text, history: history)

            let mode: ConversationMode
            let sessionID: RowID
            if let session = try store.session(of: id, purpose: "chat"), session.engine == engine,
               session.workingFolder == folders[0] {
                mode = .resume(session.externalID)
                sessionID = session.id
            } else {
                let session = EngineSession(id: newID(), ownerID: id, engine: engine, externalID: newID(), purpose: "chat",
                                            workingFolder: folders[0], createdAt: Date())
                try store.insert(session)
                mode = .new(session.externalID)
                sessionID = session.id
            }
            var prompt = whole
            // Claude Code takes a message that starts with a slash for one of its own commands.
            if case .resume = mode { prompt = text.hasPrefix("/") ? "# The developer's message\n\(text)" : text }
            let run = Run(
                id: newID(), chatID: id, projectID: project.id, sessionID: sessionID, engine: engine, stage: .chat,
                attempt: 1, state: .queued, priority: 5,
                spec: RunSpec(access: .readProject, conversation: mode, workingFolder: folders[0],
                              extraFolders: Array(folders.dropFirst()), prompt: prompt, rebuildPrompt: whole,
                              rules: Prompts.chatRules, schema: nil, maxTurns: 80, timeout: 1200,
                              blockedFiles: project.blockedFiles),
                queuedAt: Date())
            try store.insert(ChatMessage(id: newID(), chatID: id, author: .user, text: text, createdAt: Date()))
            try store.insert(run)
        }
    }

    static func title(from text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? text
        return line.count > 60 ? line.prefix(57).trimmingCharacters(in: .whitespaces) + "..." : line
    }

    func finish(_ run: Run, _ outcome: RunOutcome, soFar: String?) throws {
        guard let id = run.chatID else { return }
        try store.write {
            var ended = run
            ended.endedAt = Date()
            var messages: [(ChatMessage.Author, String)] = []
            let partial = soFar?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            switch outcome {
            case .answer(let text):
                ended.state = .succeeded
                // The last message alone would drop anything said before a file was read.
                messages = [(.assistant, partial.count > text.count && partial.hasSuffix(text) ? partial : text)]
            case .stopped:
                ended.state = .cancelled
                messages = (partial.isEmpty ? [] : [(.assistant, partial)]) + [(.problem, "You stopped this answer.")]
            case .failed(let failure):
                ended.state = .failed
                ended.failure = failure
                messages = (partial.isEmpty ? [] : [(.assistant, partial)]) + [(.problem, Wording.runProblem(failure))]
            }
            try store.update(ended)
            guard try store.chat(id) != nil else { return }
            for (author, text) in messages {
                try store.insert(ChatMessage(id: newID(), chatID: id, author: author, text: text, runID: run.id, createdAt: Date()))
            }
        }
    }
}
