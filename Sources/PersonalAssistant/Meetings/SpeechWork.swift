import AssistantCore
import Foundation
import MeetingKit
import Observation

/// Turns recordings into text on this Mac, one after the other, and downloads the model for it.
/// Whatever goes wrong, the sound stays where it is and the meeting says what happened.
@MainActor @Observable
final class SpeechWork {
    enum Download: Equatable { case none, running(Double), failed(String) }
    struct Job: Equatable {
        var words: String
        /// Nil while there's nothing to measure.
        var fraction: Double?
    }

    private(set) var download = Download.none
    private(set) var jobs: [RowID: Job] = [:]
    private(set) var isModelReady = false

    @ObservationIgnored weak var model: AppModel?
    @ObservationIgnored let assistant: Assistant
    @ObservationIgnored private let tools: RecorderTools
    /// A call needs the Mac's strength more than an old recording does.
    @ObservationIgnored var isRecording: @MainActor () -> Bool = { false }
    @ObservationIgnored private let line = OneAtATime()
    @ObservationIgnored private var tasks: [RowID: Task<Void, Never>] = [:]
    @ObservationIgnored private var downloading: Task<Void, Never>?
    @ObservationIgnored private var unloading: Task<Void, Never>?
    @ObservationIgnored private var isQuitting = false

    /// What the core writes on a meeting that was cut off. Such a one carries on by itself.
    static let cutOff = "The app was closed before this was finished. The sound up to then is saved."
    static let stopped = "You stopped it. The recording is saved."

    init(assistant: Assistant, tools: RecorderTools) {
        self.assistant = assistant
        self.tools = tools
        SpeechDownloads.of(assistant).changed = { [weak self] in self?.queueWaiting() }
    }

    // MARK: The model

    var chosen: SpeechModel {
        let id = (model?.settings ?? assistant.store.appSettings()).speechModelID
        return SpeechModel.all.first { $0.id == id } ?? .hinglish
    }
    /// With the small model that tells speakers apart.
    var downloadSize: String {
        ByteCountFormatter.string(fromByteCount: chosen.downloadSize + SpeechModel.speakers.downloadSize, countStyle: .file)
    }

    func refresh() {
        let isReady = tools.isInstalled(chosen)
        if isReady != isModelReady { isModelReady = isReady }
    }

    func startDownload() {
        guard downloading == nil else { return }
        let wanted = chosen, tools = tools
        download = .running(0)
        downloading = Task {
            do {
                try await tools.download(wanted) { progress in
                    Task { @MainActor [weak self] in self?.show(progress.fraction) }
                }
                // Without it everyone in the call is "Caller", which is still useful. So a problem here stops nothing.
                try? await tools.download(.speakers) { _ in }
                downloading = nil
                download = .none
                refresh()
                queueWaiting()
            } catch {
                downloading = nil
                download = Task.isCancelled || error is CancellationError ? .none : .failed(error.localizedDescription)
            }
        }
    }
    /// What has arrived is kept, and the next download goes on from there.
    func stopDownload() { downloading?.cancel() }

    private func show(_ fraction: Double) {
        if downloading != nil, case .running = download { download = .running(fraction) }
    }

    // MARK: Meetings

    /// Every recording that has no text yet and wasn't stopped by the user or by a problem.
    func queueWaiting() {
        refresh()
        guard isModelReady else { return }
        for meeting in (try? assistant.store.meetings()) ?? [] where meeting.state == .recorded && meeting.audioFolder != nil {
            if meeting.problem == nil || meeting.problem == Self.cutOff { toText(meeting.id) }
        }
    }

    /// Does nothing without the model. The meeting's screen offers to download it.
    func toText(_ id: RowID) {
        refresh()
        guard isModelReady, tasks[id] == nil, !isQuitting else { return }
        jobs[id] = Job(words: "Waiting for its turn")
        tasks[id] = Task {
            do { try await line.run { try await self.transcribe(id) } } catch { note(error, on: id) }
            tasks[id] = nil
            jobs[id] = nil
            unloadLater()
        }
    }

