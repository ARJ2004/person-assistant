import XCTest
@testable import MeetingKit

/// Hears low tones as English and high ones as Hindi, and says which model it is.
private final class ToneEngine: SpeechEngine, @unchecked Sendable {
    let name: String
    let calls: Collector<String>
    var answer: (Double) -> String

    init(_ name: String, calls: Collector<String>, answer: @escaping (Double) -> String) {
        self.name = name
        self.calls = calls
        self.answer = answer
    }

    private func pitch(_ samples: [Float]) -> Double {
        (Tone.frequency(of: samples.filter { abs($0) > 0.01 }) / 100).rounded() * 100
    }

    func language(of samples: [Float], among languages: [String]) async throws -> LanguageGuess {
        let pitch = pitch(samples)
        return LanguageGuess(code: pitch < 500 ? "en" : "hi", probability: pitch == 400 ? 0.6 : 0.999)
    }

    func transcribe(_ samples: [Float], languages: [String], words: [String]) async throws -> [RawSegment] {
        try Task.checkCancellation()
        let pitch = pitch(samples)
        calls.add("\(name) \(Int(pitch)) \(languages.joined(separator: ",")) \(words.joined(separator: ","))")
        return [RawSegment(
            start: Tone.onset(in: samples, above: 0.05) ?? 0, end: Double(samples.count) / 16_000, text: answer(pitch),
            noSpeech: 0, confidence: -0.1, compression: 1, loudness: -20
        )]
    }

    func unload() async { calls.add("\(name) unloaded") }
}

final class TwoModelTests: FolderTestCase {
    private let calls = Collector<String>()
    private var general: ToneEngine!
    private var hinglish: ToneEngine!

    override func setUpWithError() throws {
        try super.setUpWithError()
        general = ToneEngine("general", calls: calls) { "general \(Int($0))" }
        hinglish = ToneEngine("hinglish", calls: calls) { "hinglish \(Int($0))" }
    }

    private func transcriber(_ installed: [SpeechModel] = [.multilingual, .apex], memory: UInt64 = 16 << 30) throws -> Transcriber {
        for model in installed {
            let place = folder.appendingPathComponent("models/\(model.id)")
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            let receipt: [String: Any] = ["revisions": model.sources.map(\.revision), "files": [String: Int]()]
            try JSONSerialization.data(withJSONObject: receipt).write(to: place.appendingPathComponent("installed.json"))
        }
        let general = general!, hinglish = hinglish!, calls = calls
        return Transcriber(
            store: SpeechModelStore(folder: folder.appendingPathComponent("models")),
            makeEngine: { model, _ in
                calls.add("\(model.id) loaded")
                return model == .multilingual ? general : hinglish
            },
            makeSeparator: { _ in
                calls.add("speakers loaded")
                throw CaptureError("not here")
            },
            memory: memory
        )
    }

    /// The user says one thing, and then the caller says each of the others.
    private func recording(own: Double, call: [Double], pause: Double = 4) throws -> RecordingResult {
        func write(_ audio: [Float], _ track: RecordingTrack) throws -> [RecordingPiece] {
            let writer = PieceWriter(folder: folder, track: track, pieceLength: 5)
            for offset in stride(from: 0, to: audio.count, by: 1_600) {
                let end = min(offset + 1_600, audio.count)
                try writer.append(Array(audio[offset..<end]), endingAt: Double(end) / 16_000)
            }
            writer.closePiece()
            return writer.pieces
        }
        let quiet = Tone.silence(seconds: 4)
        let caller = quiet + quiet + call.flatMap { Tone.samples(seconds: 3, frequency: $0) + Tone.silence(seconds: pause) }
        return RecordingResult(
            micPieces: try write(quiet + Tone.samples(seconds: 2, frequency: own) + quiet, .microphone),
            callPieces: try write(caller, .call), duration: Double(caller.count) / 16_000
        )
    }

