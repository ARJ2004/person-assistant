import Foundation

/// Checks a device's word about its sample rate against the clock.
///
/// When a headset switches between music and calls, macOS can go on naming the old rate for a while.
/// The recording would then play too fast or too slow, and no speech model understands that.
struct RateMeter {
    private static let window: TimeInterval = 2.5
    /// The usual rates lie at least 8% apart, so this tells any two of them from each other.
    private static let tolerance = 0.03
    private static let usual: [Double] = [
        8_000, 12_000, 16_000, 22_050, 24_000, 32_000, 44_100, 48_000, 88_200, 96_000, 176_400, 192_000
    ]

    private var claimed = 0.0
    private var corrected: Double?
    /// Seen in one window. Only the same again in the next one is believed.
    private var suspect: Double?
    private var start: TimeInterval?
    private var frames = 0

    /// Gives the rate to use for a block that ended at a time.
    mutating func rate(claimed: Double, frames count: Int, at time: TimeInterval) -> Double {
        if claimed != self.claimed {
            self = RateMeter()
            self.claimed = claimed
        }
        // The first block only starts the clock: its own sound came before it.
        guard let start else {
            self.start = time
            return corrected ?? claimed
        }
        frames += count
        if time - start >= Self.window {
            judge(Double(frames) / (time - start))
            self.start = time
            frames = 0
        }
        return corrected ?? claimed
    }

    /// The device was opened again or paused, so the time since the last block says nothing.
    mutating func interrupt() {
        start = nil
        frames = 0
        suspect = nil
    }

    private mutating func judge(_ measured: Double) {
        let nearest = ([claimed] + Self.usual).min { abs($0 - measured) < abs($1 - measured) } ?? claimed
        // Anything in between is a hiccup, not a rate.
        guard abs(measured / nearest - 1) <= Self.tolerance, nearest != corrected ?? claimed else {
            suspect = nil
            return
        }
        if suspect == nearest {
            corrected = nearest == claimed ? nil : nearest
            suspect = nil
        } else {
            suspect = nearest
        }
    }
}