    func stop(_ id: RowID) {
        guard let task = tasks[id] else { return }
        jobs[id] = Job(words: "Stopping")
        task.cancel()
    }
    func stopAndWait(_ id: RowID) async {
        tasks[id]?.cancel()
        await tasks[id]?.value
    }

    /// Ends the work so that the next launch takes it up again.
    func stopForQuit() async {
        isQuitting = true
        downloading?.cancel()
        let running = Array(tasks.values)
        for task in running { task.cancel() }
        for task in running { await task.value }
    }

    /// Reads the meeting again first, so a title or project the user just changed isn't overwritten.
    func change(_ id: RowID, _ body: (inout Meeting) -> Void) {
        do {
            guard var meeting = try assistant.store.meeting(id) else { return }
            body(&meeting)
            try assistant.save(meeting)
        } catch { model?.problem = error.localizedDescription }
    }

    private func transcribe(_ id: RowID) async throws {
        while isRecording() {
            jobs[id] = Job(words: "Starts when the recording ends")
            try await Task.sleep(for: .seconds(1))
        }
        guard let folder = try assistant.store.meeting(id)?.audioFolder else { return }
        guard let audio = await MeetingAudio.find(in: assistant.paths.absolute(folder)) else {
            throw AssistantError("The sound of this meeting isn't in its folder any more.")
        }
        jobs[id] = Job(words: "Getting ready")
        change(id) { $0.state = .transcribing; $0.problem = nil }
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "Turning a meeting into text")
        defer { ProcessInfo.processInfo.endActivity(awake) }

        let spoken = try await tools.transcribe(audio, chosen) { progress in
            Task { @MainActor [weak self] in self?.show(progress, of: id) }
        }
        try Task.checkCancellation()
        guard try assistant.store.meeting(id) != nil else { return }
        let segments = spoken.map {
            Segment(in: id, start: $0.start, end: $0.end, speaker: $0.speaker, text: $0.text)
        }
        try assistant.saveTranscript(segments, of: id)
        change(id) {
            $0.state = .ready
            $0.problem = segments.isEmpty ? "No speech was found in this recording." : nil
            $0.duration = max($0.duration, segments.last?.end ?? 0)
        }
        // With two projects, the user first says which part belongs to which.
        guard !segments.isEmpty, try assistant.store.meeting(id)?.projectIDs.count == 1 else { return }
        do { try await assistant.findRequests(in: id) } catch {
            change(id) { $0.problem = "The text is ready, but looking for requests didn't start. \(error.localizedDescription)" }
        }
    }

    private func show(_ progress: SpeechProgress, of id: RowID) {
        guard tasks[id] != nil else { return }
        jobs[id] = switch progress.stage {
        case .preparingModel: Job(words: "Getting the speech model ready. The first time takes a few minutes")
        case .transcribing: Job(words: "Turning speech into text", fraction: progress.fraction)
        case .separatingSpeakers: Job(words: "Telling the speakers apart", fraction: progress.fraction)
        }
    }

    private func note(_ error: Error, on id: RowID) {
        let hasText = ((try? assistant.store.segments(of: id)) ?? []).isEmpty == false
        change(id) {
            $0.state = hasText ? .ready : .recorded
            $0.problem = error is CancellationError || Task.isCancelled ? (isQuitting ? nil : Self.stopped) : error.localizedDescription
        }
    }

    // MARK: Voice notes

    func text(from file: URL) async throws -> String {
        refresh()
        guard isModelReady else {
            throw AssistantError("Voice notes are turned into text on this Mac, and that needs the speech model first (\(downloadSize)). "
                                 + "Download it on the Meetings screen, then add the voice note again.")
        }
        let model = chosen, tools = tools
        let spoken = try await line.run { try await tools.transcribe(.file(file), model) { _ in } }
        unloadLater()
        let text = spoken.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AssistantError("No speech was found in \(file.lastPathComponent).") }
        return text
    }

    /// The model takes a lot of memory, so it goes when nothing has needed it for a minute.
    private func unloadLater() {
        unloading?.cancel()
        let tools = tools
        unloading = Task {
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled, tasks.isEmpty else { return }
            await tools.unload()
        }
    }
}