    func testEachStretchGetsItsModel() async throws {
        let progress = Collector<SpeechProgress>()
        let result = try await transcriber().transcribe(recording(own: 300, call: [700, 200, 900]), model: .best) { progress.add($0) }
        XCTAssertEqual(result.map(\.text), ["general 300", "hinglish 700", "general 200", "hinglish 900"])
        XCTAssertEqual(result.map(\.otherText), [nil, "general 700", nil, "general 900"])
        XCTAssertEqual(result.map(\.speaker), ["You", "Caller", "Caller", "Caller"])
        for (segment, start) in zip(result, [4.0, 8, 15, 22]) { XCTAssertEqual(segment.start, start, accuracy: 0.1) }
        // The first is out of memory before the second comes in, and the second doesn't hear what is clearly English.
        XCTAssertEqual(calls.values, [
            "multilingual loaded", "general 300 en ", "general 700 hi ", "general 200 en ", "general 900 hi ", "general unloaded",
            "hinglish-apex loaded", "hinglish 700 en,hi ", "hinglish 900 en,hi "
        ])
        let fractions = progress.values.map(\.fraction)
        XCTAssertEqual(fractions, fractions.sorted())
        XCTAssertEqual(progress.values.filter { $0.stage == .preparingModel }.map(\.pass), [1, 2])
        XCTAssertTrue(progress.values.filter { $0.stage != .separatingSpeakers }.allSatisfy { $0.passes == 2 })
        XCTAssertTrue(fractions.contains(SpeechMeter.firstPass))
        let steps = progress.values.reduce(into: [String]()) { list, now in if list.last != "\(now.pass) \(now.stage)" { list.append("\(now.pass) \(now.stage)") } }
        XCTAssertEqual(steps, ["1 preparingModel", "1 transcribing", "2 preparingModel", "2 transcribing", "1 separatingSpeakers"])
        XCTAssertTrue(fractions.contains(SpeechMeter.end))
        XCTAssertEqual(fractions.last, 1)
    }

    /// 8 GB hold one large model, and not that one together with the speakers' model and the whole track.
    func testASmallMacHoldsOneThingAtATime() async throws {
        let recording = try recording(own: 300, call: [700, 900])
        _ = try await transcriber([.multilingual, .apex, .speakers], memory: 8 << 30).transcribe(recording, model: .best)
        let order = calls.values.filter { $0.hasSuffix("loaded") }
        XCTAssertEqual(order, ["multilingual loaded", "general unloaded", "hinglish-apex loaded", "hinglish unloaded", "speakers loaded"])
        _ = try await transcriber([.multilingual, .apex, .speakers]).transcribe(recording, model: .best)
        XCTAssertEqual(calls.values.last, "speakers loaded")
        XCTAssertEqual(calls.values.filter { $0 == "hinglish unloaded" }.count, 1, "A bigger Mac keeps the model for the next recording")
    }

    func testABrokenHalfIsNamedTheWaySettingsListIt() async throws {
        let place = folder.appendingPathComponent("models"), general = general!
        _ = try transcriber()
        let transcriber = Transcriber(
            store: SpeechModelStore(folder: place),
            makeEngine: { model, _ in
                guard model == .multilingual else { throw CaptureError("damaged") }
                return general
            },
            makeSeparator: { _ in throw CaptureError("not here") }
        )
        do {
            _ = try await transcriber.transcribe(recording(own: 300, call: [700]), model: .best)
            XCTFail("Nothing was thrown")
        } catch { XCTAssertEqual(error as? TranscriptionError, .modelBroken(SpeechModel.best.name)) }
    }

    func testAnEnglishCallNeedsOneModel() async throws {
        let result = try await transcriber().transcribe(recording(own: 300, call: [200]), model: .best)
        XCTAssertEqual(result.map(\.text), ["general 300", "general 200"])
        XCTAssertFalse(calls.values.contains("hinglish-apex loaded"))
    }

    /// The answer comes in another language, half a breath after the question.
    func testALanguageSwitchWithoutALongPause() async throws {
        let result = try await transcriber().transcribe(recording(own: 300, call: [200, 200, 700, 300], pause: 0.8), model: .best)
        XCTAssertEqual(result.map(\.text), ["general 300", "general 200", "hinglish 700", "general 300"])
        for (segment, start) in zip(result, [4.0, 8, 15.6, 19.4]) { XCTAssertEqual(segment.start, start, accuracy: 0.1) }
    }

    func testHalfSureEnglishIsHeardByBoth() async throws {
        let result = try await transcriber().transcribe(recording(own: 300, call: [400]), model: .best)
        XCTAssertEqual(result.map(\.text), ["general 300", "hinglish 400"])
        XCTAssertEqual(result.last?.otherText, "general 400")
    }

    func testAHindiCallIsWrittenByTheHinglishModel() async throws {
        let result = try await transcriber().transcribe(recording(own: 600, call: [700, 900]), model: .best)
        XCTAssertEqual(result.map(\.text), ["hinglish 600", "hinglish 700", "hinglish 900"])
    }

