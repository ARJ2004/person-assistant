import AudioToolbox
import CoreAudio
import XCTest
@testable import MeetingKit

/// Real speech, real models: makes audio with the Mac's own voices, records it with the piece
/// writer and turns it back into text. Downloads models, so it only runs when RUN_SPEECH_TESTS is 1.
final class RealSpeechTests: FolderTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(Self.isOn("RUN_SPEECH_TESTS"), "Set RUN_SPEECH_TESTS=1 to run this")
    }

    private static func isOn(_ name: String) -> Bool { ProcessInfo.processInfo.environment[name] == "1" }

    private func store() -> SpeechModelStore {
        let kept = ProcessInfo.processInfo.environment["SPEECH_MODELS_FOLDER"].map { URL(fileURLWithPath: $0) }
        return SpeechModelStore(folder: kept ?? folder.appendingPathComponent("models"))
    }

    private func download(_ model: SpeechModel, into store: SpeechModelStore) async throws {
        let start = Date()
        try await store.download(model)
        let size = FileManager.default.enumerator(at: store.location(of: model), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.reduce(Int64(0)) { $0 + FileDownload.size(of: $1) } ?? 0
        report("\(model.id): \(size) bytes ready after \(Int(Date().timeIntervalSince(start))) s")
        XCTAssertTrue(store.isInstalled(model))
        XCTAssertEqual(Double(size), Double(model.downloadSize), accuracy: Double(model.downloadSize) * 0.05)
    }

    private func report(_ text: String) { print("SPEECH \(text)") }

    private func report(_ name: String, _ segments: [SpokenSegment], since start: Date) {
        report("\(name), \(Int(Date().timeIntervalSince(start))) s of work")
        for segment in segments {
            report(String(format: "  %6.2f-%6.2f %@: %@", segment.start, segment.end, segment.speaker, segment.text))
        }
    }

    private func say(_ text: String, voice: String) throws -> [Float] {
        let url = folder.appendingPathComponent("\(UUID().uuidString).wav")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", voice, "-o", url.path, "--data-format=LEI16@48000", text]
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "say failed for \(voice)")
        return try AudioReader.samples(of: url)
    }

    private func hasVoice(_ name: String) throws -> Bool {
        let process = Process()
        let output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = ["-v", "?"]
        process.standardOutput = output
        try process.run()
        let list = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        return list.contains(name)
    }

    /// Goes through the same writer as a real recording, in blocks like a device gives them.
    private func record(_ audio: [Float], _ track: RecordingTrack) throws -> [RecordingPiece] {
        let writer = PieceWriter(folder: folder, track: track, pieceLength: 10)
        for offset in stride(from: 0, to: audio.count, by: 1_600) {
            let end = min(offset + 1_600, audio.count)
            try writer.append(Array(audio[offset..<end]), endingAt: Double(end) / 16_000)
        }
        writer.closePiece()
        return writer.pieces
    }

    private func result(microphone: [Float] = [], call: [Float] = []) throws -> RecordingResult {
        RecordingResult(
            micPieces: try record(microphone, .microphone),
            callPieces: try record(call, .call),
            duration: Double(max(microphone.count, call.count)) / 16_000
        )
    }

    private func assertHears(_ words: [String], in segments: [SpokenSegment], line: UInt = #line) {
        let text = segments.map(\.text).joined(separator: " ").lowercased()
        for word in words { XCTAssertTrue(text.contains(word), "\"\(word)\" isn't in: \(text)", line: line) }
    }

    func testARecordingBecomesText() async throws {
        let store = store()
        try await download(.tiny, into: store)
        let own = try say("Please add an export button to the orders page before Friday.", voice: "Samantha")
        let other = try say("The new report shows the wrong total for every customer.", voice: "Samantha")
        // Eight seconds of the user, then the caller, with a long silence that must stay empty.
        let recording = try result(
            microphone: Tone.silence(seconds: 1) + own + Tone.silence(seconds: 40),
            call: Tone.silence(seconds: 12) + other + Tone.silence(seconds: 25)
        )
        let start = Date()
        let segments = try await Transcriber(store: store).transcribe(recording, model: .tiny)
        report("English, tiny", segments, since: start)
        let you = segments.filter { $0.track == .microphone }
        let caller = segments.filter { $0.track == .call }
        assertHears(["export", "button", "orders", "friday"], in: you)
        assertHears(["report", "wrong", "total", "customer"], in: caller)
        XCTAssertEqual(Set(you.map(\.speaker)), ["You"])
        XCTAssertEqual(you.first?.start ?? 0, 1, accuracy: 0.6)
        XCTAssertEqual(caller.first?.start ?? 0, 12, accuracy: 0.6)
        for segment in segments { XCTAssertLessThan(segment.end, 20, "Made up: \(segment.text)") }
        XCTAssertEqual(segments.last?.track, .call)
    }

    func testAVoiceNoteBecomesText() async throws {
        let store = store()
        try await download(.tiny, into: store)
        let url = folder.appendingPathComponent("voice.wav")
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/say")
        process.arguments = [
            "-v", "Samantha", "-o", url.path, "--data-format=LEI16@48000",
            "Hello, the login page is very slow on my phone. Please check it today."
        ]
        try process.run()
        process.waitUntilExit()
        let note = folder.appendingPathComponent("voice note.opus")
        try AudioFixture.ogg(try AudioFixture.opus(try fullRateSamples(url))).write(to: note)
        let start = Date()
        let segments = try await Transcriber(store: store).transcribe(file: note, model: .tiny)
        report("Voice note, tiny", segments, since: start)
        assertHears(["login", "page", "slow", "phone", "today"], in: segments)
    }

    /// Real voices in a made-up room: the caller comes out of the speakers and back into the microphone.
    func testTheCallerFromTheSpeakersIsNotWrittenAsTheUser() async throws {
        let store = store()
        try await download(.tiny, into: store)
        let first = try say("The new report shows the wrong total for every customer.", voice: "Samantha")
        let second = try say("Can you fix it before the audit starts on Monday?", voice: "Samantha")
        let own = try say("Yes, I will send you a new version tomorrow evening.", voice: "Rishi")
        let gap = Tone.silence(seconds: 2.5)
        let call = Tone.silence(seconds: 1) + first + gap + Tone.silence(seconds: Double(own.count) / 16_000) + gap + second
        var random = SeededRandom(seed: 4)
        var microphone = (0..<(call.count + 8_000)).map { _ in Float.random(in: -0.001...0.001, using: &random) }
        // The straight way and a few walls.
        for (delay, level) in [(0.09, 0.2), (0.107, 0.1), (0.131, 0.09), (0.17, 0.06), (0.22, 0.04), (0.31, 0.02)] as [(Double, Float)] {
            let late = Int(delay * 16_000)
            for (index, sample) in call.enumerated() where index + late < microphone.count { microphone[index + late] += sample * level }
        }
        let place = 16_000 + first.count + gap.count
        for (index, sample) in own.enumerated() { microphone[place + index] += sample }
        let start = Date()
        let segments = try await Transcriber(store: store).transcribe(result(microphone: microphone, call: call), model: .tiny)
        report("Speakers without headphones, tiny", segments, since: start)
        let you = segments.filter { $0.track == .microphone }
        // The smallest model hears "tomorrow evening" as "to more or evening", which says nothing about echoes.
        assertHears(["send", "version", "evening"], in: you)
        let words = you.map(\.text).joined(separator: " ").lowercased()
        for word in ["report", "customer", "audit", "monday"] { XCTAssertFalse(words.contains(word), "The caller is written twice: \(words)") }
        assertHears(["report", "customer", "monday"], in: segments.filter { $0.track == .call })
    }

    func testLooksIntoTheLostLine() async throws {
        let store = store()
        try await download(.tiny, into: store)
        let gap = Tone.silence(seconds: 2)
        let audio = try say("Good morning. I wanted to talk about the order list. It takes a long time to open.", voice: "Samantha") + gap
            + say("Yes, we saw the same thing yesterday. The search box is also not working for old orders.", voice: "Rishi") + gap
        let pieces = try result(call: audio).callPieces
        for round in 0..<3 {
            let engine = try await WhisperEngine(model: .tiny, folder: store.location(of: .tiny))
            var chunker = SpeechChunker(), runs = LanguageRuns(), offset = 0.0, chunks: [SpeechChunk] = [], found: [LanguageRuns.Run] = []
            for piece in pieces {
                let samples = try AudioReader.samples(of: piece)
                chunks += chunker.add(samples, at: piece.startOffset); offset = piece.end
            }
            chunks += chunker.finish()
            for chunk in chunks {
                let guess = try await engine.language(of: chunk.samples, among: ["en", "hi"])
                report("round \(round) piece \(chunk.start) \(chunk.duration) \(guess) takes \(runs.takes(chunk)) end \(offset)")
                if let run = runs.add(chunk, runs.takes(chunk) ? nil : guess) { found.append(run) }
            }
            if let run = runs.finish() { found.append(run) }
            for run in found {
                for languages in [[run.guess?.code ?? "en"], ["en"]] {
                    let raw = try await engine.transcribe(run.chunk.samples, languages: languages, words: [])
                    report("  run \(run.chunk.start) \(run.chunk.duration) \(languages) \(raw)")
                }
            }
        }
    }

    func testNoiseBecomesNothing() async throws {
        let store = store()
        try await download(.tiny, into: store)
        var random = SeededRandom(seed: 11)
        var audio = Tone.silence(seconds: 10)
        // A door, a burst of noise and a hum: the sounds Whisper likes to answer with "Thank you".
        audio += (0..<8_000).map { _ in Float.random(in: -0.2...0.2, using: &random) }
        audio += Tone.silence(seconds: 5)
        audio += (0..<48_000).map { _ in Float.random(in: -0.02...0.02, using: &random) }
        audio += Tone.silence(seconds: 5)
        let start = Date()
        let segments = try await Transcriber(store: store).transcribe(result(microphone: audio), model: .tiny)
        report("Noise, tiny", segments, since: start)
        XCTAssertEqual(segments, [])
    }

    func testTellsTwoCallersApart() async throws {
        let store = store()
        try await download(.tiny, into: store)
        try await download(.speakers, into: store)
        let first = try say("Good morning. I wanted to talk about the order list. It takes a long time to open.", voice: "Samantha")
        let second = try say("Yes, we saw the same thing yesterday. The search box is also not working for old orders.", voice: "Rishi")
        let third = try say("Can you fix both of these by the end of next week? Our team needs them for the audit.", voice: "Samantha")
        let gap = Tone.silence(seconds: 2)
        let start = Date()
        let segments = try await Transcriber(store: store).transcribe(
            result(call: first + gap + second + gap + third), model: .tiny
        )
        report("Two callers, tiny", segments, since: start)
        XCTAssertEqual(Set(segments.map(\.speaker)), ["Caller 1", "Caller 2"])
        XCTAssertEqual(segments.first?.speaker, "Caller 1")
        XCTAssertEqual(segments.last?.speaker, "Caller 1")
        let middle = Double(first.count + gap.count + second.count / 2) / 16_000
        XCTAssertEqual(segments.last { $0.start < middle }?.speaker, "Caller 2")
    }

    func testTheHinglishModelLoadsAndWritesHinglish() async throws {
        try XCTSkipUnless(Self.isOn("RUN_HINGLISH_TEST"), "Set RUN_HINGLISH_TEST=1 to run this")
        try XCTSkipUnless(try hasVoice("Lekha"), "This Mac has no Hindi voice")
        let store = store()
        try await download(.hinglish, into: store)
        let hindi = try say("मुझे ऑर्डर पेज पर एक एक्सपोर्ट बटन चाहिए। यह काम शुक्रवार तक हो जाना चाहिए।", voice: "Lekha")
        let mixed = try say("Report ka total galat aa raha hai, please check karo.", voice: "Rishi")
        let start = Date()
        let segments = try await Transcriber(store: store).transcribe(
            result(microphone: hindi, call: Tone.silence(seconds: 12) + mixed), model: .hinglish
        )
        report("Hindi and mixed, Hinglish model", segments, since: start)
        assertHears(["button", "order"], in: segments.filter { $0.track == .microphone })
        assertHears(["report", "total"], in: segments.filter { $0.track == .call })
        let text = segments.map(\.text).joined()
        XCTAssertFalse(text.unicodeScalars.contains { (0x0900...0x097F).contains($0.value) }, "Not in English letters: \(text)")
    }

    /// A made-up sentence full of terms, with words nobody says on the list too.
    func testWordsToExpectHelpWithTerms() async throws {
        try XCTSkipUnless(Self.isOn("RUN_HINGLISH_TEST"), "Set RUN_HINGLISH_TEST=1 to run this")
        let store = store()
        try await download(.multilingual, into: store)
        let audio = try say(
            "The inward entry takes the wrong bag weight. The TDS on the advance is not deducted, and the challan for the mandi is missing.",
            voice: "Rishi"
        )
        let transcriber = Transcriber(store: store)
        let words = ["inward", "bag weight", "TDS", "challan", "mandi", "GSTIN", "Kaveri", "Orders Portal"]
        for list in [[], words] {
            let start = Date()
            let segments = try await transcriber.transcribe(
                result(call: audio), model: .multilingual, options: TranscriptionOptions(languages: ["en"], words: list)
            )
            report("Terms, \(list.count) words to expect", segments, since: start)
            guard !list.isEmpty else { continue }
            assertHears(["inward", "bag weight", "tds", "challan", "mandi"], in: segments)
            let text = segments.map(\.text).joined(separator: " ")
            for word in ["GSTIN", "Kaveri", "Orders Portal"] { XCTAssertFalse(text.contains(word), "Nobody said \(word): \(text)") }
        }
    }

    /// The default: English by one model, Hindi by the other, each at its place in time.
    func testTwoModelsShareACall() async throws {
        try XCTSkipUnless(Self.isOn("RUN_HINGLISH_TEST"), "Set RUN_HINGLISH_TEST=1 to run this")
        try XCTSkipUnless(try hasVoice("Lekha"), "This Mac has no Hindi voice")
        let store = store()
        for part in SpeechModel.best.parts { try await download(part, into: store) }
        let english = try say("The new report shows the wrong total for every customer.", voice: "Rishi")
        let hindi = try say("मुझे ऑर्डर पेज पर एक एक्सपोर्ट बटन चाहिए। यह काम शुक्रवार तक हो जाना चाहिए।", voice: "Lekha")
        let start = Date()
        let segments = try await Transcriber(store: store).transcribe(
            result(microphone: english, call: Tone.silence(seconds: 8) + hindi), model: .best,
            options: TranscriptionOptions(words: ["Orders Portal", "Kaveri"])
        )
        report("Two models", segments, since: start)
        assertHears(["report", "wrong total", "customer"], in: segments.filter { $0.track == .microphone })
        assertHears(["button", "tak"], in: segments.filter { $0.track == .call })
        XCTAssertEqual(segments.first { $0.track == .call }?.start ?? 0, 8, accuracy: 0.8)
        XCTAssertNotNil(segments.first { $0.track == .call }?.otherText)
        let text = segments.map(\.text).joined()
        XCTAssertFalse(text.unicodeScalars.contains { (0x0900...0x097F).contains($0.value) }, "Not in English letters: \(text)")
        XCTAssertFalse(text.contains("Kaveri"), "Nobody said it: \(text)")
    }

    func testTheMultilingualModelWritesDevanagari() async throws {
        try XCTSkipUnless(Self.isOn("RUN_HINGLISH_TEST"), "Set RUN_HINGLISH_TEST=1 to run this")
        try XCTSkipUnless(try hasVoice("Lekha"), "This Mac has no Hindi voice")
        let store = store()
        try await download(.multilingual, into: store)
        let hindi = try say("मुझे रिपोर्ट कल सुबह तक चाहिए।", voice: "Lekha")
        let start = Date()
        let segments = try await Transcriber(store: store).transcribe(result(microphone: hindi), model: .multilingual)
        report("Hindi, multilingual model", segments, since: start)
        assertHears(["रिपोर्ट", "चाहिए"], in: segments)
    }

    private func fullRateSamples(_ url: URL) throws -> [Float] {
        let data = try Data(contentsOf: url)
        guard let found = data.range(of: Data("data".utf8)) else { throw AudioReadError.damaged }
        let body = data[(found.upperBound + 4)...]
        return stride(from: body.startIndex, to: body.endIndex - 1, by: 2).map { index -> Float in
            let bits = UInt16(body[index]) | UInt16(body[index + 1]) << 8
            return Float(Int16(bitPattern: bits)) / 32_768
        }
    }
}

