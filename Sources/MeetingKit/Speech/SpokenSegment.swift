import Foundation

/// One stretch of speech as text.
public struct SpokenSegment: Codable, Sendable, Equatable {
    /// Seconds from the start of the recording.
    public var start: TimeInterval
    public var end: TimeInterval
    public var text: String
    public var track: RecordingTrack
    /// "You", "Caller", "Caller 1" and so on. The user can rename them.
    public var speaker: String
    /// What the other model heard here, when two were used and they don't agree. Helps to correct the text.
    public var otherText: String?

    public init(
        start: TimeInterval, end: TimeInterval, text: String, track: RecordingTrack, speaker: String, otherText: String? = nil
    ) {
        self.start = start
        self.end = end
        self.text = text
        self.track = track
        self.speaker = speaker
        self.otherText = otherText
    }
}

public struct SpeechProgress: Sendable, Equatable {
    public enum Stage: Sendable, Equatable {
        /// The first time a model is used, macOS fits it to this Mac. That can take a few minutes.
        case preparingModel
        case transcribing
        case separatingSpeakers
    }

    public let stage: Stage
    /// From 0 to 1 over the whole job.
    public let fraction: Double
    /// Which model is at work, when two listen one after the other, and how many there are.
    public internal(set) var pass = 1
    public internal(set) var passes = 1

    public init(stage: Stage, fraction: Double, pass: Int = 1, passes: Int = 1) {
        self.stage = stage
        self.fraction = fraction
        self.pass = pass
        self.passes = passes
    }
}

/// What the engine says about a stretch of speech, before anything is thrown out.
struct RawSegment: Equatable, Sendable {
    var start: TimeInterval
    var end: TimeInterval
    var text: String
    /// How sure the model is that nobody spoke, from 0 to 1.
    var noSpeech: Float
    /// Average log probability of the words. Closer to zero is surer.
    var confidence: Float
    /// High for text that repeats itself.
    var compression: Float
    /// Loudness of the audio it came from, in decibels below full scale.
    var loudness: Float
    /// What the model that wasn't chosen heard at the same time.
    var otherText: String?
}

/// The language of a stretch, chosen from a few.
struct LanguageGuess: Equatable, Sendable {
    let code: String
    /// How sure the model is that it's this one and not another of the few, from 0 to 1.
    let probability: Double
}

/// Turns one stretch of at most 30 seconds of 16 kHz audio into text.
protocol SpeechEngine: Sendable {
    func language(of samples: [Float], among languages: [String]) async throws -> LanguageGuess
    /// - Parameter words: names and terms that may come up, the most useful first.
    func transcribe(_ samples: [Float], languages: [String], words: [String]) async throws -> [RawSegment]
    func unload() async
}

/// Finds who speaks when. Kept behind a protocol so another speaker model can take its place.
protocol SpeakerSeparator: Sendable {
    func turns(in samples: [Float]) async throws -> [SpeakerTurn]
}

struct SpeakerTurn: Equatable, Sendable {
    let start: TimeInterval
    let end: TimeInterval
    let speaker: Int
}
