import AssistantCore
import Foundation
import MeetingKit
import Observation

extension Meeting {
    /// The text is being made once more, or waits for it.
    var isTextBeingMadeAgain: Bool { textAgain != nil && textAgain?.problem == nil }
    /// The AI is reading the text.
    var isBeingRead: Bool { state == .correcting || state == .finding }
}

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
    /// What makes the text now: the chosen model, or the best one on this Mac until that has been downloaded.
    private(set) var usable: SpeechModel?
    /// Parts of the chosen model that aren't on this Mac yet.
    private(set) var missing: [SpeechModel] = []
    var isModelReady: Bool { usable != nil }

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
    @ObservationIgnored private var isPretending = false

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
        return SpeechModel.all.first { $0.id == id } ?? .best
    }
    /// What's still to come, with the small model that tells speakers apart when that isn't here either.
    var downloadSize: String {
        let parts = (missing.isEmpty ? chosen.parts : missing) + (tools.isInstalled(.speakers) ? [] : [.speakers])
        return ByteCountFormatter.string(fromByteCount: parts.reduce(0) { $0 + $1.downloadSize }, countStyle: .file)
    }

    func refresh() {
        guard !isPretending else { return }
        let missing = chosen.parts.filter { !tools.isInstalled($0) }
        let usable = missing.isEmpty ? chosen : SpeechModel.all.first { $0.parts.allSatisfy(tools.isInstalled) }
        if missing != self.missing { self.missing = missing }
        if usable != self.usable { self.usable = usable }
    }

    /// Stays with the model that's here, for someone who doesn't want to download another one.
    func keepUsable() {
        guard let usable else { return }
        model?.update {
            $0.speechModelID = usable.id
            $0.speechModelBefore = nil
        }
        refresh()
    }

    func startDownload() {
        refresh()
        guard downloading == nil, !missing.isEmpty else { return }
        let wanted = missing, tools = tools, total = Double(wanted.reduce(0) { $0 + $1.downloadSize })
        download = .running(0)
        downloading = Task {
            do {
                var done = 0.0
                for part in wanted {
                    let before = done, size = Double(part.downloadSize)
                    try await tools.download(part) { progress in
                        Task { @MainActor [weak self] in self?.show((before + size * progress.fraction) / total) }
                    }
                    done += size
                }
                // Without it everyone in the call is "Caller", which is still useful. So a problem here stops nothing.
                try? await tools.download(.speakers) { _ in }
                downloading = nil
                download = .none
                if model?.settings.speechModelBefore != nil { model?.update { $0.speechModelBefore = nil } }
                refresh()
                queueWaiting()
            } catch {
                downloading = nil
                download = Task.isCancelled || error is CancellationError ? .none : .failed(error.localizedDescription)
                refresh()
            }
        }
    }
    /// What has arrived is kept, and the next download goes on from there.
    func stopDownload() { downloading?.cancel() }

    private func show(_ fraction: Double) {
        if downloading != nil, case .running = download { download = .running(fraction) }
    }

    // MARK: Meetings

    /// Every recording that has no text yet and wasn't stopped by the user or by a problem, and every text that was being made again.
    func queueWaiting() {
        refresh()
        guard isModelReady else { return }
        for meeting in (try? assistant.store.meetings()) ?? [] where meeting.audioFolder != nil {
            let isWaiting = meeting.state == .recorded && (meeting.problem == nil || meeting.problem == Self.cutOff)
            if isWaiting || meeting.isTextBeingMadeAgain { toText(meeting.id) }
        }
    }

    /// True when the app can make a better text from the same sound than the one that's there.
    func hasOlderText(_ meeting: Meeting) -> Bool {
        // While a part of the model is still to come, the text would only have to be made once more after it.
        guard missing.isEmpty, let usable, meeting.audioFolder != nil, meeting.textAgain == nil else { return false }
        guard let setup = meeting.textSetup else { return true }
        func place(_ id: String) -> Int { SpeechModel.all.firstIndex { $0.id == id } ?? .max }
        return setup.version < TextSetup.current || place(setup.model) > place(usable.id)
    }

    /// Makes the text once more with the model and the words of today. What's there stays until the new one is complete.
    func textAgain(_ id: RowID) {
        do { try assistant.beginTextAgain(of: id) } catch { model?.problem = error.localizedDescription; return }
        toText(id)
    }
    /// Gives up on a new text that's waiting, or puts away what went wrong with it.
    func forgetTextAgain(_ id: RowID) {
        if tasks[id] != nil { return stop(id) }
        do { try assistant.endTextAgain(of: id, problem: nil) } catch { model?.problem = error.localizedDescription }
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
        guard let meeting = try assistant.store.meeting(id), let folder = meeting.audioFolder else { return }
        guard let audio = await MeetingAudio.find(in: assistant.paths.absolute(folder)) else {
            throw AssistantError("The sound of this meeting isn't in its folder any more.")
        }
        refresh()
        guard let usable else { throw AssistantError("The speech model isn't on this Mac any more. Download it on the Meetings screen.") }
        jobs[id] = Job(words: "Getting ready")
        // A text that's there can be read and searched until the new one takes its place.
        if meeting.textAgain == nil { change(id) { $0.state = .transcribing; $0.problem = nil } }
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated], reason: "Turning a meeting into text")
        defer { ProcessInfo.processInfo.endActivity(awake) }

        let spoken = try await tools.transcribe(audio, usable, try assistant.wordsToExpect(for: id)) { progress in
            Task { @MainActor [weak self] in self?.show(progress, of: id) }
        }
        try Task.checkCancellation()
        let segments = spoken.map {
            Segment(in: id, start: $0.start, end: $0.end, speaker: $0.speaker, text: $0.text, otherText: $0.otherText)
        }
        try assistant.setText(segments, of: id, madeWith: TextSetup(model: usable.id))
        // With two projects, the user first says which part belongs to which.
        guard !segments.isEmpty, let projects = try assistant.store.meeting(id)?.projectIDs, !projects.isEmpty else { return }
        if projects.count > 1, try !assistant.store.segments(of: id).contains(where: { $0.projectID.map(projects.contains) ?? false }) { return }
        do { try await assistant.correctTranscript(of: id) } catch {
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
        let isStopped = error is CancellationError || Task.isCancelled
        if (try? assistant.store.meeting(id))?.textAgain != nil {
            // After a quit it carries on at the next launch.
            if isStopped, isQuitting { return }
            do { try assistant.endTextAgain(of: id, problem: isStopped ? nil : error.localizedDescription) } catch { model?.problem = error.localizedDescription }
            return
        }
        let hasText = ((try? assistant.store.segments(of: id)) ?? []).isEmpty == false
        change(id) {
            $0.state = hasText ? .ready : .recorded
            $0.problem = isStopped ? (isQuitting ? nil : Self.stopped) : error.localizedDescription
        }
    }

    // MARK: Voice notes

    /// The same model and words as for a meeting. It isn't corrected on its own, because the request it belongs to is read with care anyway.
    func text(from file: URL, for project: RowID?) async throws -> String {
        refresh()
        guard let usable else {
            throw AssistantError("Voice notes are turned into text on this Mac, and that needs the speech model first (\(downloadSize)). "
                                 + "Download it on the Meetings screen, then add the voice note again.")
        }
        let tools = tools, words = try assistant.wordsToExpect(in: project.map { [$0] } ?? [])
        let spoken = try await line.run { try await tools.transcribe(.file(file), usable, words) { _ in } }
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

extension SpeechWork {
    /// Shows models and work that aren't there, for the pictures of the demo.
    func pretend(usable: SpeechModel?, missing: [SpeechModel] = [], download: Download = .none, jobs: [RowID: Job] = [:]) {
        isPretending = true
        self.usable = usable
        self.missing = missing
        self.download = download
        self.jobs = jobs
    }
}