/// Uses the Mac's real devices. Only when RUN_LIVE_AUDIO is 1, since macOS may ask for permission.
final class LiveAudioTests: FolderTestCase {
    override func setUpWithError() throws {
        try super.setUpWithError()
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["RUN_LIVE_AUDIO"] == "1", "Set RUN_LIVE_AUDIO=1 to run this"
        )
    }

    private func heard(_ events: [AudioSourceEvent]) -> (samples: [Float], rate: Double) {
        var samples: [Float] = []
        var rate = 0.0
        for case .audio(let chunk) in events {
            samples += chunk.samples
            rate = chunk.sampleRate
        }
        return (samples, rate)
    }

    /// Without permission the samples are zeros, but they arrive, and at the right speed.
    func testTheMicrophoneDeliversAudio() async throws {
        let events = Collector<AudioSourceEvent>()
        let source = ReopeningSource(MicrophoneCapture(), name: "microphone")
        source.start { events.add($0) }
        await eventually(within: 20) { !self.heard(events.values).samples.isEmpty }
        // The property that MicWatcher reads in other apps, seen here in this one.
        let own = try XCTUnwrap(AudioObject.process(pid: ProcessInfo.processInfo.processIdentifier))
        let usesMicrophone = try own.value(kAudioProcessPropertyIsRunningInput, initial: UInt32(0))
        XCTAssertEqual(usesMicrophone, 1)
        let before = heard(events.values).samples.count
        try await Task.sleep(nanoseconds: 3_000_000_000)
        let (samples, rate) = heard(events.values)
        source.stop()
        print("LIVE microphone: \(samples.count) samples at \(rate) Hz, peak \(Loudness.peak(samples))")
        XCTAssertEqual(Double(samples.count - before) / rate, 3, accuracy: 0.5)
        await eventually { (try? own.value(kAudioProcessPropertyIsRunningInput, initial: UInt32(1))) != 1 }
    }

    /// The whole recorder on real devices, as a test recording uses it. On a Mac without permissions the
    /// microphone gives silence, and the check has to say so rather than fail.
    func testTheWholeRecorderOnRealDevices() async throws {
        try XCTSkipUnless(MicrophonePermission.current == .allowed, "The microphone isn't allowed here")
        let recorder = MeetingRecorder()
        try await recorder.start(folder: folder.appendingPathComponent("try"), captureCallAudio: true)
        try await Task.sleep(nanoseconds: 4_000_000_000)
        let status = await recorder.currentStatus
        let result = await recorder.stop()
        print("LIVE recorder: \(status), \(RecordingCheck(of: result, status: status)), \(result.micPieces.map(\.duration))")
        XCTAssertGreaterThan(result.micPieces.reduce(0) { $0 + $1.duration }, 3)
    }

    /// Prints what the Mac gives for the sound of another app. It needs the system audio permission,
    /// which has no public check, so there's nothing here to assert.
    func testReportsTheSoundOfAnotherApp() async throws {
        let tone = folder.appendingPathComponent("tone.wav")
        try AudioFixture.write(
            Tone.samples(seconds: 6, rate: 48_000), to: tone,
            type: kAudioFileWAVEType, format: kAudioFormatLinearPCM, rate: 48_000, channels: 2
        )
        let events = Collector<AudioSourceEvent>()
        let source = ReopeningSource(CallCapture(needsUsageText: false), name: "call")
        source.start { events.add($0) }
        let player = Process()
        player.executableURL = URL(fileURLWithPath: "/usr/bin/afplay")
        player.arguments = [tone.path]
        try player.run()
        try await Task.sleep(nanoseconds: 5_000_000_000)
        source.stop()
        player.terminate()
        let (samples, rate) = heard(events.values)
        let sound = samples.filter { $0 != 0 }
        let other = events.values.filter { if case .audio = $0 { false } else { true } }
        print("LIVE call: \(other), \(samples.count) samples at \(rate) Hz, peak \(Loudness.peak(samples)), "
            + "pitch \(Tone.frequency(of: sound, rate: max(rate, 1)))")
    }
}