    func testTheOtherTextStandsInForNothing() async throws {
        hinglish.answer = { $0 == 900 ? "nan" : "hinglish \(Int($0))" }
        general.answer = { $0 == 700 ? "" : $0 == 900 ? "रिपोर्ट कल तक" : "general \(Int($0))" }
        let result = try await transcriber().transcribe(recording(own: 300, call: [900, 700]), model: .best)
        XCTAssertEqual(result.map(\.text), ["general 300", "riport kal tak", "hinglish 700"])
        XCTAssertEqual(result.map(\.otherText), [nil, nil, nil])
    }

    func testWorksWithThePartThatIsHere() async throws {
        let withHinglish = try await transcriber([.hinglish]).transcribe(recording(own: 300, call: [700]), model: .best)
        XCTAssertEqual(withHinglish.map(\.text), ["hinglish 300", "hinglish 700"])
        XCTAssertFalse(calls.values.contains("multilingual loaded"))
    }

    func testTheOlderModelHelpsUntilTheNewOneIsHere() async throws {
        let result = try await transcriber([.hinglish, .multilingual]).transcribe(recording(own: 300, call: [700]), model: .best)
        XCTAssertEqual(result.map(\.text), ["general 300", "hinglish 700"])
        XCTAssertTrue(calls.values.contains("hinglish loaded"))
    }

    func testWithoutAnyPartItSaysSo() async throws {
        do {
            _ = try await transcriber([]).transcribe(recording(own: 300, call: []), model: .best)
            XCTFail("Nothing was thrown")
        } catch { XCTAssertEqual(error as? ModelStoreError, .notInstalled(SpeechModel.best.name)) }
    }

    func testTheWordsReachTheGeneralModel() async throws {
        let options = TranscriptionOptions(words: ["Orders Portal", "challan"])
        _ = try await transcriber().transcribe(recording(own: 300, call: [700]), model: .best, options: options)
        XCTAssertTrue(calls.values.contains("general 300 en Orders Portal,challan"), "\(calls.values)")
        XCTAssertTrue(calls.values.contains("hinglish 700 en,hi "), "\(calls.values)")
    }

    func testACallInOneLanguage() async throws {
        let recording = try recording(own: 300, call: [700])
        let hindi = try await transcriber().transcribe(recording, model: .best, options: TranscriptionOptions(languages: ["hi"]))
        XCTAssertEqual(hindi.map(\.text), ["hinglish 300", "hinglish 700"])
        let english = try await transcriber().transcribe(recording, model: .best, options: TranscriptionOptions(languages: ["en"]))
        XCTAssertEqual(english.map(\.text), ["general 300", "general 700"])
    }

    func testStopsInTheSecondPass() async throws {
        let transcriber = try transcriber(), recording = try recording(own: 600, call: [700, 900])
        let task = Collector<Task<[SpokenSegment], Error>>()
        hinglish.answer = { pitch in
            task.values.first?.cancel()
            return "hinglish \(Int(pitch))"
        }
        task.add(Task {
            await eventually { !task.values.isEmpty }
            return try await transcriber.transcribe(recording, model: .best)
        })
        do {
            _ = try await task.values[0].value
            XCTFail("The job went on")
        } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        XCTAssertEqual(calls.values.filter { $0.hasPrefix("hinglish ") && !$0.hasSuffix("loaded") }.count, 1)
    }
}

final class StretchChoiceTests: XCTestCase {
    private func line(_ text: String, _ start: Double, _ end: Double) -> RawSegment {
        RawSegment(start: start, end: end, text: text, noSpeech: 0, confidence: -0.2, compression: 1, loudness: -20)
    }

    func testTheOtherTextGoesToTheLineItBelongsTo() {
        let kept = [line("Orders portal ka report", 0, 4), line("kal tak chahiye", 4, 7)]
        let other = [line("Report of the orders portal", 0, 3.5), line("needed", 3.8, 5), line("by tomorrow", 5, 7)]
        XCTAssertEqual(StretchChoice.lines(kept, beside: other).map(\.otherText), ["Report of the orders portal", "needed by tomorrow"])
    }

    func testTheSameWordsAreNotAnotherText() {
        let kept = [line("Okay, done.", 0, 2)]
        XCTAssertNil(StretchChoice.lines(kept, beside: [line("okay done", 0, 2)])[0].otherText)
        XCTAssertNil(StretchChoice.lines(kept, beside: [])[0].otherText)
        XCTAssertEqual(StretchChoice.lines([], beside: kept), [])
    }
}
