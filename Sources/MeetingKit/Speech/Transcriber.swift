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
    private let isSmallMac: Bool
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
        makeSeparator: @escaping @Sendable (URL) async throws -> SpeakerSeparator,
        memory: UInt64 = ProcessInfo.processInfo.physicalMemory
    ) {
        self.store = store
        self.makeEngine = makeEngine
        self.makeSeparator = makeSeparator
        isSmallMac = memory < Self.smallMac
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
            if options.separatesSpeakers, store.isInstalled(.speakers) {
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
        for model: SpeechModel, named name: String, at fraction: Double, progress: @Sendable (SpeechProgress) -> Void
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
            throw TranscriptionError.modelBroken(name)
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
        // While a part is still missing, an older model stands in for it or the other part does it alone.
        let parts = store.ready(for: model)
        guard let first = parts.first else { throw ModelStoreError.notInstalled(model.name) }
        let mayBeHindi = options.languages.isEmpty || options.languages.contains(StretchChoice.hindi)
        let second = parts.count > 1 && mayBeHindi ? parts[1] : nil

        // Problems name a model the way settings list it. One that is only half of another isn't listed.
        func shown(_ part: SpeechModel) -> String { model.parts.contains(part) ? model.name : part.name }
        let passes = second == nil ? 1 : 2, firstPass = Self.numbered(1, of: passes, progress)
        let length = tracks.flatMap(\.pieces).reduce(0) { $0 + $1.duration }
        let meter = SpeechMeter(from: 0, to: second == nil ? SpeechMeter.end : SpeechMeter.firstPass, total: length, report: firstPass)
        let engine = try await engine(for: first, named: shown(first), at: 0, progress: firstPass)
        // The model is ready, so say that it listens. The first stretch alone can take a while.
        meter.reach(0)
        // A model with one language, or a call in one, leaves nothing to find out.
        let choosesLanguage = first.language == .detected && options.languages.count != 1
        let onlyLanguage = options.languages.count == 1 ? options.languages.first.map { LanguageGuess(code: $0, probability: 1) } : nil
        // The Hinglish models weren't trained with words to expect.
        let words = first.language == .detected ? options.words : []
        var heard: [Heard] = [], finished: TimeInterval = 0
        for index in tracks.indices {
            var loudness = LoudnessTrace(), found = Heard()
            try await forEachRun(
                in: tracks[index],
                onSound: { loudness.add($0, at: $1) },
                onTime: { meter.reach(finished + $0) },
                language: { piece in
                    let guess = choosesLanguage ? try await engine.language(of: piece.samples, among: options.languages) : onlyLanguage
                    found.guesses.append(guess)
                    return guess
                },
                body: { run in
                    let languages = run.guess.map { [$0.code] } ?? options.languages
                    let lines = try await lines(of: run.chunk, engine: engine, languages: languages, words: words)
                    found.stretches.append(Stretch(duration: run.chunk.duration, guess: second == nil ? nil : run.guess, first: lines))
                }
            )
            tracks[index].loudness = loudness
            heard.append(found)
            finished += tracks[index].pieces.reduce(0) { $0 + $1.duration }
        }
        if let second {
            try await listenAgain(
                to: tracks, with: second, named: shown(second), options: options, heard: &heard, progress: Self.numbered(2, of: passes, progress)
            )
        }
        return zip(tracks, heard).map { track, heard in
            HallucinationFilter.clean(heard.stretches.flatMap(\.lines)).map {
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
        named name: String,
        options: TranscriptionOptions,
        heard: inout [Heard],
        progress: @escaping @Sendable (SpeechProgress) -> Void
    ) async throws {
        let length = heard.flatMap(\.stretches).reduce(0) { $0 + ($1.needsSecond ? $1.duration : 0) }
        // A call in English is done here, without the time it takes to load the other model.
        guard length > 0 else { return }
        let meter = SpeechMeter(from: SpeechMeter.firstPass, to: SpeechMeter.end, total: length, report: progress)
        let engine = try await engine(for: model, named: name, at: SpeechMeter.firstPass, progress: progress)
        meter.reach(0)
        var finished: TimeInterval = 0
        for index in tracks.indices where heard[index].stretches.contains(where: \.needsSecond) {
            // The same sound with the same languages is cut the same way, so none of it has to stay in memory.
            let guesses = heard[index].guesses
            var asked = 0, next = 0
            try await forEachRun(
                in: tracks[index],
                language: { _ in
                    defer { asked += 1 }
                    return guesses.indices.contains(asked) ? guesses[asked] : nil
                },
                body: { run in
                    defer { next += 1 }
                    guard heard[index].stretches.indices.contains(next), heard[index].stretches[next].needsSecond else { return }
                    heard[index].stretches[next].second = try await lines(
                        of: run.chunk, engine: engine, languages: options.languages, words: []
                    )
                    finished += run.chunk.duration
                    meter.reach(finished)
                }
            )
        }
    }

    private static func numbered(
        _ pass: Int, of passes: Int, _ report: @escaping @Sendable (SpeechProgress) -> Void
    ) -> @Sendable (SpeechProgress) -> Void {
        { progress in
            var progress = progress
            progress.pass = pass
            progress.passes = passes
            report(progress)
        }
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

    /// Cuts a track into pieces between pauses, asks for the language of each, and gives what belongs together.
    private func forEachRun(
        in track: Track,
        onSound: (_ samples: [Float], _ start: TimeInterval) -> Void = { _, _ in },
        onTime: (_ secondsDone: TimeInterval) -> Void = { _ in },
        language: (SpeechChunk) async throws -> LanguageGuess?,
        body: (LanguageRuns.Run) async throws -> Void
    ) async throws {
        var chunker = SpeechChunker(), runs = LanguageRuns()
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
                try Task.checkCancellation()
                if let run = runs.add(chunk, runs.takes(chunk) ? nil : try await language(chunk)) { try await body(run) }
                onTime(finished + min(max(0, chunk.start - piece.startOffset), piece.duration))
            }
            finished += piece.duration
            onTime(finished)
        }
        for chunk in chunker.finish() {
            if let run = runs.add(chunk, runs.takes(chunk) ? nil : try await language(chunk)) { try await body(run) }
        }
        if let run = runs.finish() { try await body(run) }
    }

    /// Labels are a help, not a must: if the speakers can't be told apart, the text stands as it is.
    private func labelled(_ segments: [SpokenSegment], pieces: [RecordingPiece]) async throws -> [SpokenSegment] {
        guard segments.count > 1, store.isInstalled(.speakers) else { return segments }
        do {
            let length = pieces.map(\.end).max() ?? 0
            guard length <= Self.longestSeparation else { return segments }
            if isSmallMac, let engine = loaded?.engine {
                // The speech model, the speaker model and the whole track at once push a small Mac into swapping.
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

/// What was heard on one side.
private struct Heard {
    /// The language of each piece that was asked for, in order.
    var guesses: [LanguageGuess?] = []
    var stretches: [Stretch] = []
}
