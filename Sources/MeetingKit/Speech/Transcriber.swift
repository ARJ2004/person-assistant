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
    /// Names, products and terms that may come up, the most useful first. They help the model to spell what
    /// it hears. It uses as many as fit.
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
            var tracks = [
                Track(kind: .microphone, speaker: TranscriptMerger.you, pieces: recording.micPieces),
                Track(kind: .call, speaker: TranscriptMerger.caller, pieces: recording.callPieces)
            ]
            let heard = try await listen(to: &tracks, model: model, options: options, progress: progress)
            var call = heard[1]
            if options.separatesSpeakers {
                progress(SpeechProgress(stage: .separatingSpeakers, fraction: SpeechMeter.end))
                call = try await labelled(call, pieces: recording.callPieces)
            }
            progress(SpeechProgress(stage: .separatingSpeakers, fraction: 1))
            let echo = EchoFinder(microphone: tracks[0].loudness, call: tracks[1].loudness)
            return TranscriptMerger.merge(microphone: heard[0], call: call) { echo.likeness(from: $0.start, to: $0.end) }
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
            var tracks = [Track(kind: .call, speaker: speaker, pieces: [piece])]
            var found = try await listen(to: &tracks, model: model, options: options, progress: progress)[0]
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
        for model: SpeechModel, at fraction: Double, progress: @Sendable (SpeechProgress) -> Void
    ) async throws -> SpeechEngine {
        if let loaded, loaded.model == model { return loaded.engine }
        progress(SpeechProgress(stage: .preparingModel, fraction: fraction))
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

    /// Turns the tracks into lines. A model made of two goes over them twice, one model after the other, because
    /// two large ones at once don't fit on a small Mac.
    private func listen(
        to tracks: inout [Track],
        model: SpeechModel,
        options: TranscriptionOptions,
        progress: @escaping @Sendable (SpeechProgress) -> Void
    ) async throws -> [[SpokenSegment]] {
        // While a part is still missing, the other one does it alone.
        let parts = model.parts.filter(store.isInstalled)
        guard let first = parts.first else { throw ModelStoreError.notInstalled(model.name) }
        let second = parts.count > 1 && options.languages.contains(StretchChoice.hindi) ? parts[1] : nil

        let length = tracks.flatMap(\.pieces).reduce(0) { $0 + $1.duration }
        let meter = SpeechMeter(from: 0, to: second == nil ? SpeechMeter.end : SpeechMeter.firstPass, total: length, report: progress)
        let engine = try await engine(for: first, at: 0, progress: progress)
        var heard: [[Stretch]] = [], finished: TimeInterval = 0
        for index in tracks.indices {
            var loudness = LoudnessTrace(), stretches: [Stretch] = []
            try await forEachStretch(
                of: tracks[index], onSound: { loudness.add($0, at: $1) }, onTime: { meter.reach(finished + $0) }
            ) { chunk in
                stretches.append(try await stretch(of: chunk, engine: engine, options: options, isFirstOfTwo: second != nil))
            }
            tracks[index].loudness = loudness
            heard.append(stretches)
            finished += tracks[index].pieces.reduce(0) { $0 + $1.duration }
        }
        if let second { try await listenAgain(to: tracks, with: second, options: options, heard: &heard, progress: progress) }
        return zip(tracks, heard).map { track, stretches in
            HallucinationFilter.clean(stretches.flatMap(\.lines)).map {
                SpokenSegment(
                    start: $0.start, end: $0.end, text: $0.text, track: track.kind, speaker: track.speaker, otherText: $0.otherText
                )
            }
        }
    }

    /// Gives the stretches that aren't clearly English to the second model too.
    private func listenAgain(
        to tracks: [Track],
        with model: SpeechModel,
        options: TranscriptionOptions,
        heard: inout [[Stretch]],
        progress: @escaping @Sendable (SpeechProgress) -> Void
    ) async throws {
        let length = heard.joined().reduce(0) { $0 + ($1.needsSecond ? $1.duration : 0) }
        // A call in English is done here, without the time it takes to load the other model.
        guard length > 0 else { return }
        let meter = SpeechMeter(from: SpeechMeter.firstPass, to: SpeechMeter.end, total: length, report: progress)
        let engine = try await engine(for: model, at: SpeechMeter.firstPass, progress: progress)
        var finished: TimeInterval = 0
        for index in tracks.indices where heard[index].contains(where: \.needsSecond) {
            // Cutting the same sound again gives the same stretches, so none of it has to stay in memory.
            var next = 0
            try await forEachStretch(of: tracks[index]) { chunk in
                defer { next += 1 }
                guard next < heard[index].count, heard[index][next].needsSecond else { return }
                heard[index][next].second = try await lines(of: chunk, engine: engine, languages: options.languages, words: options.words)
                finished += heard[index][next].duration
                meter.reach(finished)
            }
        }
    }

    private func stretch(
        of chunk: SpeechChunk, engine: SpeechEngine, options: TranscriptionOptions, isFirstOfTwo: Bool
    ) async throws -> Stretch {
        let duration = Double(chunk.samples.count) / SpeechAudio.sampleRate
        guard isFirstOfTwo else {
            let lines = try await lines(of: chunk, engine: engine, languages: options.languages, words: options.words)
            return Stretch(duration: duration, guess: nil, first: lines)
        }
        try Task.checkCancellation()
        let guess = try await engine.language(of: chunk.samples, among: options.languages)
        let lines = try await lines(of: chunk, engine: engine, languages: [guess.code], words: options.words)
        return Stretch(duration: duration, guess: guess, first: lines)
    }

    /// What one model hears in a stretch, in the recording's time and without what it made up.
    private func lines(
        of chunk: SpeechChunk, engine: SpeechEngine, languages: [String], words: [String]
    ) async throws -> [RawSegment] {
        try Task.checkCancellation()
        let raw = try await engine.transcribe(chunk.samples, languages: languages, words: words).map {
            var segment = $0
            segment.start += chunk.start
            segment.end += chunk.start
            return segment
        }
        return HallucinationFilter.clean(raw)
    }

    private func forEachStretch(
        of track: Track,
        onSound: (_ samples: [Float], _ start: TimeInterval) -> Void = { _, _ in },
        onTime: (_ secondsDone: TimeInterval) -> Void = { _ in },
        _ body: (SpeechChunk) async throws -> Void
    ) async throws {
        var chunker = SpeechChunker()
        var finished: TimeInterval = 0
        for piece in track.pieces.sorted(by: { $0.startOffset < $1.startOffset }) {
            var position = piece.startOffset
            var chunks: [SpeechChunk] = []
            // A long voice note is one piece, so its speech is collected here and its silence is not.
            try AudioReader.read(piece) { samples in
                try Task.checkCancellation()
                chunks += chunker.add(samples, at: position)
                onSound(samples, position)
                position += Double(samples.count) / SpeechAudio.sampleRate
            }
            for chunk in chunks {
                try await body(chunk)
                onTime(finished + min(max(0, chunk.start - piece.startOffset), piece.duration))
            }
            finished += piece.duration
            onTime(finished)
        }
        for chunk in chunker.finish() { try await body(chunk) }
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

/// One side of a recording.
private struct Track {
    let kind: RecordingTrack
    let speaker: String
    let pieces: [RecordingPiece]
    var loudness = LoudnessTrace()
}
