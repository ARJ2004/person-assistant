import Foundation

/// What the recording panel shows, sent several times a second.
public struct RecorderStatus: Sendable, Equatable {
    public enum Phase: String, Sendable {
        case idle, starting, recording, paused
    }

    public var phase: Phase
    /// Seconds recorded, not counting pauses.
    public var elapsed: TimeInterval
    public var microphone: TrackStatus
    public var call: TrackStatus
    /// Tracks that are recording but have had no sound for a few seconds.
    public var silentTracks: Set<RecordingTrack>

    public init(
        phase: Phase = .idle,
        elapsed: TimeInterval = 0,
        microphone: TrackStatus = TrackStatus(),
        call: TrackStatus = TrackStatus(),
        silentTracks: Set<RecordingTrack> = []
    ) {
        self.phase = phase
        self.elapsed = elapsed
        self.microphone = microphone
        self.call = call
        self.silentTracks = silentTracks
    }
}

public struct TrackStatus: Sendable, Equatable {
    public enum State: Sendable, Equatable {
        /// This track isn't part of the recording.
        case off
        case starting
        case recording
        /// Not recording now, with the reason in words for the user. It may come back by itself.
        case unavailable(String)
    }

    public var state: State
    /// Loudness for a meter, from 0 to 1.
    public var level: Float
    /// False until this track has had any sound at all. For the call track, that usually means the
    /// system audio permission is off, since macOS gives silence and no error.
    public var hasHeardSound: Bool
    /// Seconds of recording since the last sound, or since the start when there was none.
    public var quietFor: TimeInterval

    public init(state: State = .off, level: Float = 0, hasHeardSound: Bool = false, quietFor: TimeInterval = 0) {
        self.state = state
        self.level = level
        self.hasHeardSound = hasHeardSound
        self.quietFor = quietFor
    }
}

public enum RecorderError: LocalizedError, Equatable {
    case alreadyRecording
    case microphoneRefused
    case missingUsageText(String)
    case folder(String)
    case nothingToRecord(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyRecording:
            "A recording is already on."
        case .microphoneRefused:
            "The app isn't allowed to use the microphone. Turn it on in System Settings, under Privacy & Security, Microphone."
        case .missingUsageText(let key):
            "This copy of the app was built without \(key), so macOS doesn't let it record."
        case .folder(let reason):
            "The recording can't be saved. \(reason)"
        case .nothingToRecord(let reason):
            "Recording couldn't start. \(reason)"
        }
    }
}
