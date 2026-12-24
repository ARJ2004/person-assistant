import Foundation

/// How far a pass over the recording is, as a part of the whole job.
struct SpeechMeter {
    /// Where turning speech into text ends. The rest of the bar is for telling speakers apart.
    static let end = 0.95
    /// Where the first of two passes ends. The second model is slower, but only hears some of the stretches.
    static let firstPass = 0.5

    let from: Double
    let to: Double
    /// Seconds of sound to go through.
    let total: TimeInterval
    let report: @Sendable (SpeechProgress) -> Void

    func reach(_ done: TimeInterval) {
        guard total > 0 else { return }
        let part = min(max(0, done / total), 1)
        report(SpeechProgress(stage: .transcribing, fraction: from + (to - from) * part))
    }
}
