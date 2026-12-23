import AssistantCore
import Foundation
import MeetingKit
import Observation

/// Notices calls and records them. Turning them into text is `speech`.
@MainActor @Observable
final class RecorderModel {
    @ObservationIgnored weak var model: AppModel? { didSet { speech.model = model } }
    @ObservationIgnored let assistant: Assistant
    let speech: SpeechWork

    private(set) var status = RecorderStatus()
    /// The meeting being recorded now.
    private(set) var recordingID: RowID?
    /// The last moments of each track's loudness, for the meters.
    private(set) var levels: [RecordingTrack: [Float]] = [:]
    /// A call that was noticed and not answered yet.
    private(set) var offered: MicApp?
    private(set) var hasCallEnded = false
    /// When a recording that started by itself stops by itself.
    private(set) var stopsAt: Date?
    private(set) var isStopping = false

    @ObservationIgnored private let tools: RecorderTools
    @ObservationIgnored private var calls = CallWatch()
    @ObservationIgnored private var recordedApp: MicApp?
    @ObservationIgnored private var following: Task<Void, Never>?
    @ObservationIgnored private var watching: Task<Void, Never>?
    @ObservationIgnored private var keeper: AnyObject?
    @ObservationIgnored private var watched: Watched?
    @ObservationIgnored private var stopping: Task<Void, Never>?
    @ObservationIgnored private var isPanelHidden = false
    @ObservationIgnored private var hasShownAdvice = false

    private struct Watched: Equatable { var mode: AppSettings.MeetingOffer, ignored: [String] }
    static let meterLength = 16
    /// A call app lets go of the microphone for a moment when a device changes, so an end is only believed after this.
    @ObservationIgnored var patience: Duration = .seconds(20)

    init(assistant: Assistant, tools: RecorderTools? = nil) {
        self.assistant = assistant
        let tools = if let tools { tools } else { RecorderTools.live(models: assistant.paths.models) }
        self.tools = tools
        speech = SpeechWork(assistant: assistant, tools: tools)
        speech.isRecording = { [weak self] in self?.recordingID != nil }
    }

    /// True while something is being recorded, so quitting asks first.
    var isBusy: Bool { recordingID != nil }
    var meeting: Meeting? { recordingID.flatMap { id in model?.meetings.first { $0.id == id } ?? (try? assistant.store.meeting(id)) } }
    var advice: [RecordingAdvice] { isStopping ? [] : RecordingAdvice.list(for: status) }
    var isWatching: Bool { watched.map { $0.mode != .off } ?? false }

    // MARK: Launching and quitting

    /// Called once, after the core is open.
    func launch() {
        speech.refresh()
        followSettings()
        Task {
            await recoverCutOff()
            speech.queueWaiting()
        }
    }

    func stopForQuit() async {
        watching?.cancel()
        keeper = nil
        // First the recording: its files are closed and its length saved before anything else can take time.
        await stop(thenRead: false)
        await speech.stopForQuit()
    }

    /// For the voice note button in the paste window: turns an audio file into text on this Mac.
    func text(fromVoiceNote file: URL) async throws -> String { try await speech.text(from: file) }

    /// Recordings a crash left behind get their length back, so they look and work like any other.
    private func recoverCutOff() async {
        for meeting in (try? assistant.store.meetings()) ?? [] where meeting.state == .recorded && meeting.duration == 0 && meeting.id != recordingID {
            guard let folder = meeting.audioFolder else { continue }
            switch await MeetingAudio.find(in: assistant.paths.absolute(folder)) {
            case .tracks(let found)?:
                speech.change(meeting.id) {
                    $0.duration = found.duration
                    $0.endedAt = $0.endedAt ?? $0.startedAt.addingTimeInterval(found.duration)
                }
            case .file?: break
            case nil:
                speech.change(meeting.id) {
                    $0.state = .failed
                    $0.problem = "The app was closed before anything was recorded."
                }
            }
        }
    }

    // MARK: Watching for calls

