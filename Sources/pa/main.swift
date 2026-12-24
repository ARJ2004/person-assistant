// The core from a terminal: check the sign-in, send a request and read the report without the app.
import AssistantCore
import DatabaseKit
import Foundation

let usage = """
pa doctor                                   Check Claude Code and Codex
pa projects                                 List projects
pa add <name> <folder>                      Add a project
pa request <file> --project <name>          Send the message in a file and wait for the report
pa answer <request>                         Answer a request's open questions
pa show <request>                           Print a request as Markdown
pa database <project>                       Say which database a project uses and whether one is connected
pa database connect <project>               Connect one. Asks for the connection string, or reads it from a pipe
pa database test <project>                  Try the connection again
pa database ask <project> <query>           Ask one question. It only reads
pa database disconnect <project>            Forget the connection
pa flags <claude> <project> <settings>      Start each kind of run once and print what Claude Code says it may do

Add --data <folder> to use another data folder. The app and this tool can't use the same one at the same time.
Add --ssh <host> to connect to a database through a host from your SSH settings.
"""

func value(_ flag: String) -> String? {
    let list = CommandLine.arguments
    return list.firstIndex(of: flag).flatMap { list.indices.contains($0 + 1) ? list[$0 + 1] : nil }
}
func say(_ text: String) { print(text) }

@MainActor func waitUntilSettled(_ id: RowID, _ assistant: Assistant) async throws {
    var last = ""
    while let request = try assistant.store.request(id) {
        let activity = try assistant.store.openRun(of: id).flatMap { assistant.live.snapshot()[$0.id]?.activity } ?? "Waiting"
        let line = "\(request.state.label): \(activity)"
        if line != last { say(line); last = line }
        for item in try assistant.store.attention() where item.requestID == nil && item.kind == .stuck {
            throw AssistantError("\(item.need). \(item.why)")
        }
        let isWaiting = try assistant.store.attention().contains { $0.requestID == id }
        if isWaiting || request.state.isClosed { return }
        try await Task.sleep(for: .milliseconds(300))
    }
}

@MainActor func handle(_ id: RowID, _ assistant: Assistant) async throws {
    while true {
        try await waitUntilSettled(id, assistant)
        guard let item = try assistant.store.attention().first(where: { $0.requestID == id }) else { return }
        switch item.kind {
        case .question:
            var replies: [RowID: Assistant.Reply] = [:]
            for question in try assistant.store.questions(ofItem: item.id) {
                say("\n\(question.text)\n(\(question.depends))")
                for (index, choice) in question.choices.enumerated() {
                    say("  \(index + 1). \(choice)\(choice == question.suggestion ? " (suggested)" : "")")
                }
                say("Type a number or an answer, or press Return to let the app decide:")
                let line = readLine() ?? ""
                if line.isEmpty { replies[question.id] = .init(.youDecide) } else if let number = Int(line), question.choices.indices.contains(number - 1) {
                    replies[question.id] = .init(.choice, question.choices[number - 1])
                } else { replies[question.id] = .init(.typed, line) }
            }
            try await assistant.answer(item.id, replies: replies)
        case .brief:
            say("\nThe brief is ready, and the investigation starts now.\n")
            try await assistant.acceptBrief(of: id)
        case .report:
            say(try assistant.markdown(for: id))
            return
        default:
            throw AssistantError("\(item.need) \(item.why)")
        }
    }
}

/// For checking a new Claude Code version against a project made to break the limits. `settings` is an empty folder
/// that takes the place of the user's own, so nobody is signed in and no run reaches the AI.
@MainActor func checkFlags(_ program: String, _ project: String, _ settings: String, _ paths: AppPaths) async throws {
    let engine = ClaudeCodeEngine { .init(program: URL(fileURLWithPath: program), configFolder: settings) }
    let probe = await engine.probe()
    say("PROBE \(probe.version ?? "none") \(probe.signIn)")
    let form = #"{"type":"object","properties":{"answer":{"type":"string"}},"required":["answer"],"additionalProperties":false}"#
    let id = newID()
    let kinds: [(String, Access, ConversationMode, String?)] = [
        ("read", .readProject, .new(id), form), ("resume", .readProject, .resume(id), form), ("nothing", .nothing, .oneOff, form),
        ("edit", .editCopy, .new(newID()), form), ("chat", .readProject, .new(newID()), nil)]
    for (name, access, conversation, schema) in kinds {
        let folder = paths.run(name)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let spec = RunSpec(access: access, conversation: conversation, workingFolder: project, extraFolders: [paths.guides.path],
                           prompt: "Say hello.", rules: "Be brief.", schema: schema, maxTurns: 2, timeout: 60)
        for await event in try await engine.launch(spec, folder: folder, probe: probe).events {
            if case .finished(let outcome) = event { say("RUN \(name) \(outcome) \(folder.appendingPathComponent("stream.jsonl").path)") }
        }
        say("SAVED \(name) \(await engine.canResume(id))")
    }
}

/// Typed without showing it, or from a pipe. Never an argument, because those stay in the shell's history and show in the
/// Mac's list of processes.
func readSecretLine(_ question: String) -> String {
    guard isatty(STDIN_FILENO) == 1 else { return readLine() ?? "" }
    FileHandle.standardError.write(Data("\(question)\n".utf8))
    var before = termios()
    tcgetattr(STDIN_FILENO, &before)
    var silent = before
    silent.c_lflag &= ~tcflag_t(ECHO)
    tcsetattr(STDIN_FILENO, TCSAFLUSH, &silent)
    defer { tcsetattr(STDIN_FILENO, TCSAFLUSH, &before) }
    return readLine() ?? ""
}

