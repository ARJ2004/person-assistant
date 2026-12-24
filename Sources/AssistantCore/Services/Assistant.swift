import Foundation

/// The whole core behind one door. The app and the command line tool use only this and the public reads on `store`.
public final class Assistant: Sendable {
    public let store: Store
    public let paths: AppPaths
    public let live: LiveBoard

    let center: RunCenter
    let flow: RequestFlow
    let databases: DatabaseFlow
    let chatFlow: ChatFlow
    let meetingFlow: MeetingFlow
    let correctionFlow: CorrectionFlow
    let changeFlow: ChangeFlow
    let setupFlow: SetupFlow
    let scoring: Scoring
    let intake: Intake
    let history: History

    /// Pass engines only in tests. The app uses the user's own Claude Code and Codex. `databases` reads the projects' databases:
    /// without it, none can be connected.
    public init(paths: AppPaths, engines: [any Engine]? = nil, databases reader: (any DatabaseReading)? = nil,
                secrets: any SecretStore = KeychainSecrets()) throws {
        self.paths = paths
        let store = try Store(url: paths.database, backupFolder: paths.backups)
        self.store = store
        live = LiveBoard()
        let engines = engines ?? [
            ClaudeCodeEngine {
                let settings = store.appSettings()
                return .init(program: settings.programPaths[.claudeCode].map { URL(fileURLWithPath: $0) },
                             configFolder: settings.claudeConfigFolder)
            },
            CodexEngine {
                let settings = store.appSettings()
                return .init(program: settings.programPaths[.codex].map { URL(fileURLWithPath: $0) },
                             acceptedLimits: settings.acceptedCodexLimits)
            }
        ]
        center = RunCenter(store: store, paths: paths, engines: engines, live: live)
        databases = DatabaseFlow(store: store, paths: paths, reader: reader, secrets: secrets)
        flow = RequestFlow(store: store, paths: paths, databases: databases)
        chatFlow = ChatFlow(store: store, paths: paths, flow: flow)
        meetingFlow = MeetingFlow(store: store, paths: paths, flow: flow)
        correctionFlow = CorrectionFlow(store: store, paths: paths, flow: flow, meetings: meetingFlow)
        changeFlow = ChangeFlow(store: store, paths: paths, flow: flow, center: center, live: live)
        setupFlow = SetupFlow(store: store, paths: paths, flow: flow)
        scoring = Scoring(store: store, paths: paths, flow: flow)
        intake = Intake(store: store, paths: paths)
        history = History(store: store, paths: paths, center: center, changes: changeFlow, databases: databases)
    }

    // MARK: Starting and quitting

    /// Puts everything right after the last time, then starts the queue. Call it once, at launch.
    public func open() async {
        databases.endLeftovers()
        await center.setHandler(ResultRouter(self))
        await history.finishDeletes()
        history.cleanUp(olderThan: store.appSettings().keepsRunFilesDays)
        for change in (try? store.changes(in: .checking)) ?? [] {
            // The app was closed while a project's checks were running. The user decides whether to run them again.
            guard let request = try? store.request(change.requestID), request.state == .changing else { continue }
            var editing = change
            editing.state = .editing
            try? store.write {
                try store.save(editing)
                try flow.stick(request, "The app was closed while checks were running.", failure: nil)
            }
        }
        for var meeting in (try? store.meetings()) ?? [] where meeting.state == .recording || meeting.state == .transcribing {
            meeting.state = .recorded
            meeting.problem = "The app was closed before this was finished. The sound up to then is saved."
            try? store.save(meeting)
        }
        await center.recover()
        changeFlow.resumeAtLaunch()
        try? flow.settleStrays()
    }

    /// Runs, and checks of changes, that are going on now.
    public var activeRuns: Int { get async { await center.activeCount + changeFlow.checks.count } }
    /// Stops what's running. It carries on at the next launch.
    public func prepareToQuit() async {
        async let checks: Void = changeFlow.checks.close(stopping: true)
        await center.prepareToQuit()
        await databases.close()
        await checks
    }
    /// Lets what's running end, and starts nothing new.
    public func finishThenStop() async {
        await center.finishThenStop()
        await databases.close()
        await changeFlow.checks.close(stopping: false)
    }

