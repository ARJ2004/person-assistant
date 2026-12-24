import XCTest
@testable import MeetingKit

private final class FakeEngine: SpeechEngine, @unchecked Sendable {
    let calls = Collector<Int>()
    let unloads = Collector<Bool>()
    var pause: UInt64 = 0

    /// Answers with the pitch it hears, so a test can tell which audio reached it.
    func language(of samples: [Float], among languages: [String]) async throws -> LanguageGuess {
        LanguageGuess(code: languages.first ?? "en", probability: 1)
    }

    func transcribe(_ samples: [Float], languages: [String], words: [String]) async throws -> [RawSegment] {
        calls.add(samples.count)
        if pause > 0 { try await Task.sleep(nanoseconds: pause) }
        let length = Double(samples.count) / 16_000
        let loud = samples.filter { abs($0) > 0.01 }
        let pitch = (Tone.frequency(of: loud) / 100).rounded() * 100
        return [RawSegment(
            start: Tone.onset(in: samples, above: 0.05) ?? 0, end: length, text: "tone \(Int(pitch))",
            noSpeech: 0, confidence: -0.1, compression: 1, loudness: -20
        )]
    }

    func unload() async { unloads.add(true) }
}

private struct FakeSeparator: SpeakerSeparator {
    var result: Result<[SpeakerTurn], Error>
    func turns(in samples: [Float]) async throws -> [SpeakerTurn] { try result.get() }
}

final class TranscriberTests: FolderTestCase {
    private let engine = FakeEngine()

    /// Puts a receipt in place, which is all the store looks at.
    private func pretendInstalled(_ model: SpeechModel) throws {
        let place = folder.appendingPathComponent("models/\(model.id)")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let receipt: [String: Any] = ["revisions": model.sources.map(\.revision), "files": [String: Int]()]
        try JSONSerialization.data(withJSONObject: receipt).write(to: place.appendingPathComponent("installed.json"))
    }

    private func transcriber(separator: FakeSeparator? = nil) throws -> Transcriber {
        try pretendInstalled(.small)
        if separator != nil { try pretendInstalled(.speakers) }
        let engine = engine
        return Transcriber(
            store: SpeechModelStore(folder: folder.appendingPathComponent("models")),
            makeEngine: { _, _ in engine },
            makeSeparator: { _ in try XCTUnwrap(separator) }
        )
    }

    private func recording(pieceLength: Double = 5) throws -> RecordingResult {
        func write(_ audio: [Float], _ track: RecordingTrack) throws -> [RecordingPiece] {
            let writer = PieceWriter(folder: folder, track: track, pieceLength: pieceLength)
            for offset in stride(from: 0, to: audio.count, by: 1_600) {
                let end = min(offset + 1_600, audio.count)
                try writer.append(Array(audio[offset..<end]), endingAt: Double(end) / 16_000)
            }
            writer.closePiece()
            return writer.pieces
        }
        let quiet = { (seconds: Double) in Tone.silence(seconds: seconds) }
        let microphone = quiet(2) + Tone.samples(seconds: 2, frequency: 300) + quiet(16)
        let call = quiet(8) + Tone.samples(seconds: 4, frequency: 600) + quiet(4)
            + Tone.samples(seconds: 2, frequency: 900) + quiet(2)
        return RecordingResult(
            micPieces: try write(microphone, .microphone), callPieces: try write(call, .call), duration: 20
        )
    }

    func testTranscribesBothTracksInOrder() async throws {
        let progress = Collector<SpeechProgress>()
        let result = try await transcriber().transcribe(recording(), model: .small) { progress.add($0) }
        XCTAssertEqual(result.map(\.text), ["tone 300", "tone 600", "tone 900"])
        XCTAssertEqual(result.map(\.speaker), ["You", "Caller", "Caller"])
        XCTAssertEqual(result.map(\.track), [.microphone, .call, .call])
        for (segment, start) in zip(result, [2.0, 8, 16]) { XCTAssertEqual(segment.start, start, accuracy: 0.08) }
        // The 600 Hz tone runs over the end of a piece and must still be one stretch.
        XCTAssertEqual(engine.calls.values.count, 3)
        XCTAssertEqual(progress.values.first?.stage, .preparingModel)
        XCTAssertEqual(progress.values.last?.fraction, 1)
        XCTAssertEqual(progress.values.map(\.fraction), progress.values.map(\.fraction).sorted())
    }

