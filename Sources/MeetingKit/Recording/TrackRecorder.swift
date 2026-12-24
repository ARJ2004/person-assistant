import Foundation

/// Takes one source's audio, converts it, meters it and writes it down.
final class TrackRecorder: @unchecked Sendable {
    struct Snapshot {
        var status: TrackStatus
        var isSilent: Bool
    }

    let track: RecordingTrack
    private let source: AudioSource
    private let clock: RecordingClock
    private let queue: DispatchQueue
    // Only touched on the queue.
    private let writer: PieceWriter
    private var resampler: Resampler?
    private var rateMeter = RateMeter()
    private var silence: SilenceMonitor
    private var state: TrackStatus.State = .starting
    private var isTaking = true
    private var firstOutcome: TrackStatus.State?
    private var waiting: [CheckedContinuation<TrackStatus.State, Never>] = []
    private var retrySavingAt: TimeInterval = 0

    init(track: RecordingTrack, source: AudioSource, folder: URL, clock: RecordingClock, pieceLength: TimeInterval) {
        self.track = track
        self.source = source
        self.clock = clock
        queue = DispatchQueue(label: "MeetingKit.track.\(track.rawValue)", qos: .userInitiated)
        writer = PieceWriter(folder: folder, track: track, pieceLength: pieceLength)
        silence = SilenceMonitor(startingAt: clock.elapsed)
    }

    func start() {
        source.start { [weak self] event in
            guard let self else { return }
            // Taken before the hop to the queue, so a busy moment doesn't move the audio in time.
            let time = clock.elapsed
            queue.async { self.handle(event, at: time) }
        }
    }

    /// The first thing that happened: recording, or the reason it isn't.
    func outcome(within seconds: TimeInterval) async -> TrackStatus.State {
        queue.asyncAfter(deadline: .now() + seconds) { [weak self] in
            self?.settle(.unavailable("The sound didn't start in time."))
        }
        return await withCheckedContinuation { continuation in
            queue.async {
                if let outcome = self.firstOutcome {
                    continuation.resume(returning: outcome)
                } else {
                    self.waiting.append(continuation)
                }
            }
        }
    }

    func snapshot() -> Snapshot {
        queue.sync {
            let now = clock.elapsed
            let isSilent = state == .recording && isTaking && silence.isSilent(at: now)
            return Snapshot(
                status: TrackStatus(
                    state: state,
                    level: isTaking ? silence.takeLevel() : 0,
                    hasHeardSound: silence.hasHeardSound,
                    quietFor: silence.quiet(at: now)
                ),
                isSilent: isSilent
            )
        }
    }

    func setPaused(_ paused: Bool) {
        queue.sync {
            isTaking = !paused
            if paused {
                writer.closePiece()
                resampler = nil
                rateMeter.interrupt()
            }
        }
    }

    /// Stops the device, writes the last samples and gives the finished pieces.
    func finish() -> [RecordingPiece] {
        source.stop()
        return queue.sync {
            if let rest = try? resampler?.finish(), isTaking, !rest.isEmpty {
                try? writer.append(rest, endingAt: clock.elapsed)
            }
            resampler = nil
            writer.closePiece()
            settle(.unavailable("The recording was stopped."))
            return writer.pieces
        }
    }

    private func handle(_ event: AudioSourceEvent, at time: TimeInterval) {
        switch event {
        case .started:
            state = .recording
            rateMeter.interrupt()
            settle(.recording)
        case .lost(let reason):
            state = .unavailable(reason)
            resampler = nil
            settle(state)
        case .audio(let chunk):
            guard isTaking else { return }
            silence.add(peak: Loudness.peak(chunk.samples), at: time)
            save(chunk, at: time)
        }
    }

    private func save(_ chunk: AudioChunk, at time: TimeInterval) {
        guard time >= retrySavingAt else { return }
        do {
            let rate = rateMeter.rate(claimed: chunk.sampleRate, frames: chunk.samples.count, at: time)
            if resampler?.inputRate != rate { resampler = try Resampler(inputRate: rate) }
            let samples = try resampler?.process(chunk.samples) ?? []
            try writer.append(samples, endingAt: time)
            if case .unavailable = state { state = .recording }
        } catch {
            // Usually a full disk. Trying again now and then lets it recover once there's room.
            state = .unavailable("The recording can't be saved. \(error.localizedDescription)")
            resampler = nil
            retrySavingAt = time + 5
        }
    }

    private func settle(_ outcome: TrackStatus.State) {
        guard firstOutcome == nil else { return }
        firstOutcome = outcome
        waiting.forEach { $0.resume(returning: outcome) }
        waiting = []
    }
}