    private func followSettings() {
        let wanted = withObservationTracking {
            Watched(mode: model?.settings.meetingOffer ?? .off, ignored: model?.settings.ignoredMeetingApps ?? [])
        } onChange: { [weak self] in
            Task { @MainActor in self?.followSettings() }
        }
        guard wanted != watched else { return }
        let isSameWatch = watched?.ignored == wanted.ignored && watched.map { $0.mode != .off } == true && wanted.mode != .off
        watched = wanted
        if wanted.mode == .off || wanted.ignored.contains(offered?.bundleID ?? "") { withdraw() }
        if !isSameWatch { watch(wanted) }
    }

    private func watch(_ wanted: Watched) {
        watching?.cancel()
        keeper = nil
        calls = CallWatch()
        guard wanted.mode != .off else { return }
        let (events, keeper) = tools.watch(Set(wanted.ignored))
        self.keeper = keeper
        watching = Task { [weak self] in
            for await event in events {
                guard !Task.isCancelled else { return }
                self?.take(event)
            }
        }
    }

    func take(_ event: MicEvent) {
        let answer = calls.take(event, mode: watched?.mode ?? .off, offered: offered, isRecording: isBusy, recorded: recordedApp)
        switch answer {
        case .nothing: break
        case .offer(let app):
            offered = app
            isPanelHidden = false
        case .withdraw: withdraw()
        case .start(let app): start(app: app)
        case .adopt(let app): recordedApp = app
        case .ended: callEnded()
        case .backAgain: keepRecording()
        }
        updatePanel()
    }

    private func withdraw() {
        offered = nil
        updatePanel()
    }
    /// Says no to this call. The next one is offered again.
    func dismissOffer() {
        if let offered { calls.dismiss(offered) }
        withdraw()
    }
    func neverOffer(_ app: MicApp) {
        model?.update { if !$0.ignoredMeetingApps.contains(app.bundleID) { $0.ignoredMeetingApps.append(app.bundleID) } }
        withdraw()
    }

    private func callEnded() {
        hasCallEnded = true
        isPanelHidden = false
        guard watched?.mode == .automatic else { return }
        stopsAt = Date().addingTimeInterval(Double(patience.components.seconds))
        stopping?.cancel()
        stopping = Task { [weak self, patience] in
            try? await Task.sleep(for: patience)
            guard !Task.isCancelled, let self, self.hasCallEnded else { return }
            await self.stop()
        }
    }
    /// The call goes on, or the user wants to record what comes after it.
    func keepRecording() {
        hasCallEnded = false
        stopsAt = nil
        stopping?.cancel()
        updatePanel()
    }

    // MARK: Recording

    func start(app: MicApp? = nil) {
        guard recordingID == nil else { return }
        let app = app ?? offered ?? calls.onlyApp
        offered = nil
        do {
            let meeting = try assistant.beginMeeting(title: MeetingNames.title(app: app?.name), appName: app?.name ?? "", projects: [])
            record(into: meeting, of: app)
        } catch { model?.problem = "Recording couldn't start. \(error.localizedDescription)" }
    }

    /// One more try for a meeting that couldn't be recorded.
    func recordAgain(_ id: RowID) {
        guard recordingID == nil, let meeting = try? assistant.store.meeting(id) else { return }
        speech.change(id) {
            $0.state = .recording
            $0.problem = nil
        }
        record(into: meeting, of: calls.onlyApp)
    }

    private func record(into meeting: Meeting, of app: MicApp?) {
        guard let folder = meeting.audioFolder else { return }
        recordingID = meeting.id
        recordedApp = app
        hasCallEnded = false
        stopsAt = nil
        isStopping = false
        isPanelHidden = false
        hasShownAdvice = false
        levels = [:]
        status = RecorderStatus(phase: .starting)
        let capture = tools.capture, url = assistant.paths.absolute(folder)
        following = Task { [weak self] in
            for await status in await capture.statusUpdates() {
                guard !Task.isCancelled else { return }
                self?.show(status)
            }
        }
        updatePanel()
        Task {
            do { try await capture.start(folder: url, captureCallAudio: true) } catch is CancellationError {
                // Stopped while it was starting. The stop puts everything right.
            } catch {
                if recordingID == meeting.id, !isStopping { await stop(because: error.localizedDescription) }
            }
        }
    }