    // MARK: Engines and settings

    public func check(_ engine: EngineID) async -> EngineProbe { await center.probe(engine) }
    public func tryAgain(_ engine: EngineID) async { await center.resume(engine) }
    public func save(_ settings: AppSettings) async throws {
        let before = store.appSettings()
        try store.saveSetting("app", settings)
        if before.programPaths != settings.programPaths || before.claudeConfigFolder != settings.claudeConfigFolder
            || before.engine != settings.engine || before.acceptedCodexLimits != settings.acceptedCodexLimits {
            for engine in EngineID.allCases { await center.resume(engine) }
        }
        await center.kick()
    }

    // MARK: Projects

    @discardableResult
    public func addProject(name: String, folders: [URL], words: String = "") throws -> RowID {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw AssistantError("Give the project a name.") }
        guard !folders.isEmpty else { throw AssistantError("Choose the project's folder.") }
        let project = Project(name: name, words: words)
        try store.write {
            try store.save(project)
            try setFolders(folders, of: project.id)
            for skill in SetupFlow.starterSkills(for: project.id) { try store.save(skill) }
        }
        return project.id
    }

    public func save(_ project: Project) throws {
        guard !project.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw AssistantError("Give the project a name.") }
        try store.save(project)
    }
    public func setFolders(_ folders: [URL], of project: RowID) throws {
        var seen: Set<String> = []
        let list = folders.map { $0.resolvingSymlinksInPath().standardizedFileURL.path }.filter { seen.insert($0).inserted }
        guard !list.isEmpty else { throw AssistantError("A project needs at least one folder.") }
        let data = paths.root.resolvingSymlinksInPath().path
        for path in list {
            if path == data || path.hasPrefix(data + "/") { throw AssistantError("That folder belongs to Personal Assistant. Choose the project's own folder.") }
            if path == "/" || path == NSHomeDirectory() || data.hasPrefix(path + "/") {
                throw AssistantError("Choose the project's own folder. \(path) holds much more than one project.")
            }
        }
        try store.setFolders(list, of: project)
    }
    public func branch(of folder: ProjectFolder) async -> String? { await Git.branch(of: folder.url) }
    public func setArchived(_ archived: Bool, _ project: RowID) throws {
        guard var found = try store.project(project) else { return }
        found.archivedAt = archived ? Date() : nil
        try store.save(found)
    }
    /// Deletes everything saved for the project. Its folder isn't touched.
    public func removeProject(_ id: RowID) async throws { try await history.deleteProject(id) }

    public func scan(_ project: RowID) async throws -> ProjectScan {
        guard let found = try store.project(project) else { throw AssistantError("That project no longer exists.") }
        let setup = setupFlow
        return try await Task.detached(priority: .utility) { try setup.scan(found) }.value
    }
    public func guideFile(of project: Project) -> URL? { try? setupFlow.knowledge.guideFile(of: project) }
    public func guideText(of project: Project) -> String { (try? setupFlow.knowledge.guide(of: project)) ?? "" }
    public func setupDraft(of project: RowID) -> SetupDraft? { setupFlow.draft(of: project) }
    public func startSetup(_ project: Project) async throws {
        let setup = setupFlow
        try await Task.detached { try setup.start(project) }.value
        await center.kick()
    }
    public func answerSetup(_ project: Project, answers: [String]) async throws {
        try setupFlow.answer(project, answers)
        await center.kick()
    }
    public func saveGuide(_ text: String, for project: Project, inRepository: Bool, commands: [String], words: [String]) throws {
        try setupFlow.save(text, for: project, inRepository: inRepository, commands: commands, words: words)
    }
    /// Answers a suggested guide line. It's added only when the user says yes.
    public func settleGuideLine(_ item: AttentionItem, add: Bool) throws {
        if add, let id = item.projectID, let project = try store.project(id),
           let line = try JSON.decode([String: String].self, from: item.payload)["line"] {
            try setupFlow.addGuideLine(line, to: project)
        }
        try store.close(item.id)
    }
    public func save(_ skill: ProjectSkill) throws { try store.save(skill) }
    public func deleteSkill(_ id: RowID) throws { try store.deleteSkill(id) }

    public func addScoreCase(from request: RowID, expected: [String]) throws { try scoring.addCase(from: request, expected: expected) }
    public func deleteScoreCase(_ id: RowID) throws { try store.deleteScoreCase(id) }
    public func runScores(_ project: Project) async throws {
        _ = try scoring.run(project)
        await center.kick()
    }

    // MARK: Getting requests in

    /// A draft is saved as soon as there's something in it, so quitting in mid-typing loses nothing.
    public func saveDraft(_ id: RowID?, text: String, project: RowID?, sender: String, channel: String, receivedAt: Date?) throws -> RowID {
        try store.write {
            var request: Request
            if let id, let found = try store.request(id) {
                // A save that was on its way when the request was started changes nothing any more.
                guard found.state == .draft else { return id }
                request = found
            } else {
                request = Request(id: id ?? newID(), projectID: project, title: "", state: .draft, sender: "", channel: "",
                                  createdAt: Date(), updatedAt: Date())
                try store.insert(request)
                try store.log("draft", for: request.id)
            }
            request.projectID = project; request.sender = sender; request.channel = channel; request.receivedAt = receivedAt
            try store.updateDetails(request)
            let texts = try store.sources(of: request.id).filter { $0.kind == .text }
            if texts.map({ $0.text ?? "" }) != [text.trimmingCharacters(in: .whitespacesAndNewlines)] {
                for old in texts { try store.removeSource(old.id, from: request.id) }
                try intake.addText(text, to: request.id)
            }
            return request.id
        }
    }
    public func addFile(_ url: URL, to request: RowID) throws { try intake.addFile(url, to: request) }
    public func addImage(_ data: Data, to request: RowID) throws { try intake.addData(data, name: "Pasted picture.png", to: request) }
    public func addVoiceNote(_ audio: URL, text: String, to request: RowID) throws { try intake.addVoiceNote(audio, text: text, to: request) }
    public func removeSource(_ source: Source, from request: RowID) throws {
        guard try store.sources(of: request).contains(where: { $0.id == source.id }) else { return }
        try store.removeSource(source.id, from: request)
        for path in [source.relativePath, source.readablePath].compactMap({ $0 }) where path.contains(request) {
            try? FileManager.default.removeItem(at: paths.absolute(path))
        }
    }
    public func suggestProject(for text: String) -> RowID? { (try? intake.suggestProject(for: text)) ?? nil }
    public func split(_ request: RowID, into parts: [String]) throws -> [RowID] { try intake.split(request, into: parts) }
    public func setProject(_ project: RowID, of request: RowID) throws {
        guard var found = try store.request(request), found.state == .draft else { return }
        found.projectID = project
        try store.updateDetails(found)
    }

    public func start(_ request: RowID) async throws {
        try flow.start(request)
        if let project = try store.request(request)?.projectID { databases.freshen(project) }
        await center.kick()
    }

    // MARK: Working on a request

    public struct Reply: Sendable {
        public var kind: AnswerKind
        public var text: String
        public init(_ kind: AnswerKind, _ text: String = "") { self.kind = kind; self.text = text }
    }
    public func answer(_ item: RowID, replies: [RowID: Reply]) async throws {
        try flow.answer(item, with: replies.mapValues { ($0.kind, $0.text) })
        await center.kick()
    }
    public func acceptBrief(of request: RowID, edited: BriefBody? = nil) async throws {
        try flow.acceptBrief(request, edited: edited)
        await center.kick()
    }
    /// `shown` is the report's hash as it was on the screen.
    public func decide(_ kind: DecisionKind, on request: RowID, option: Int? = nil, note: String = "", shown: String) async throws {
        try flow.decide(kind, on: request, option: option, note: note, shown: shown)
        await center.kick()
    }
    public func markDone(_ request: RowID) throws {
        try flow.markDone(request)
        guard try !store.changes(of: request).isEmpty else { return }
        Task { [changeFlow] in await changeFlow.clearAway(request, dropping: false) }
    }
    public func cancel(_ request: RowID) async throws {
        if let run = try flow.cancel(request) { await center.stop(run) }
        if try !store.changes(of: request).isEmpty { await changeFlow.clearAway(request, dropping: true) }
    }
    public func stop(_ request: RowID) async throws {
        if let run = try flow.pause(request, hasChecks: changeFlow.isChecking(request)) { await center.stop(run) }
        await changeFlow.stopChecks(of: request)
    }
    public func retry(_ request: RowID) async throws {
        if try store.request(request)?.resumeState == .changing { try await changeFlow.retry(request) } else { try flow.retry(request) }
        await center.kick()
    }
    public func rename(_ request: RowID, to title: String) throws {
        guard var found = try store.request(request) else { return }
        found.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        try store.updateDetails(found)
        try store.index(request)
    }
    public func setType(_ type: RequestType, of request: RowID) throws { try flow.setType(type, of: request) }

    /// A real file inside the project, or nil. A made-up path in a report opens nothing.
    public func file(_ path: String, in project: RowID) -> URL? {
        EvidenceChecker(folders: ((try? store.folders(of: project)) ?? []).map(\.url)).resolve(path)
    }
    /// True when the code has moved on since the report was written.
    public func codeHasChanged(since report: Report, project: RowID) async -> Bool {
        guard let then = report.codeState, let folder = try? store.folders(of: project).first else { return false }
        return await Git.codeState(of: folder.url) != then
    }

    // MARK: Changes

    public func startChange(_ request: RowID) async throws { try await changeFlow.start(request) }
    public func decideCommand(_ item: RowID, allow: Bool) async throws {
        try changeFlow.decide(item, allow: allow)
        await center.kick()
    }
    public func diff(of change: CodeChange) async throws -> [FileDiff] { try await changeFlow.diff(change) }
    public func askForFix(_ request: RowID, note: String) async throws { try await changeFlow.askForFix(request, note: note) }
    public func openPullRequest(_ request: RowID) async throws -> URL { try await changeFlow.openPullRequest(request) }
    public func dropChange(_ request: RowID) async throws { try await changeFlow.drop(request) }
    public func markMerged(_ request: RowID) async throws { try await changeFlow.markMerged(request) }
    public func clashes(of request: RowID) -> [Clash] { (try? changeFlow.clashes(of: request)) ?? [] }

    // MARK: Chat

    public func newChat(in project: RowID, about request: RowID? = nil) throws -> RowID {
        // A chat sees its request's words, so it has to be in the same project (PRJ-4).
        if let request, try store.request(request)?.projectID != project { throw AssistantError("That request belongs to another project.") }
        let chat = ChatThread(id: newID(), projectID: project, title: "New chat", requestID: request, createdAt: Date(), updatedAt: Date())
        try store.save(chat)
        return chat.id
    }
    public func send(_ text: String, in chat: RowID) async throws {
        try chatFlow.send(text, in: chat)
        if let project = try store.chat(chat)?.projectID { databases.freshen(project) }
        await center.kick()
    }
    public func stopChat(_ chat: RowID) async throws { if let run = try store.openRun(of: chat) { await center.stop(run.id) } }
    /// The draft of the project's guide, while the AI is writing it.
    public func stopSetup(_ project: RowID) async throws { try await stopChat(project) }
    /// The correction of a meeting's text, or the search for requests in it. A meeting can have several runs at once.
    public func stopFinding(in meeting: RowID) async throws {
        for run in try store.runs(of: meeting) where run.state.isOpen { await center.stop(run.id) }
    }
    public func renameChat(_ id: RowID, to title: String) throws {
        guard var chat = try store.chat(id) else { return }
        chat.title = title
        try store.save(chat)
    }
    public func deleteChat(_ id: RowID) async throws { try await history.deleteChat(id) }

    // MARK: Meetings

    /// Saved before the recording starts, so a crash can't lose track of it.
    public func beginMeeting(title: String, appName: String, projects: [RowID]) throws -> Meeting {
        let id = newID()
        let folder = paths.meeting(id)
        try AppPaths.makePrivateFolder(folder)
        let meeting = Meeting(id: id, title: title, appName: appName, state: .recording, projectIDs: projects,
                              audioFolder: paths.relative(folder), duration: 0, startedAt: Date())
        try store.save(meeting)
        return meeting
    }
    public func save(_ meeting: Meeting) throws { try store.save(meeting) }
    public func saveTranscript(_ segments: [Segment], of meeting: RowID) throws { try store.replaceSegments(segments, of: meeting) }
    public func save(_ segment: Segment) throws { try store.save(segment) }
    public func renameSpeaker(_ old: String, to new: String, in meeting: RowID) throws {
        let new = new.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !new.isEmpty else { return }
        try store.renameSpeaker(old, to: new, in: meeting)
    }
    public func findRequests(in meeting: RowID) async throws {
        try meetingFlow.findRequests(in: meeting)
        await center.kick()
    }
    public func keep(_ heard: [RowID], in meeting: RowID, start: Bool) async throws -> RowID {
        let id = try meetingFlow.keep(heard, in: meeting)
        if start { try await self.start(id) }
        return id
    }
    public func drop(_ heard: RowID, in meeting: RowID) throws { try meetingFlow.drop(heard, in: meeting) }
    /// Deletes the sound and keeps the text (MTG-8).
    public func deleteAudio(of id: RowID) throws {
        guard var meeting = try store.meeting(id) else { return }
        if let folder = meeting.audioFolder { try? FileManager.default.removeItem(at: paths.absolute(folder)) }
        meeting.audioFolder = nil
        try store.save(meeting)
    }
    public func deleteMeeting(_ id: RowID) async throws { try await history.deleteMeeting(id) }

    // MARK: History

    public func markdown(for request: RowID) throws -> String { try history.markdown(for: request) }
    public func deleteRequest(_ id: RowID) async throws { try await history.deleteRequest(id) }
}

