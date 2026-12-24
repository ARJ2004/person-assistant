import Foundation

public enum TranscriptionError: LocalizedError, Equatable {
    case busy
    case nothingRecorded
    case modelBroken(String)

    public var errorDescription: String? {
        switch self {
        case .busy:
            "Another recording is being turned into text. This one has to wait for it."
        case .nothingRecorded:
            "This recording has no audio."
        case .modelBroken(let name):
            "The speech model \"\(name)\" couldn't be loaded. Delete it in settings and download it again."
        }
    }
}

public struct TranscriptionOptions: Sendable, Equatable {
    /// Languages people speak in the recording, as codes such as "hi" and "en". A model that detects
    /// languages only chooses between these. Empty means any language.
    public var languages: [String]
    /// Labels each caller, when the speaker model is downloaded.
    public var separatesSpeakers: Bool
    /// Names and words that may be said, the most useful first.
    public var words: [String]

    public init(languages: [String] = ["en", "hi"], separatesSpeakers: Bool = true, words: [String] = []) {
        self.languages = languages
        self.separatesSpeakers = separatesSpeakers
        self.words = words
    }
}

/// Turns recordings and voice notes into text on this Mac. One job at a time.
public actor Transcriber {
    private let store: SpeechModelStore
    private let makeEngine: @Sendable (SpeechModel, URL) async throws -> SpeechEngine
    private let makeSeparator: @Sendable (URL) async throws -> SpeakerSeparator
    private var loaded: (model: SpeechModel, engine: SpeechEngine)?
    private var isBusy = false
    /// The whole track has to be in memory to tell speakers apart. Four hours take about 920 MB.
    private static let longestSeparation: TimeInterval = 4 * 3_600
    private static let smallMac: UInt64 = 12 * 1_024 * 1_024 * 1_024

    public init(store: SpeechModelStore) {
        self.init(
            store: store,
            makeEngine: { try await WhisperEngine(model: $0, folder: $1) },
            makeSeparator: { try await PyannoteSeparator(folder: $0) }
        )
    }

    init(
        store: SpeechModelStore,
        makeEngine: @escaping @Sendable (SpeechModel, URL) async throws -> SpeechEngine,
        makeSeparator: @escaping @Sendable (URL) async throws -> SpeakerSeparator
    ) {
        self.store = store
        self.makeEngine = makeEngine
        self.makeSeparator = makeSeparator
    }

    /// Transcribes both tracks of a recording and puts them in order. Cancel the task to stop.
    public func transcribe(
        _ recording: RecordingResult,
        model: SpeechModel,
        options: TranscriptionOptions = TranscriptionOptions(),
        progress: @escaping @Sendable (SpeechProgress) -> Void = { _ in }
    ) async throws -> [SpokenSegment] {
        guard !recording.isEmpty else { throw TranscriptionError.nothingRecorded }
        return try await job {
            let length = (recording.micPieces + recording.callPieces).reduce(0) { $0 + $1.duration }
            var meter = Meter(total: length, report: progress)
            let engine = try await engine(for: model, progress: progress)
            var echo = EchoFinder()
            let microphone = try await segments(
                of: recording.micPieces, track: .microphone, speaker: TranscriptMerger.you,
                engine: engine, options: options, meter: &meter, trace: &echo.microphone
            )
            var call = try await segments(
                of: recording.callPieces, track: .call, speaker: TranscriptMerger.caller,
                engine: engine, options: options, meter: &meter, trace: &echo.call
            )
            if options.separatesSpeakers {
                progress(SpeechProgress(stage: .separatingSpeakers, fraction: 0.95))
                call = try await labelled(call, pieces: recording.callPieces)
            }
            progress(SpeechProgress(stage: .separatingSpeakers, fraction: 1))
            return TranscriptMerger.merge(microphone: microphone, call: call) { echo.likeness(from: $0.start, to: $0.end) }
        }
    }

    /// Transcribes one audio file, such as a voice note: m4a, mp3, wav, aac, opus or ogg.
    public func transcribe(
        file: URL,
        speaker: String = "Speaker",
        model: SpeechModel,
        options: TranscriptionOptions = TranscriptionOptions(separatesSpeakers: false),
        progress: @escaping @Sendable (SpeechProgress) -> Void = { _ in }
    ) async throws -> [SpokenSegment] {
        try await job {
            // Reads the file before the model is loaded, so a bad file fails at once.
            let piece = RecordingPiece(url: file, startOffset: 0, duration: try AudioReader.duration(of: file))
            var meter = Meter(total: piece.duration, report: progress)
            let engine = try await engine(for: model, progress: progress)
            var unused = LoudnessTrace()
            var found = try await segments(
                of: [piece], track: .call, speaker: speaker, engine: engine, options: options, meter: &meter, trace: &unused
            )
            if options.separatesSpeakers { found = try await labelled(found, pieces: [piece]) }
            progress(SpeechProgress(stage: .transcribing, fraction: 1))
            return found
        }
    }

    /// Frees the memory of the loaded model. The next job loads it again.
    public func unload() async {
        guard !isBusy, let engine = loaded?.engine else { return }
        loaded = nil
        await engine.unload()
    }

    // MARK: Steps

    private func job<Result>(_ body: () async throws -> Result) async throws -> Result {
        guard !isBusy else { throw TranscriptionError.busy }
        isBusy = true
        defer { isBusy = false }
        return try await body()
    }

    private func engine(
        for model: SpeechModel,
        progress: @Sendable (SpeechProgress) -> Void
    ) async throws -> SpeechEngine {
        if let loaded, loaded.model == model { return loaded.engine }
        guard store.isInstalled(model) else { throw ModelStoreError.notInstalled(model.name) }
        progress(SpeechProgress(stage: .preparingModel, fraction: 0))
        if let old = loaded?.engine {
            // Two large models at once don't fit on a small Mac.
            loaded = nil
            await old.unload()
        }
        let engine: SpeechEngine
        do {
            engine = try await makeEngine(model, store.location(of: model))
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw TranscriptionError.modelBroken(model.name)
        }
        loaded = (model, engine)
        return engine
    }

    private func segments(
        of pieces: [RecordingPiece],
        track: RecordingTrack,
        speaker: String,
        engine: SpeechEngine,
        options: TranscriptionOptions,
        meter: inout Meter,
        trace: inout LoudnessTrace
    ) async throws -> [SpokenSegment] {
        var chunker = SpeechChunker()
        var raw: [RawSegment] = []
        for piece in pieces.sorted(by: { $0.startOffset < $1.startOffset }) {
            var position = piece.startOffset
            var chunks: [SpeechChunk] = []
            // A long voice note is one piece, so its speech is collected here and its silence is not.
            try AudioReader.read(piece) { samples in
                try Task.checkCancellation()
                chunks += chunker.add(samples, at: position)
                trace.add(samples, at: position)
                position += Double(samples.count) / SpeechAudio.sampleRate
            }
            for chunk in chunks {
                raw += try await transcribe(chunk, engine: engine, options: options)
                meter.reach(chunk.start - piece.startOffset, in: piece)
            }
            meter.finish(piece)
        }
        for chunk in chunker.finish() { raw += try await transcribe(chunk, engine: engine, options: options) }
        return HallucinationFilter.clean(raw).map {
            SpokenSegment(start: $0.start, end: $0.end, text: $0.text, track: track, speaker: speaker)
        }
    }

    private func transcribe(
        _ chunk: SpeechChunk,
        engine: SpeechEngine,
        options: TranscriptionOptions
    ) async throws -> [RawSegment] {
        try Task.checkCancellation()
        return try await engine.transcribe(chunk.samples, languages: options.languages).map {
            var segment = $0
            segment.start += chunk.start
            segment.end += chunk.start
            return segment
        }
    }

    /// Labels are a help, not a must: if the speakers can't be told apart, the text stands as it is.
    private func labelled(_ segments: [SpokenSegment], pieces: [RecordingPiece]) async throws -> [SpokenSegment] {
        guard segments.count > 1, store.isInstalled(.speakers) else { return segments }
        do {
            let length = pieces.map(\.end).max() ?? 0
            guard length <= Self.longestSeparation else { return segments }
            if ProcessInfo.processInfo.physicalMemory < Self.smallMac, length > 1_200, let engine = loaded?.engine {
                // The speech model and an hour of sound at once push a small Mac into swapping.
                loaded = nil
                await engine.unload()
            }
            let separator = try await makeSeparator(store.location(of: .speakers))
            let turns = try await separator.turns(in: try wholeTrack(pieces))
            return TranscriptMerger.label(segments, with: turns)
        } catch {
            try Task.checkCancellation()
            return segments
        }
    }

    /// The track as one block, with silence where a piece is missing. An hour takes about 230 MB.
    private func wholeTrack(_ pieces: [RecordingPiece]) throws -> [Float] {
        var samples: [Float] = []
        // Growing step by step would hold the track twice for a moment.
        samples.reserveCapacity(Int((pieces.map(\.end).max() ?? 0) * SpeechAudio.sampleRate) + 16_000)
        for piece in pieces.sorted(by: { $0.startOffset < $1.startOffset }) {
            let start = Int(piece.startOffset * SpeechAudio.sampleRate)
            if start > samples.count {
                samples.append(contentsOf: repeatElement(0, count: start - samples.count))
            }
            try AudioReader.read(piece) { samples.append(contentsOf: $0) }
        }
        return samples
    }
}

private struct Meter {
    let total: TimeInterval
    let report: @Sendable (SpeechProgress) -> Void
    private var finished: TimeInterval = 0

    init(total: TimeInterval, report: @escaping @Sendable (SpeechProgress) -> Void) {
        self.total = total
        self.report = report
    }

    func reach(_ time: TimeInterval, in piece: RecordingPiece) {
        send(finished + min(max(0, time), piece.duration))
    }

    mutating func finish(_ piece: RecordingPiece) {
        finished += piece.duration
        send(finished)
    }

    private func send(_ done: TimeInterval) {
        guard total > 0 else { return }
        // The last part of the bar is kept for telling speakers apart.
        report(SpeechProgress(stage: .transcribing, fraction: min(0.95, done / total * 0.95)))
    }
}
