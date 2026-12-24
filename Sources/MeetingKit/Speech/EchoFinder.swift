import Foundation

/// How loud a track is over time, in steps of 20 milliseconds. Two hours take 1.4 MB.
struct LoudnessTrace {
    static let step: TimeInterval = 0.02
    private static let stepFrames = Int(step * SpeechAudio.sampleRate)
    private var energy: [Float] = []

    /// Adds 16 kHz samples that start at a time in the recording. Where nothing was added it's silent.
    mutating func add(_ samples: [Float], at start: TimeInterval) {
        guard !samples.isEmpty else { return }
        let first = max(0, Int((start * SpeechAudio.sampleRate).rounded()))
        let needed = (first + samples.count - 1) / Self.stepFrames + 1
        if needed > energy.count { energy.append(contentsOf: repeatElement(0, count: needed - energy.count)) }
        for (index, sample) in samples.enumerated() { energy[(first + index) / Self.stepFrames] += sample * sample }
    }

    var count: Int { energy.count }
    func loudness(_ index: Int) -> Float {
        energy.indices.contains(index) ? (energy[index] / Float(Self.stepFrames)).squareRoot() : 0
    }
}

/// Without headphones, the microphone also records the call from the Mac's speakers. The words that
/// come out of that are often a little different, but the sound gets loud and quiet at the same
/// moments as the call does, a fraction of a second later. Two people talking never do that for long.
struct EchoFinder {
    var microphone = LoudnessTrace()
    var call = LoudnessTrace()

    /// Speakers and the microphone together can be half a second late, over Bluetooth most of all.
    private static let delays = -5...30
    private static let shortest = 25
    /// Quieter than -50 dB on the call, there is nothing to echo.
    private static let quietest: Float = 0.003

    /// From -1 to 1, how closely the microphone follows the call. Nil when there's too little to tell.
    func likeness(from start: TimeInterval, to end: TimeInterval) -> Double? {
        let first = max(0, Int(start / LoudnessTrace.step))
        let last = min(microphone.count, Int(end / LoudnessTrace.step))
        guard last - first >= Self.shortest else { return nil }
        // Square roots keep one loud word from deciding everything.
        let own = (first..<last).map { Double(microphone.loudness($0).squareRoot()) }
        var best: Double?
        for delay in Self.delays {
            let other = (first..<last).map { call.loudness($0 - delay) }
            guard (other.max() ?? 0) >= Self.quietest,
                  let found = Self.correlation(own, other.map { Double($0.squareRoot()) }) else { continue }
            best = max(best ?? -1, found)
        }
        return best
    }

    private static func correlation(_ left: [Double], _ right: [Double]) -> Double? {
        let count = Double(left.count)
        let leftMean = left.reduce(0, +) / count, rightMean = right.reduce(0, +) / count
        var both = 0.0, leftSpread = 0.0, rightSpread = 0.0
        for (a, b) in zip(left, right) {
            both += (a - leftMean) * (b - rightMean)
            leftSpread += (a - leftMean) * (a - leftMean)
            rightSpread += (b - rightMean) * (b - rightMean)
        }
        guard leftSpread > 1e-9, rightSpread > 1e-9 else { return nil }
        return both / (leftSpread * rightSpread).squareRoot()
    }
}