/// Sends each result to the part of the app that asked for it. Holds the app weakly, because the app holds it.
private final class ResultRouter: RunResultHandler, @unchecked Sendable {
    private weak var assistant: Assistant?
    init(_ assistant: Assistant) { self.assistant = assistant }

    func problem(with answer: String, of run: Run) -> String? {
        func fits<T: Decodable>(_ type: T.Type) -> String? {
            (try? JSON.decode(type, from: answer)) == nil ? "It didn't fit the required form." : nil
        }
        return switch run.stage {
        case .change: fits(ChangeOutput.self) ?? ChangeFlow.problem(with: (try? JSON.decode(ChangeOutput.self, from: answer))?.commandsNeeded ?? [])
        case .setup: fits(SetupOutput.self) ?? ChangeFlow.problem(with: (try? JSON.decode(SetupOutput.self, from: answer))?.checkCommands ?? [])
        case .findRequests: fits(FoundRequests.self)
        case .correct: fits(CorrectionOutput.self)
        case .score: fits(InvestigateOutput.self)
        case .chat: nil
        default: assistant?.flow.problem(with: answer, of: run)
        }
    }

    func lookUp(for run: Run) async throws -> Run? {
        guard let assistant else { return nil }
        return try await assistant.databases.lookUp(for: run) { assistant.live.activity($0, of: run.id) }
    }

