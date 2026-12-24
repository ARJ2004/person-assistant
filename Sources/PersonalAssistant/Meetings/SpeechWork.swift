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
        /// macOS fits the model to this Mac, which moves no bar.
        var isPreparing = false
    }

    private(set) var jobs: [RowID: Job] = [:]
    /// What the transcriber is asked for: the chosen model, or another one that's here when nothing can do its work yet.
    private(set) var usable: SpeechModel?
    /// What does the work until all of the chosen model is here: a half of it, or the model before it. Nil when it's all here.
    private(set) var standIn: SpeechModel?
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
    @ObservationIgnored private var unloading: Task<Void, Never>?
    @ObservationIgnored private var isQuitting = false
    @ObservationIgnored private let downloads: SpeechDownloads
    /// Set for the pictures of the demo.
    private var pretended: Download?

    /// What the core writes on a meeting that was cut off. Such a one carries on by itself.
    static let cutOff = "The app was closed before this was finished. The sound up to then is saved."
    static let stopped = "You stopped it. The recording is saved."

    init(assistant: Assistant, tools: RecorderTools) {
        self.assistant = assistant
        self.tools = tools
        downloads = .of(assistant)
        downloads.isInstalled = tools.isInstalled
        downloads.fetch = tools.download
        downloads.changed = { [weak self] in self?.modelsChanged() }
    }

    // MARK: The model

    var chosen: SpeechModel {
        let id = (model?.settings ?? assistant.store.appSettings()).speechModelID
        return SpeechModel.all.first { $0.id == id } ?? .best
    }
    /// What's still to come, with the small model that tells speakers apart when that isn't here either.
    var downloadSize: String {
        let parts = (missing.isEmpty ? chosen.parts : missing) + (needsSpeakers ? [.speakers] : [])
        return ByteCountFormatter.string(fromByteCount: parts.reduce(0) { $0 + $1.downloadSize }, countStyle: .file)
    }

    var needsSpeakers: Bool { pretended == nil ? !tools.isInstalled(.speakers) : usable == nil }
    /// A download was stopped in the middle, and what had arrived is still here.
    var isPartlyHere: Bool { pretended == nil && missing.contains(where: tools.hasStarted) }

    func refresh() {
        guard pretended == nil else { return }
        let chosen = chosen, missing = chosen.parts.filter { !tools.isInstalled($0) }
        // What does the work of the chosen model now. The last one hears most of the speech when there are two.
        let ready = tools.ready(chosen), other = ready.isEmpty ? SpeechModel.all.first { $0.parts.allSatisfy(tools.isInstalled) } : nil
        let usable = ready.isEmpty ? other : chosen, standIn = missing.isEmpty ? nil : ready.last ?? other
        if missing != self.missing { self.missing = missing }
        if usable != self.usable { self.usable = usable }
        if standIn != self.standIn { self.standIn = standIn }
    }

    /// Stays with the model that's here, for someone who doesn't want to download another one.
    func keepStandIn() {
        guard let standIn else { return }
        choose(standIn)
    }
    func choose(_ speech: SpeechModel) {
        model?.update {
            $0.speechModelID = speech.id
            $0.speechModelBefore = nil
            $0.isGettingSpeechModel = false
        }
        refresh()
        // A text that waits for another model isn't made with this one instead.
        for meeting in (try? assistant.store.meetings()) ?? [] where meeting.isTextBeingMadeAgain && meeting.textAgain?.waitsFor.map({ $0 != speech.id }) ?? false {
            forgetTextAgain(meeting.id)
        }
        queueWaiting()
    }

    /// Downloads of this and of Settings are the same ones.
    var download: Download {
        if let pretended { return pretended }
        if let fraction = downloads.progress[chosen.id] { return .running(fraction) }
        return downloads.problems[chosen.id].map { .failed($0) } ?? .none
    }

    func startDownload(withSpeakers: Bool = true) {
        refresh()
        guard !missing.isEmpty, !isQuitting else { return }
        setIsGetting(true)
        downloads.download(chosen, withSpeakers: withSpeakers)
    }
    /// What has arrived is kept, and the next download goes on from there.
    func stopDownload() {
        setIsGetting(false)
        downloads.cancel(chosen)
    }
    /// Goes on with a download that a quit cut off. One that the user stopped waits for the user.
    func resumeDownload() {
        if (model?.settings ?? assistant.store.appSettings()).isGettingSpeechModel { startDownload() }
    }
    private func setIsGetting(_ value: Bool) {
        if let model, model.settings.isGettingSpeechModel != value { model.update { $0.isGettingSpeechModel = value } }
    }

    private func modelsChanged() {
        refresh()
        if missing.isEmpty, let settings = model?.settings, settings.isGettingSpeechModel || settings.speechModelBefore != nil {
            model?.update {
                $0.isGettingSpeechModel = false
                $0.speechModelBefore = nil
            }
        }
        queueWaiting()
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

    /// True when the chosen model makes a better text from the same sound than the one that's there. It may still have to be downloaded.
    func hasOlderText(_ meeting: Meeting) -> Bool {
        guard meeting.audioFolder != nil, meeting.textAgain == nil else { return false }
        guard let setup = meeting.textSetup else { return true }
        func place(_ id: String) -> Int { SpeechModel.all.firstIndex { $0.id == id } ?? .max }
        return setup.version < TextSetup.current || place(setup.model) > place(chosen.id)
    }

    /// Makes the text once more with the model and the words of today. What's there stays until the new one is complete.
    /// - Parameter better: waits for all of the chosen model, and downloads what's missing of it.
    func textAgain(_ id: RowID, better: Bool = false) {
        refresh()
        let hasToWait = better && !missing.isEmpty
        do { try assistant.beginTextAgain(of: id, waitingFor: hasToWait ? chosen.id : nil) } catch { model?.problem = error.localizedDescription; return }
        if hasToWait { startDownload() } else { toText(id) }
    }
    /// The new text was asked for because of a better model, and that one isn't all here yet.
    func isWaitingForDownload(_ meeting: Meeting) -> Bool {
        meeting.isTextBeingMadeAgain && meeting.textAgain?.waitsFor == chosen.id && !missing.isEmpty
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
        if let meeting = try? assistant.store.meeting(id), isWaitingForDownload(meeting) { return }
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
        await downloads.cancelAll()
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

        // Until all of the chosen model is here, the text remembers what stood in for it. So it's offered again later.
        let made = TextSetup(model: standIn?.id ?? usable.id)
        let spoken = try await tools.transcribe(audio, usable, try assistant.wordsToExpect(for: id)) { progress in
            Task { @MainActor [weak self] in self?.show(progress, of: id) }
        }
        try Task.checkCancellation()
        let segments = spoken.map {
            Segment(in: id, start: $0.start, end: $0.end, speaker: $0.speaker, text: $0.text, otherText: $0.otherText)
        }
        try assistant.setText(segments, of: id, madeWith: made)
        // With two projects, the user first says which part belongs to which.
        guard !segments.isEmpty, let projects = try assistant.store.meeting(id)?.projectIDs, !projects.isEmpty else { return }
        if projects.count > 1, try !assistant.store.segments(of: id).contains(where: { $0.projectID.map(projects.contains) ?? false }) { return }
        do { try await assistant.correctTranscript(of: id) } catch {
            change(id) { $0.problem = "The text is ready, but looking for requests didn't start. \(error.localizedDescription)" }
        }
    }

    private func show(_ progress: SpeechProgress, of id: RowID) {
        guard tasks[id] != nil else { return }
        jobs[id] = Self.job(progress)
    }
    /// Says which of the two models is at work. No time is given, because it differs a lot from Mac to Mac.
    static func job(_ progress: SpeechProgress) -> Job {
        let isFirst = progress.pass == 1, hasTwo = progress.passes > 1
        switch progress.stage {
        case .preparingModel:
            return Job(words: !hasTwo ? "Getting the speech model ready" : isFirst ? "Getting the first of two speech models ready" : "Getting the second speech model ready",
                       fraction: progress.fraction > 0 ? progress.fraction : nil, isPreparing: true)
        case .transcribing:
            return Job(words: !hasTwo ? "Turning speech into text" : isFirst ? "First pass: writing down what was said" : "Second pass: listening again to the parts in Hindi",
                       fraction: progress.fraction)
        case .separatingSpeakers: return Job(words: "Telling the speakers apart", fraction: progress.fraction)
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
    func pretend(isReady: Bool = true, standIn: SpeechModel? = nil, missing: [SpeechModel] = [], download: Download = .none, jobs: [RowID: Job] = [:]) {
        pretended = download
        usable = isReady ? .best : nil
        self.standIn = standIn
        self.missing = missing
        self.jobs = jobs
    }
}
