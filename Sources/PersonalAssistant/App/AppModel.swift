import AppKit
import AssistantCore
import Observation
import SwiftUI

enum Screen: Hashable {
    case home
    /// Home, showing one project only.
    case project(RowID)
    case projectSettings(RowID)
    case request(RowID)
    case history
    case chat(RowID?)
    case meetings
    case meeting(RowID)
    case settings
}

/// What the screens show. Reads come from the store after each saved change, and every action goes through `Assistant`.
@MainActor @Observable
final class AppModel {
    @ObservationIgnored let assistant: Assistant
    @ObservationIgnored let recorder: RecorderModel

    var screen: Screen = .home
    /// A problem to show in an alert.
    var problem: String?
    var isAddingProject = false
    /// The project whose database is being connected, in a sheet.
    var askingDatabase: DatabaseAsk?
    /// What each project's files say about its database.
    var databaseGuesses: [RowID: [DatabaseGuess]] = [:]
    /// Made-up databases, for pictures alone. Nil in the app people use.
    @ObservationIgnored var databasePreview: DatabasePreview?

    private(set) var settings: AppSettings
    private(set) var projects: [Project] = []
    private(set) var attention: [AttentionItem] = []
    private(set) var working: [Request] = []
    private(set) var drafts: [Request] = []
    private(set) var recent: [Request] = []
    private(set) var chats: [ChatThread] = []
    private(set) var meetings: [Meeting] = []
    /// What each run is doing, by run id. A running check of a change uses the change's id.
    private(set) var live: [RowID: LiveRun] = [:]
    private(set) var probes: [EngineID: EngineProbe] = [:]
    /// Engines that are being looked at right now.
    private(set) var checking: Set<EngineID> = []
    /// Goes up after each saved change, so a detail screen knows to read again.
    private(set) var revision = 0
    /// The project of each open item, so counting them in the sidebar reads nothing.
    private var itemProjects: [RowID: RowID] = [:]
    @ObservationIgnored private var isRefreshing = false
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var savesLeft = 0
    @ObservationIgnored var onAttention: (([AttentionItem]) -> Void)?

    init(assistant: Assistant) {
        self.assistant = assistant
        settings = assistant.store.appSettings()
        recorder = RecorderModel(assistant: assistant)
        recorder.model = self
        assistant.store.database.observe { [weak self] in Task { @MainActor in self?.scheduleRefresh() } }
        assistant.live.observe { [weak self] in Task { @MainActor in self?.refreshLive() } }
        refresh()
    }

    var store: Store { assistant.store }

    // MARK: Reading

    /// Several saves in a row cause one refresh.
    private func scheduleRefresh() {
        guard !isRefreshing else { return }
        isRefreshing = true
        Task { try? await Task.sleep(for: .milliseconds(30)); isRefreshing = false; refresh() }
    }

    func refresh() {
        do {
            // One that's still being saved is newer than what the store has.
            if savesLeft == 0 { settings = store.appSettings() }
            projects = try store.projects()
            attention = try store.attention() + (databasePreview?.items ?? [])
            itemProjects = Dictionary(uniqueKeysWithValues: attention.compactMap { item in
                (item.projectID ?? request(item.requestID)?.projectID).map { (item.id, $0) }
            })
            let waiting = Set(attention.filter { $0.kind != .database }.compactMap(\.requestID))
            working = try store.requests(states: [.preparing, .investigating, .changing]).filter { !waiting.contains($0.id) }
            drafts = try store.requests(states: [.draft])
            recent = try store.requests(states: [.done, .declined, .cancelled, .approved], limit: 12)
            chats = try store.chats()
            meetings = try store.meetings()
            refreshLive()
            revision += 1
            onAttention?(attention)
        } catch { problem = error.localizedDescription }
    }
    private func refreshLive() { live = assistant.live.snapshot() }

    func project(_ id: RowID?) -> Project? { id.flatMap { id in projects.first { $0.id == id } ?? (try? store.project(id)) } }
    func request(_ id: RowID?) -> Request? { id.flatMap { try? store.request($0) } }

    /// The project an item belongs to, also when it's about a request or a meeting.
    func projectID(of item: AttentionItem) -> RowID? { itemProjects[item.id] ?? item.projectID }
    func waitingCount(in project: RowID) -> Int { attention.filter { projectID(of: $0) == project }.count }

    /// What an item is about: the request's or the meeting's own name.
    func title(of item: AttentionItem) -> String {
        if let request = request(item.requestID) { return store.name(of: request) }
        if let id = item.meetingID, let meeting = meetings.first(where: { $0.id == id }) { return meeting.title }
        return item.need
    }