    private func show(_ next: RecorderStatus) {
        // The recorder is idle before it starts and after it stops. Neither is news here.
        guard isBusy, next.phase != .idle else { return }
        status = next
        if next.phase == .recording {
            for (track, level) in [(RecordingTrack.microphone, next.microphone.level), (.call, next.call.level)] {
                levels[track] = ((levels[track] ?? []) + [level]).suffix(Self.meterLength)
            }
        }
        if !hasShownAdvice, !advice.isEmpty {
            hasShownAdvice = true
            isPanelHidden = false
            updatePanel()
        }
    }

    func pause() { Task { await tools.capture.pause() } }
    func resume() { Task { await tools.capture.resume() } }

    /// Stops and saves. The text is made next, unless the app is quitting.
    func stop(thenRead: Bool = true, because problem: String? = nil) async {
        guard let id = recordingID, !isStopping else { return }
        isStopping = true
        stopping?.cancel()
        var result = await tools.capture.stop()
        if let folder = try? assistant.store.meeting(id)?.audioFolder, result.isEmpty,
           case .tracks(let found)? = await MeetingAudio.find(in: assistant.paths.absolute(folder)) { result = found }
        speech.change(id) {
            $0.endedAt = Date()
            $0.duration = result.duration
            $0.state = result.isEmpty ? .failed : .recorded
            $0.problem = problem ?? (result.isEmpty ? "Nothing was recorded." : nil)
        }
        following?.cancel()
        recordingID = nil
        recordedApp = nil
        hasCallEnded = false
        stopsAt = nil
        isStopping = false
        status = RecorderStatus()
        updatePanel()
        if thenRead, !result.isEmpty {
            // A problem on the way doesn't make the sound that was saved any worse.
            speech.toText(id)
        }
    }

    // MARK: Adding a file

    /// Makes a meeting of an audio file. The file is copied, so the original can go.
    func add(_ file: URL) async throws -> RowID {
        var meeting = try assistant.beginMeeting(title: MeetingNames.title(file: file), appName: "Audio file", projects: [])
        do {
            guard let folder = meeting.audioFolder else { throw AssistantError("The file couldn't be saved.") }
            let ending = file.pathExtension.isEmpty ? "" : ".\(file.pathExtension.lowercased())"
            let place = assistant.paths.absolute(folder).appendingPathComponent(MeetingAudio.importedName + ending)
            try await Task.detached { try FileManager.default.copyItem(at: file, to: place) }.value
        } catch {
            try? await assistant.deleteMeeting(meeting.id)
            throw error
        }
        meeting.state = .recorded
        meeting.endedAt = meeting.startedAt
        try assistant.save(meeting)
        speech.toText(meeting.id)
        return meeting.id
    }

    // MARK: The small window

    func hidePanel() {
        isPanelHidden = true
        updatePanel()
    }
    private func updatePanel() { tools.showPanel(self, !isPanelHidden && (offered != nil || isBusy)) }
}

extension RecorderModel {
    enum Pretend: String, CaseIterable { case offer, recording, silent, ended }
    /// Shows a recording that isn't there, for the pictures of the demo.
    func pretend(_ kind: Pretend) {
        offered = nil
        recordingID = nil
        hasCallEnded = kind == .ended
        let waves: [Float] = [0.2, 0.4, 0.7, 0.45, 0.25, 0.6, 0.9, 0.55, 0.3, 0.45, 0.75, 0.4, 0.2, 0.35, 0.6, 0.3]
        let isSilent = kind == .silent
        levels = [.microphone: waves, .call: isSilent ? waves.map { _ in 0 } : waves.reversed()]
        status = RecorderStatus(phase: .recording, elapsed: 724, microphone: .init(state: .recording, level: 0.4, hasHeardSound: true),
                                call: .init(state: .recording, level: 0, hasHeardSound: !isSilent), silentTracks: isSilent ? [.call] : [])
        if kind == .offer { offered = MicApp(name: "Google Chrome", bundleID: "x", pid: 1) } else { recordingID = model?.meetings.first?.id }
    }
}
