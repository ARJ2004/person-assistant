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
    /// Goes up after each saved change, so a detail screen knows to read again.
    private(set) var revision = 0
    @ObservationIgnored private var isRefreshing = false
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
            settings = store.appSettings()
            projects = try store.projects()
            attention = try store.attention()
            let waiting = Set(attention.compactMap(\.requestID))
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
    func projectID(of item: AttentionItem) -> RowID? { item.projectID ?? request(item.requestID)?.projectID }
    func waitingCount(in project: RowID) -> Int { attention.filter { projectID(of: $0) == project }.count }

    /// What a request, chat or meeting is doing now, in plain words. Nil when nothing is running for it.
    func activity(of owner: RowID) -> LiveRun? {
        guard let run = try? store.openRun(of: owner) else {
            return (try? store.changes(of: owner))?.last.flatMap { live[$0.id] }
        }
        if let found = live[run.id] { return found }
        let isPaused = attention.contains { $0.dedupeKey == "engine:\(run.engine.rawValue)" }
        return LiveRun(activity: isPaused ? "Waiting for \(run.engine.programName)" : "Waiting for a free slot", text: "", startedAt: run.queuedAt)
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
        perform { [next] in try await self.assistant.save(next) }
    }

    func checkEngine(_ engine: EngineID) async { probes[engine] = await assistant.check(engine) }

    /// Goes to the screen where an item is dealt with.
    func open(_ item: AttentionItem) {
        if let request = item.requestID { screen = .request(request) } else if let meeting = item.meetingID {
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