    /// False for a screen about something that was deleted.
    func exists(_ screen: Screen) -> Bool {
        switch screen {
        case .home, .history, .meetings, .settings, .chat(nil): true
        case .project(let id), .projectSettings(let id): project(id) != nil
        case .request(let id): request(id) != nil
        case .chat(let id?): chats.contains { $0.id == id }
        case .meeting(let id): meetings.contains { $0.id == id }
        }
    }

    /// What a request, chat or meeting is doing now, in plain words. Nil when nothing is running for it.
    func activity(of owner: RowID) -> LiveRun? {
        guard let run = try? store.openRun(of: owner) else {
            return (try? store.changes(of: owner))?.last.flatMap { live[$0.id] }
        }
        if let found = live[run.id] { return found }
        return LiveRun(activity: trouble(with: run.engine) != nil ? "Waiting for \(run.engine.programName)" : "Waiting for a free slot", text: "", startedAt: run.queuedAt)
    }

    // MARK: Doing

    /// Runs an action and shows its problem, if it has one, in the user's words.
    func perform(_ action: @escaping @MainActor () async throws -> Void) {
        Task {
            do { try await action() } catch is CancellationError {} catch { problem = error.localizedDescription }
        }
    }

    func update(_ change: (inout AppSettings) -> Void) {
        var next = settings
        change(&next)
        settings = next
        // One after the other. Two at once could reach the disk in the wrong order and undo the newer one.
        let before = saving
        savesLeft += 1
        saving = Task { [next] in
            await before?.value
            do { try await assistant.save(next) } catch { problem = error.localizedDescription }
            savesLeft -= 1
        }
    }

    func settingsSaved() async { await saving?.value }

    // MARK: Claude Code and Codex

    func checkEngine(_ engine: EngineID) async {
        // A program the user has just chosen has to be saved before it can be looked at.
        await saving?.value
        checking.insert(engine)
        let probe = await assistant.check(engine)
        checking.remove(engine)
        probes[engine] = probe
    }

    /// Looks again, and lets waiting work go on when it can.
    func retryEngine(_ engine: EngineID) async {
        await checkEngine(engine)
        let failure = probes[engine]?.failure
        // With a new problem, such as signed out after it was installed, the item has to say the new thing.
        if failure == nil || known(engine).map({ $0.failure != failure }) == true { await assistant.tryAgain(engine) }
    }

    /// After the user was away, most likely in Terminal. A plan limit ends by itself, so it isn't tried each time.
    func lookAtEnginesAgain() {
        for engine in EngineID.allCases where !checking.contains(engine) {
            let isWaiting = known(engine)?.endsByItself == false
            if isWaiting || probes[engine]?.isReady == false { Task { await retryEngine(engine) } }
        }
    }

    func engineItem(_ engine: EngineID) -> AttentionItem? { attention.first { $0.dedupeKey == "engine:\(engine.rawValue)" } }
    private func known(_ engine: EngineID) -> EngineTrouble? { engineItem(engine).flatMap { EngineTrouble($0) } }
    /// What keeps an engine from working now. Nil while it's ready, or not looked at yet.
    func trouble(with engine: EngineID) -> EngineTrouble? {
        // The newest look counts, except that a plan limit doesn't show in it.
        if let failure = probes[engine]?.failure {
            return EngineTrouble(engine: engine, failure: failure)
        }
        return known(engine).flatMap { $0.endsByItself || probes[engine] == nil ? $0 : nil }
    }
    /// For pictures of states this machine isn't in.
    func pretend(_ probe: EngineProbe?, for engine: EngineID) { probes[engine] = probe }

    /// Goes to the screen where an item is dealt with.
    func open(_ item: AttentionItem) {
        if item.kind == .database, let project = projectID(of: item) {
            // One that's connected already has a problem, and that's dealt with in the settings.
            if databaseLink(of: project) == nil { askingDatabase = DatabaseAsk(project: project) } else { screen = .projectSettings(project) }
        } else if let request = item.requestID { screen = .request(request) } else if let meeting = item.meetingID {
            screen = .meeting(meeting)
        } else if item.kind == .guide || item.dedupeKey.hasPrefix("setup:"), let project = item.projectID {
            screen = .projectSettings(project)
        } else { screen = .settings }
    }

    func openCode(_ path: String, line: Int, project id: RowID) {
        guard let file = assistant.file(path, in: id) else {
            problem = "\(path) isn't in the project any more, or it was never there."
            return
        }
        let editor = project(id)?.editor ?? settings.editor
        if let link = editor.link(file: file, line: line), NSWorkspace.shared.urlForApplication(toOpen: link) != nil {
            NSWorkspace.shared.open(link)
        } else if editor == .xcode {
            perform { _ = try await Command.run("/usr/bin/xed", ["--line", "\(line)", file.path]) }
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([file])
        }
    }
}
