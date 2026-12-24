import Foundation

/// Decides when a track has been silent for too long, and works out its meter level.
struct SilenceMonitor {
    /// Seconds of silence before the user is told.
    static let patience: TimeInterval = 6
    /// Quieter than this counts as silence. The hiss of a working microphone in a quiet room is
    /// louder; a muted one, or a tap without permission, gives plain zeros.
    static let floor: Float = -72

    private(set) var hasHeardSound = false
    private var lastSound: TimeInterval
    private var loudest: Float = 0

    init(startingAt time: TimeInterval) { lastSound = time }

    mutating func add(peak: Float, at time: TimeInterval) {
        loudest = max(loudest, peak)
        if Loudness.decibels(peak) > Self.floor {
            hasHeardSound = true
            lastSound = max(lastSound, time)
        }
    }

    /// Also true when no audio arrives at all, since that is measured against the clock.
    func isSilent(at time: TimeInterval) -> Bool { quiet(at: time) >= Self.patience }

    func quiet(at time: TimeInterval) -> TimeInterval { max(0, time - lastSound) }

    /// The loudest moment since the last call, from 0 to 1 over the top 60 decibels.
    mutating func takeLevel() -> Float {
        defer { loudest = 0 }
        return min(1, max(0, (Loudness.decibels(loudest) + 60) / 60))
    }
}