@MainActor func handleDatabase(_ words: [String], _ assistant: Assistant) async throws {
    let actions = ["connect", "test", "ask", "disconnect"], action = words.first.flatMap { actions.contains($0) ? $0 : nil }
    let name = action == nil ? words.first : words.dropFirst().first
    guard let name, let project = try assistant.store.projects().first(where: { $0.name == name }) else { throw AssistantError("Name one of your projects.") }
    func describe(_ link: DatabaseLink) {
        say("\(link.kind.label), \(link.database)\(link.host.isEmpty ? "" : " on \(link.host)")\(link.sshHost.map { " through \($0)" } ?? "")")
        if let problem = link.problem { say(problem) }
        if link.isExposed { say("This connection isn't encrypted, so others could read the password and the rows on the way.") }
        if link.kind != .sqlite, link.canWrite != false {
            say("\(link.canWrite == true ? "This user could" : "The app can't tell whether this user could") also change data. The app only reads, but only a user that can't write is a real wall. To make one:\n")
            say(assistant.readOnlyUserScript(for: link))
        }
    }
    switch action {
    case "connect":
        let text = readSecretLine("Paste the connection string and press Return. It isn't shown.")
        describe(try await assistant.connectDatabase(text, sshHost: value("--ssh"), for: project.id))
        say("Connected. The string is in this Mac's Keychain.")
    case "test":
        describe(try await assistant.testDatabase(of: project.id))
        say("It works.")
    case "ask":
        guard words.count >= 3 else { throw AssistantError("Write the query after the project's name, in quotes.") }
        let answer = try await assistant.askDatabase(words[2], of: project.id)
        guard answer.state == .done else { throw AssistantError(answer.problem ?? "It didn't work.") }
        say(answer.columns.joined(separator: " | "))
        for row in answer.rows { say(row.map { $0 ?? "NULL" }.joined(separator: " | ")) }
        say("\(answer.rows.count) rows\(answer.isCut ? ", and there are more" : "")\(answer.hidden.isEmpty ? "" : ". Hidden: \(answer.hidden.joined(separator: ", "))")")
    case "disconnect":
        try await assistant.disconnectDatabase(of: project.id)
        say("Disconnected.")
    default:
        if let link = try assistant.databaseLink(of: project.id) { return describe(link) }
        let guesses = await assistant.guessDatabase(of: project.id)
        if guesses.isEmpty { say("Its files don't say which database it uses.") }
        for guess in guesses { say("\(guess.name)\(guess.isSupported ? "" : " (the app can't read it)"), seen in \(guess.seenIn.joined(separator: ", "))") }
        say("None is connected.")
    }
}

do {
    let paths = try value("--data").map { try AppPaths(root: URL(fileURLWithPath: $0, isDirectory: true)) } ?? AppPaths.standard()
    let assistant = try Assistant(paths: paths, databases: DatabaseReader())
    let words = Array(CommandLine.arguments.dropFirst())
    switch words.first {
    case "doctor":
        for engine in EngineID.allCases {
            let probe = await assistant.check(engine)
            say("\(engine.programName): \(probe.program?.path ?? "not found") \(probe.version ?? "")")
            say("  Sign-in: \(probe.signIn)\(probe.fit == .newer ? ". Newer than the app was tested with." : "")")
        }
    case "projects":
        for project in try assistant.store.projects() {
            say("\(project.name): \(try assistant.store.folders(of: project.id).map(\.path).joined(separator: ", "))")
        }
    case "add" where words.count >= 3:
        try assistant.addProject(name: words[1], folders: [URL(fileURLWithPath: words[2], isDirectory: true)])
        say("Added \(words[1]).")
    case "request" where words.count >= 2:
        guard let name = value("--project"), let project = try assistant.store.projects().first(where: { $0.name == name }) else {
            throw AssistantError("Name one of your projects with --project.")
        }
        let lock = try paths.claim()
        defer { withExtendedLifetime(lock) {} }
        await assistant.open()
        let text = try String(contentsOfFile: words[1], encoding: .utf8)
        let id = try assistant.saveDraft(nil, text: text, project: project.id, sender: "", channel: "", receivedAt: Date())
        try await assistant.start(id)
        say("Request \(id)")
        try await handle(id, assistant)
    case "answer" where words.count >= 2:
        let lock = try paths.claim()
        defer { withExtendedLifetime(lock) {} }
        await assistant.open()
        try await handle(words[1], assistant)
    case "database" where words.count >= 2:
        let lock = try paths.claim()
        defer { withExtendedLifetime(lock) {} }
        try await handleDatabase(Array(words.dropFirst()), assistant)
        await assistant.prepareToQuit()
    case "flags" where words.count >= 4: try await checkFlags(words[1], words[2], words[3], paths)
    case "show" where words.count >= 2: say(try assistant.markdown(for: words[1]))
    default: say(usage)
    }
} catch {
    FileHandle.standardError.write(Data("\(error.localizedDescription)\n".utf8))
    exit(1)
}