    func finish(_ run: Run, _ outcome: RunOutcome) async {
        guard let assistant else { return }
        do { try deliver(run, outcome, to: assistant) } catch {
            // The result couldn't be used or saved. Its owner is told, never left hanging.
            do { try deliver(run, .failed(.other(error.localizedDescription)), to: assistant) } catch {
                var ended = run
                ended.state = .failed
                ended.failure = .other(error.localizedDescription)
                ended.endedAt = Date()
                try? assistant.store.update(ended)
            }
        }
        if run.stage == .correct, let meeting = run.meetingID { await assistant.history.forgetCorrection(of: meeting) }
    }

    private func deliver(_ run: Run, _ outcome: RunOutcome, to assistant: Assistant) throws {
        switch run.stage {
        case .chat: try assistant.chatFlow.finish(run, outcome, soFar: assistant.live.snapshot()[run.id]?.text)
        case .findRequests: try assistant.meetingFlow.finish(run, outcome)
        case .correct: try assistant.correctionFlow.finish(run, outcome)
        case .setup: try assistant.setupFlow.finish(run, outcome)
        case .score: try assistant.scoring.finish(run, outcome)
        case .change: try assistant.changeFlow.finish(run, outcome)
        default: try assistant.flow.finish(run, outcome)
        }
    }
}
