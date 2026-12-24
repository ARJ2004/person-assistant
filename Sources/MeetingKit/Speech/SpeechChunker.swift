import Foundation

/// A stretch of audio with speech in it, short enough for the model.
struct SpeechChunk: Equatable {
    let start: TimeInterval
    let samples: [Float]

    var duration: TimeInterval { Double(samples.count) / SpeechAudio.sampleRate }
    var end: TimeInterval { start + duration }
}

/// Cuts a track into stretches of speech and leaves the silence out.
///
/// Whisper invents words when it is given silence, and it takes as long over silence as over speech,
/// so most of a listener's track is skipped here. Audio is fed in blocks: only the stretch being
/// built is held in memory.
struct SpeechChunker {
    struct Settings {
        var longestChunk: TimeInterval = 28
        /// Speech with less silence than this in between stays together. `LanguageRuns` joins what belongs together
        /// over longer pauses.
        var pause: TimeInterval = 0.5
        var padding: TimeInterval = 0.25
        /// Less speech than this in a whole stretch is a click or a cough.
        var shortestSpeech: TimeInterval = 0.15
        /// A pause of at least this may be the end of a sentence.
        var shortestSentenceBreak: TimeInterval = 0.2
        /// Never treat anything quieter than this as speech.
        var floor: Float = -58
        /// How far speech has to stand out from the room, in decibels.
        var margin: Float = 7
    }

    private static let frameLength = 480
    private static let frameTime = Double(frameLength) / SpeechAudio.sampleRate

    private struct Frame {
        let loudness: Float
        let isSpeech: Bool
    }

    private let settings: Settings
    private var leftover: [Float] = []
    /// Samples and frames of the stretch being built, or the last bit of silence before one.
    private var held: [Float] = []
    private var frames: [Frame] = []
    private var heldStart: TimeInterval = 0
    private var isInSpeech = false
    private var quietFrames = 0
    private var position: TimeInterval = 0
    private var room = RoomLoudness()

    init(settings: Settings = Settings()) { self.settings = settings }

    /// Adds audio that starts at a time in the recording. A jump in time ends the stretch before it.
    mutating func add(_ samples: [Float], at start: TimeInterval) -> [SpeechChunk] {
        var chunks: [SpeechChunk] = []
        let expected = position + Double(leftover.count) / SpeechAudio.sampleRate
        if abs(start - expected) > 0.05 {
            chunks = finish()
            position = start
            heldStart = start
        }
        leftover += samples
        var offset = 0
        while leftover.count - offset >= Self.frameLength {
            let frame = leftover[offset..<(offset + Self.frameLength)]
            offset += Self.frameLength
            if let chunk = take(frame) { chunks.append(chunk) }
        }
        leftover.removeFirst(offset)
        return chunks
    }

    mutating func finish() -> [SpeechChunk] {
        var chunks: [SpeechChunk] = []
        if !leftover.isEmpty {
            let last = leftover + [Float](repeating: 0, count: Self.frameLength - leftover.count)
            leftover = []
            if let chunk = take(last[...]) { chunks.append(chunk) }
        }
        if isInSpeech, let chunk = close(at: frames.count) { chunks.append(chunk) }
        held = []
        frames = []
        heldStart = position
        isInSpeech = false
        quietFrames = 0
        return chunks
    }

    private mutating func take(_ samples: ArraySlice<Float>) -> SpeechChunk? {
        let loudness = Loudness.decibels(Loudness.rms(samples))
        room.add(loudness)
        let isSpeech = loudness > max(settings.floor, room.quiet + settings.margin)
        if held.isEmpty { heldStart = position }
        held += samples
        frames.append(Frame(loudness: loudness, isSpeech: isSpeech))
        position += Self.frameTime

        guard isInSpeech else {
            if isSpeech {
                isInSpeech = true
                quietFrames = 0
            } else {
                trimStart(keeping: frameCount(settings.padding))
            }
            return nil
        }
        quietFrames = isSpeech ? 0 : quietFrames + 1
        if quietFrames >= frameCount(settings.pause) {
            defer {
                isInSpeech = false
                quietFrames = 0
                trimStart(keeping: frameCount(settings.padding))
            }
            return close(at: frames.count)
        }
        if frames.count >= frameCount(settings.longestChunk) { return splitAtBestPoint() }
        return nil
    }

    private func frameCount(_ time: TimeInterval) -> Int { max(1, Int((time / Self.frameTime).rounded())) }

    private mutating func trimStart(keeping count: Int) {
        let extra = frames.count - count
        // Trimming in batches keeps long silence cheap.
        guard extra >= 32 else { return }
        frames.removeFirst(extra)
        held.removeFirst(extra * Self.frameLength)
        heldStart += Double(extra) * Self.frameTime
    }

    /// Makes a chunk of the frames before `end`, without the silence around the speech.
    private func close(at end: Int) -> SpeechChunk? {
        let part = frames[0..<end]
        guard let first = part.firstIndex(where: \.isSpeech), let last = part.lastIndex(where: \.isSpeech) else {
            return nil
        }
        let spoken = part.reduce(0) { $0 + ($1.isSpeech ? 1 : 0) }
        guard Double(spoken) * Self.frameTime >= settings.shortestSpeech else { return nil }
        let padding = frameCount(settings.padding)
        let from = max(0, first - padding)
        let to = min(end, last + 1 + padding)
        return SpeechChunk(
            start: heldStart + Double(from) * Self.frameTime,
            samples: Array(held[(from * Self.frameLength)..<(to * Self.frameLength)])
        )
    }

    /// Someone has talked for a long time: cut where it hurts least, in the second half. The longest pause is
    /// most likely the end of a sentence. The quietest moment alone may be inside a word.
    private mutating func splitAtBestPoint() -> SpeechChunk? {
        let half = frames.count / 2
        var longest = 0..<0, start: Int?
        for index in half...frames.count {
            if index < frames.count, !frames[index].isSpeech {
                start = start ?? index
            } else if let first = start {
                if index - first > longest.count { longest = first..<index }
                start = nil
            }
        }
        let quietest = (frames.count * 2 / 3..<frames.count).min { frames[$0].loudness < frames[$1].loudness } ?? half
        let cut = Double(longest.count) * Self.frameTime >= settings.shortestSentenceBreak
            ? (longest.lowerBound + longest.upperBound) / 2 : quietest
        let chunk = close(at: cut)
        frames.removeFirst(cut)
        held.removeFirst(cut * Self.frameLength)
        heldStart += Double(cut) * Self.frameTime
        return chunk
    }
}

/// How loud the room is when nobody talks: the quiet end of the last half minute.
private struct RoomLoudness {
    private static let memory = 1_000
    private var recent: [Float] = []
    private var next = 0
    private var sinceUpdate = 0
    private(set) var quiet: Float = -120

    mutating func add(_ loudness: Float) {
        if recent.count < Self.memory {
            recent.append(loudness)
        } else {
            recent[next] = loudness
            next = (next + 1) % Self.memory
        }
        sinceUpdate += 1
        guard sinceUpdate >= 33 else { return }
        sinceUpdate = 0
        let sorted = recent.sorted()
        // Someone who talks without a break shouldn't raise the bar for themselves.
        quiet = min(sorted[sorted.count / 10], -45)
    }
}