    /// The engine hears the same tone in both tracks but calls it something else, as Whisper does with an echo.
    func testTheCallFromTheSpeakersIsNotWrittenTwice() async throws {
        let caller = AudioFixture.babble(seconds: 6, seed: 3), own = AudioFixture.babble(seconds: 4, seed: 9)
        let echo = Tone.silence(seconds: 0.18) + caller.map { $0 * 0.2 }
        let gap = Tone.silence(seconds: 3)
        func write(_ audio: [Float], _ track: RecordingTrack) throws -> [RecordingPiece] {
            let writer = PieceWriter(folder: folder, track: track)
            try writer.append(audio, endingAt: Double(audio.count) / 16_000)
            writer.closePiece()
            return writer.pieces
        }
        let recording = RecordingResult(
            micPieces: try write(echo + gap + own, .microphone), callPieces: try write(caller, .call), duration: 14
        )
        let result = try await transcriber().transcribe(recording, model: .small)
        XCTAssertEqual(result.map(\.track), [.call, .microphone])
        XCTAssertGreaterThan(try XCTUnwrap(result.last).start, 8)
    }

    func testLabelsCallers() async throws {
        let turns = [SpeakerTurn(start: 8, end: 12, speaker: 1), SpeakerTurn(start: 16, end: 18, speaker: 0)]
        let transcriber = try transcriber(separator: FakeSeparator(result: .success(turns)))
        let result = try await transcriber.transcribe(recording(), model: .small)
        XCTAssertEqual(result.map(\.speaker), ["You", "Caller 1", "Caller 2"])
    }

    func testTextSurvivesAFailedSpeakerModel() async throws {
        let transcriber = try transcriber(separator: FakeSeparator(result: .failure(CaptureError("no"))))
        let result = try await transcriber.transcribe(recording(), model: .small)
        XCTAssertEqual(result.map(\.speaker), ["You", "Caller", "Caller"])
    }

    func testTranscribesAVoiceNote() async throws {
        let url = folder.appendingPathComponent("note.opus")
        let audio = Tone.samples(seconds: 2, rate: 48_000, frequency: 500)
        try AudioFixture.ogg(try AudioFixture.opus(audio)).write(to: url)
        let result = try await transcriber().transcribe(file: url, model: .small)
        XCTAssertEqual(result.map(\.text), ["tone 500"])
        XCTAssertEqual(result.map(\.speaker), ["Speaker"])
    }

    func testClearErrors() async throws {
        let transcriber = try transcriber()
        await assertThrows(TranscriptionError.nothingRecorded) {
            _ = try await transcriber.transcribe(
                RecordingResult(micPieces: [], callPieces: [], duration: 0), model: .small
            )
        }
        await assertThrows(ModelStoreError.notInstalled(SpeechModel.hinglish.name)) {
            _ = try await transcriber.transcribe(self.recording(), model: .hinglish)
        }
        await assertThrows(AudioReadError.missing("gone.m4a")) {
            _ = try await transcriber.transcribe(file: self.folder.appendingPathComponent("gone.m4a"), model: .small)
        }
        XCTAssertEqual(engine.calls.values, [])
    }

    func testOneJobAtATimeAndCancel() async throws {
        engine.pause = 5_000_000_000
        let transcriber = try transcriber()
        let recording = try recording()
        let first = Task { try await transcriber.transcribe(recording, model: .small) }
        await eventually { self.engine.calls.values.count == 1 }
        await assertThrows(TranscriptionError.busy) {
            _ = try await transcriber.transcribe(recording, model: .small)
        }
        first.cancel()
        do {
            _ = try await first.value
            XCTFail("The job went on")
        } catch { XCTAssertTrue(error is CancellationError) }
        engine.pause = 0
        let again = try await transcriber.transcribe(recording, model: .small)
        XCTAssertEqual(again.count, 3)
        await transcriber.unload()
        XCTAssertEqual(engine.unloads.values, [true])
    }

    private func assertThrows<Expected: Error & Equatable>(
        _ expected: Expected, line: UInt = #line, _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("Nothing was thrown", line: line)
        } catch { XCTAssertEqual(error as? Expected, expected, "\(error)", line: line) }
    }
}
