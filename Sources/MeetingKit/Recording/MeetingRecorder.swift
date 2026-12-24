import AVFoundation
import Foundation

/// Records a meeting as two tracks: the user's microphone and what other apps play.
///
/// One track is enough to keep going. If the call can't be captured, the microphone is still
/// recorded and the status says what's wrong, and the other way round.
public actor MeetingRecorder {
    /// The parts that touch real devices and permissions.
    struct Environment: Sendable {
        var microphone: @Sendable () -> AudioSource
        var call: @Sendable () -> AudioSource
        var askForMicrophone: @Sendable () async throws -> Bool
        var now: @Sendable () -> TimeInterval
        var pieceLength: TimeInterval
        var statusInterval: TimeInterval
        var microphoneTimeout: TimeInterval
        /// Long, because macOS may be asking the user for permission.
        var callTimeout: TimeInterval
        /// When neither track starts at once, how long both keep trying before the recording fails.
        /// Headphones that are just connecting can take both away for a few seconds.
        var secondChance: TimeInterval

        static let live = Environment(
            microphone: { ReopeningSource(MicrophoneCapture(), name: "microphone") },
            call: { ReopeningSource(CallCapture(), name: "call", timing: .init(unheard: 20)) },
            askForMicrophone: { try await MicrophonePermission.request() },
            now: { ProcessInfo.processInfo.systemUptime },
            pieceLength: 60,
            statusInterval: 0.125,
            microphoneTimeout: 10,
            callTimeout: 120,
            secondChance: 10
        )
    }

    private let environment: Environment
    private var phase: RecorderStatus.Phase = .idle
    private var clock: RecordingClock
    private var microphone: TrackRecorder?
    private var call: TrackRecorder?
    /// Why the microphone isn't part of this recording, when it isn't.
    private var microphoneProblem: String?
    private var listeners: [UUID: AsyncStream<RecorderStatus>.Continuation] = [:]
    private var statusTask: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    /// Tells a start that was overtaken by a stop.
    private var attempt = 0

    public init() { self.init(environment: .live) }

    init(environment: Environment) {
        self.environment = environment
        clock = RecordingClock(now: environment.now)
    }

    /// Statuses for as long as the caller listens, about eight times a second while recording.
    public func statusUpdates() -> AsyncStream<RecorderStatus> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: RecorderStatus.self, bufferingPolicy: .bufferingNewest(1)
        )
        let id = UUID()
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeListener(id) }
        }
        continuation.yield(status())
        return stream
    }

    public var currentStatus: RecorderStatus { status() }

    /// Starts recording into a folder, which is made if needed. Throws only when nothing at all can
    /// be recorded. Asks for the microphone the first time.
    public func start(folder: URL, captureCallAudio: Bool) async throws {
        guard phase == .idle else { throw RecorderError.alreadyRecording }
        phase = .starting
        attempt += 1
        let mine = attempt
        microphoneProblem = nil
        clock = RecordingClock(now: environment.now)
        publish()
        do {
            try prepare(folder)
            try await startTracks(folder: folder, captureCallAudio: captureCallAudio, attempt: mine)
        } catch {
            // After a stop, there's nothing of this start left to tidy up.
            if attempt == mine {
                _ = finishTracks()
                phase = .idle
                publish()
            }
            throw error
        }
    }

    public func pause() {
        guard phase == .recording else { return }
        phase = .paused
        clock.pause()
        microphone?.setPaused(true)
        call?.setPaused(true)
        publish()
    }

    public func resume() {
        guard phase == .paused else { return }
        phase = .recording
        clock.start()
        microphone?.setPaused(false)
        call?.setPaused(false)
        publish()
    }

    /// Stops and closes the files. Safe to call when nothing is recording.
    @discardableResult
    public func stop() async -> RecordingResult {
        attempt += 1
        let result = finishTracks()
        phase = .idle
        publish()
        return result
    }

    // MARK: Starting

    private func prepare(_ folder: URL) throws {
        do {
            try FileManager.default.createDirectory(
                at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
            // Deleting a recording should leave no copy in a backup either.
            var folder = folder
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try? folder.setResourceValues(values)
            let names = try FileManager.default.contentsOfDirectory(atPath: folder.path)
            guard !names.contains(where: { PieceName(fileName: $0) != nil }) else {
                throw CaptureError("There's already a recording in this folder.")
            }
        } catch {
            throw RecorderError.folder(error.localizedDescription)
        }
    }

    private func startTracks(folder: URL, captureCallAudio: Bool, attempt mine: Int) async throws {
        var refusal: Error?
        do {
            if try await !environment.askForMicrophone() { refusal = RecorderError.microphoneRefused }
        } catch {
            refusal = error
        }
        guard attempt == mine else { throw CancellationError() }
        if let refusal, !captureCallAudio { throw refusal }
        microphoneProblem = refusal?.localizedDescription

        clock.start()
        // Keeps the Mac from sleeping, and the app from being slowed down, during a call.
        activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled], reason: "Recording a meeting"
        )

        var microphoneOutcome: TrackStatus.State = .off
        if refusal == nil {
            let track = makeTrack(.microphone, environment.microphone(), folder)
            microphone = track
            track.start()
            microphoneOutcome = await track.outcome(within: environment.microphoneTimeout)
            guard attempt == mine else { throw CancellationError() }
        }

        // The microphone comes first: once it runs, this app is known to the audio system, and the
        // tap can leave its sounds out.
        if captureCallAudio {
            let track = makeTrack(.call, environment.call(), folder)
            call = track
            track.start()
            if microphoneOutcome != .recording {
                let outcome = await track.outcome(within: environment.callTimeout)
                guard attempt == mine else { throw CancellationError() }
                if case .unavailable(let reason) = outcome, try await !startsAfterAll(attempt: mine) {
                    throw refusal ?? RecorderError.nothingToRecord(reason)
                }
            }
        } else if case .unavailable(let reason) = microphoneOutcome, try await !startsAfterAll(attempt: mine) {
            throw RecorderError.nothingToRecord(reason)
        }

        phase = .recording
        publish()
        startStatusUpdates()
    }

    /// The sources keep trying by themselves, so this only waits for one of them to get through.
    private func startsAfterAll(attempt mine: Int) async throws -> Bool {
        let end = environment.now() + environment.secondChance
        while environment.now() < end {
            try await Task.sleep(nanoseconds: 50_000_000)
            guard attempt == mine else { throw CancellationError() }
            if [microphone, call].contains(where: { $0?.snapshot().status.state == .recording }) { return true }
        }
        return false
    }

    private func makeTrack(_ track: RecordingTrack, _ source: AudioSource, _ folder: URL) -> TrackRecorder {
        TrackRecorder(
            track: track, source: source, folder: folder, clock: clock, pieceLength: environment.pieceLength
        )
    }

    private func finishTracks() -> RecordingResult {
        statusTask?.cancel()
        statusTask = nil
        let result = RecordingResult(
            micPieces: microphone?.finish() ?? [],
            callPieces: call?.finish() ?? [],
            duration: clock.elapsed
        )
        clock.pause()
        microphone = nil
        call = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        return result
    }

    // MARK: Status

    private func startStatusUpdates() {
        let pause = UInt64(environment.statusInterval * 1_000_000_000)
        statusTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: pause)
                guard !Task.isCancelled, let self else { return }
                await publish()
            }
        }
    }

    private func publish() {
        guard !listeners.isEmpty else { return }
        let status = status()
        for listener in listeners.values { listener.yield(status) }
    }

    private func removeListener(_ id: UUID) { listeners[id] = nil }

    private func status() -> RecorderStatus {
        let isOn = phase == .recording || phase == .paused
        var status = RecorderStatus(phase: phase, elapsed: phase == .idle ? 0 : clock.elapsed)
        if let microphone {
            let snapshot = microphone.snapshot()
            status.microphone = snapshot.status
            if snapshot.isSilent, isOn { status.silentTracks.insert(.microphone) }
        } else if phase != .idle, let microphoneProblem {
            status.microphone.state = .unavailable(microphoneProblem)
        }
        if let call {
            let snapshot = call.snapshot()
            status.call = snapshot.status
            if snapshot.isSilent, isOn { status.silentTracks.insert(.call) }
        }
        return status
    }
}
