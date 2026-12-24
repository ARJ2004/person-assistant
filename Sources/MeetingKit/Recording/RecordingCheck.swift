import Foundation

/// What a short try of a recording found on each track, judged by the files it left.
public struct RecordingCheck: Sendable, Equatable {
    public enum Finding: Sendable, Equatable {
        case heard
        /// There was something, but too quiet for speech to be understood.
        case faint
        /// The track was recorded, and holds only silence.
        case silent
        case unavailable(String)
    }

    public var microphone: Finding
    public var call: Finding

    public init(microphone: Finding, call: Finding) {
        self.microphone = microphone
        self.call = call
    }

    /// - Parameter status: the last one before the stop, which knows why a track wasn't recorded.
    public init(of result: RecordingResult, status: RecorderStatus) {
        microphone = Self.judge(result.micPieces, status.microphone)
        call = Self.judge(result.callPieces, status.call)
    }

    private static func judge(_ pieces: [RecordingPiece], _ status: TrackStatus) -> Finding {
        if case .unavailable(let reason) = status.state { return .unavailable(reason) }
        guard !pieces.isEmpty else {
            return .unavailable("Nothing arrived from it. If macOS is asking for permission, answer that first.")
        }
        var peak: Float = 0
        for piece in pieces {
            do { try AudioReader.read(piece) { peak = max(peak, Loudness.peak($0)) } } catch {
                return .unavailable("What was recorded can't be read back. \(error.localizedDescription)")
            }
        }
        let loudness = Loudness.decibels(peak)
        return loudness < -70 ? .silent : loudness < -46 ? .faint : .heard
    }
}
