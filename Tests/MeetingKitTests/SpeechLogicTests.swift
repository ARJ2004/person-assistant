import XCTest
@testable import MeetingKit

final class SpeechChunkerTests: XCTestCase {
    private func chunks(_ samples: [Float], block: Int = 4_001) -> [SpeechChunk] {
        var chunker = SpeechChunker()
        var result: [SpeechChunk] = []
        var offset = 0
        while offset < samples.count {
            let end = min(offset + block, samples.count)
            result += chunker.add(Array(samples[offset..<end]), at: Double(offset) / 16_000)
            offset = end
        }
        return result + chunker.finish()
    }

    func testSilenceGivesNothing() {
        XCTAssertEqual(chunks(Tone.silence(seconds: 90)), [])
        XCTAssertEqual(chunks(Tone.samples(seconds: 90, level: 0.0008)), [])
        XCTAssertEqual(chunks([]), [])
    }

    func testFindsSpeechAndItsPlace() throws {
        let audio = Tone.silence(seconds: 40) + Tone.samples(seconds: 3) + Tone.silence(seconds: 20)
            + Tone.samples(seconds: 2) + Tone.silence(seconds: 5)
        let found = chunks(audio)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[0].start, 39.75, accuracy: 0.05)
        XCTAssertEqual(Double(found[0].samples.count) / 16_000, 3.5, accuracy: 0.1)
        XCTAssertEqual(found[1].start, 62.75, accuracy: 0.05)
        XCTAssertEqual(Tone.onset(in: found[1].samples) ?? 0, 0.25, accuracy: 0.05)
    }

    func testShortPausesStayTogether() {
        let audio = Tone.samples(seconds: 2) + Tone.silence(seconds: 0.4) + Tone.samples(seconds: 2)
        XCTAssertEqual(chunks(audio).count, 1)
    }

    func testLongSpeechIsCutAtAPauseWithoutLosingAnything() {
        // A talker with a breath every 4.8 seconds.
        let sentence = Tone.samples(seconds: 4.5) + Tone.silence(seconds: 0.3)
        let audio = (0..<20).flatMap { _ in sentence }
        let found = chunks(audio)
        XCTAssertGreaterThanOrEqual(found.count, 4)
        for chunk in found { XCTAssertLessThanOrEqual(chunk.samples.count, 28 * 16_000) }
        let kept = found.flatMap(\.samples).filter { abs($0) > 0.01 }.count
        XCTAssertEqual(kept, audio.filter { abs($0) > 0.01 }.count, accuracy: 200)
        for (chunk, next) in zip(found, found.dropFirst()) {
            XCTAssertEqual(chunk.start + Double(chunk.samples.count) / 16_000, next.start, accuracy: 0.65)
            XCTAssertLessThan(Loudness.peak(Array(next.samples.prefix(400))), 0.31)
        }
    }

    func testLongSpeechIsCutAtTheLongestPause() {
        // Words with short gaps, one real pause at 20 seconds, and a quieter but shorter gap after it.
        let word = Tone.samples(seconds: 0.9) + Tone.samples(seconds: 0.1, level: 0.0005)
        let talk = { (seconds: Int) in (0..<seconds).flatMap { _ in word } }
        let audio = talk(20) + Tone.samples(seconds: 0.7, level: 0.0005) + talk(5) + Tone.silence(seconds: 0.1) + talk(6)
        let found = chunks(audio)
        XCTAssertEqual(found.count, 2)
        XCTAssertEqual(found[1].start, 20.45, accuracy: 0.35)
    }

    func testAClickIsNotSpeech() {
        XCTAssertEqual(chunks(Tone.silence(seconds: 5) + Tone.samples(seconds: 0.05) + Tone.silence(seconds: 5)), [])
    }

    func testAJumpInTimeEndsAStretch() {
        var chunker = SpeechChunker()
        var found = chunker.add(Tone.samples(seconds: 1), at: 0)
        found += chunker.add(Tone.samples(seconds: 1), at: 30)
        found += chunker.finish()
        XCTAssertEqual(found.map(\.start), [0, 30])
    }

    func testStaysAboveTheNoiseOfARoom() {
        var random = SeededRandom(seed: 3)
        // A steady fan at about -47 dB, then someone talking over it.
        let noise = (0..<(40 * 16_000)).map { _ in Float.random(in: -0.0077...0.0077, using: &random) }
        let voice = Tone.samples(seconds: 3, level: 0.1)
        var audio = noise
        for index in voice.indices { audio[30 * 16_000 + index] += voice[index] }
        let found = chunks(audio)
        XCTAssertEqual(found.last?.start ?? 0, 29.75, accuracy: 0.1)
        XCTAssertLessThan(found.reduce(0) { $0 + $1.samples.count }, 8 * 16_000)
    }
}

final class HallucinationFilterTests: XCTestCase {
    private func segment(
        _ text: String, at start: Double = 0, noSpeech: Float = 0.05, confidence: Float = -0.2,
        compression: Float = 1.3, loudness: Float = -25
    ) -> RawSegment {
        RawSegment(
            start: start, end: start + 2, text: text, noSpeech: noSpeech, confidence: confidence,
            compression: compression, loudness: loudness
        )
    }

    private func texts(_ segments: [RawSegment]) -> [String] { HallucinationFilter.clean(segments).map(\.text) }

    func testKeepsRealSpeech() {
        let lines = [
            "Order number ka column add karna hai", "हमें रिपोर्ट कल तक चाहिए", "Thank you.",
            "Yes yes yes, that works", "The total is 2 lakh (without tax)"
        ]
        XCTAssertEqual(texts(lines.enumerated().map { segment($1, at: Double($0) * 3) }), lines)
    }

    func testDropsCreditsWhateverTheSigns() {
        XCTAssertEqual(texts([
            segment("Subtitles by the Amara.org community"), segment("Thanks for watching!"),
            segment("मेरे चैनल को सब्सक्राइब करें")
        ]), [])
    }

    func testDropsPoliteWordsThatCameFromNoise() {
        XCTAssertEqual(texts([segment("Thank you.", noSpeech: 0.5)]), [])
        XCTAssertEqual(texts([segment("you", loudness: -55)]), [])
        XCTAssertEqual(texts([segment("धन्यवाद", confidence: -0.9)]), [])
    }

    func testDropsWhatTheModelDoubts() {
        XCTAssertEqual(texts([segment("some words", noSpeech: 0.8, confidence: -0.9)]), [])
        XCTAssertEqual(texts([segment("some words", loudness: -70)]), [])
        XCTAssertEqual(texts([segment("some words", confidence: -2)]), [])
        XCTAssertEqual(texts([segment("ha ha ha", compression: 6)]), [])
    }

    func testDropsNotANumber() {
        XCTAssertEqual(texts(["nan", "NaN", "Nan.", "nan nan nan", "nan, nan"].enumerated().map { segment($1, at: Double($0) * 3) }), [])
        let real = ["Ek naan aur dal", "Naan", "Nan bread is on the list", "Nandini will check it"]
        XCTAssertEqual(texts(real.enumerated().map { segment($1, at: Double($0) * 3) }), real)
        XCTAssertEqual(texts([segment("nan, the export button is missing")]), ["the export button is missing"])
    }

    func testRemovesOtherScripts() {
        XCTAssertEqual(OtherScripts.removed(from: " Report kal tak chahiye. \u{432} \u{8FF7}"), "Report kal tak chahiye.")
        XCTAssertEqual(OtherScripts.removed(from: " : \u{442}\u{440}\u{430}\u{444}"), "")
        XCTAssertEqual(OtherScripts.removed(from: "Café, 2.5 lakh ka order #12"), "Café, 2.5 lakh ka order #12")
    }

    func testRemovesNotes() {
        XCTAssertEqual(
            texts([segment("[BLANK_AUDIO]"), segment("(upbeat music)"), segment("♪♪"), segment("...")]), []
        )
        XCTAssertEqual(texts([segment("[laughter] Okay let us start")]), ["Okay let us start"])
    }

    func testCutsLoops() {
        XCTAssertEqual(
            HallucinationFilter.collapseLoops("we will send we will send we will send we will send we will send it"),
            "we will send it"
        )
        XCTAssertEqual(HallucinationFilter.collapseLoops("no no no no no no no no"), "no")
        XCTAssertEqual(HallucinationFilter.collapseLoops("no no no wait"), "no no no wait")
        XCTAssertEqual(HallucinationFilter.collapseLoops(""), "")
    }

    func testKeepsOneOfALineSaidOverAndOver() {
        let stuck = (0..<6).map { segment("I will check it.", at: Double($0) * 2) }
        XCTAssertEqual(texts(stuck), ["I will check it."])
        XCTAssertEqual(texts(Array(stuck.prefix(2))).count, 2)
    }
}

final class TranscriptMergerTests: XCTestCase {
    private func line(_ text: String, _ start: Double, _ end: Double, _ track: RecordingTrack) -> SpokenSegment {
        SpokenSegment(
            start: start, end: end, text: text, track: track, speaker: track == .microphone ? "You" : "Caller"
        )
    }

    func testPutsTheTracksInOrder() {
        let merged = TranscriptMerger.merge(
            microphone: [line("Hello", 0, 1, .microphone), line("Sure", 5, 6, .microphone)],
            call: [line("Hi there", 1, 2, .call), line("One more", 5, 7, .call)]
        )
        XCTAssertEqual(merged.map(\.text), ["Hello", "Hi there", "Sure", "One more"])
    }

    func testWordsAndSoundTogetherTellAnEcho() {
        let call = [line("Report ka total galat aa raha hai", 10, 14, .call)]
        let garbled = line("Repot the total glut are high", 10, 14, .microphone)
        XCTAssertFalse(TranscriptMerger.isEcho(garbled, of: call))
        XCTAssertTrue(TranscriptMerger.isEcho(garbled, of: call, likeness: 0.93))
        XCTAssertFalse(TranscriptMerger.isEcho(garbled, of: call, likeness: 0.8))
        let repeated = line("Report ka total galat hai", 14, 16, .microphone)
        XCTAssertTrue(TranscriptMerger.isEcho(repeated, of: call))
        XCTAssertFalse(TranscriptMerger.isEcho(repeated, of: call, likeness: 0.1), "The user said it back")
        let short = line("Report total", 10, 11, .microphone)
        XCTAssertFalse(TranscriptMerger.isEcho(short, of: call, likeness: 0.8))
        XCTAssertTrue(TranscriptMerger.isEcho(short, of: call, likeness: 0.95))
        XCTAssertFalse(TranscriptMerger.isEcho(garbled, of: [], likeness: 0.95), "With no line on the call, it would be lost")
    }

    func testDropsTheCallHeardThroughTheSpeakers() {
        let call = [line("Can you add the export button to the orders page", 10, 14, .call)]
        let merged = TranscriptMerger.merge(
            microphone: [
                line("can you add the export button to orders page", 10.4, 14.3, .microphone),
                line("Can you add the export button to the orders page", 60, 64, .microphone),
                line("Okay sure", 11, 12, .microphone)
            ],
            call: call
        )
        XCTAssertEqual(merged.filter { $0.track == .microphone }.map(\.start), [11, 60])
    }

    func testNumbersCallersInTheOrderTheySpeak() {
        let segments = [
            line("a", 0, 4, .call), line("b", 5, 9, .call), line("c", 10, 12, .call), line("d", 50, 51, .call)
        ]
        let turns = [
            SpeakerTurn(start: 0, end: 4, speaker: 7), SpeakerTurn(start: 5, end: 9, speaker: 2),
            SpeakerTurn(start: 9.5, end: 12, speaker: 7), SpeakerTurn(start: 11, end: 11.5, speaker: 9)
        ]
        XCTAssertEqual(
            TranscriptMerger.label(segments, with: turns).map(\.speaker),
            ["Caller 1", "Caller 2", "Caller 1", "Caller"]
        )
    }

    func testOneCallerNeedsNoNumber() {
        let segments = [line("a", 0, 4, .call), line("b", 5, 9, .call)]
        let turns = [SpeakerTurn(start: 0, end: 9, speaker: 0), SpeakerTurn(start: 3, end: 3.4, speaker: 1)]
        XCTAssertEqual(TranscriptMerger.label(segments, with: turns), segments)
        XCTAssertEqual(TranscriptMerger.label(segments, with: []), segments)
    }
}

final class EchoFinderTests: XCTestCase {
    private func likeness(_ microphone: [Float], _ call: [Float], from start: Double, to end: Double) -> Double {
        var finder = EchoFinder()
        // In uneven blocks, as they come from a file.
        for (samples, isOwn) in [(microphone, true), (call, false)] {
            var offset = 0
            while offset < samples.count {
                let next = min(samples.count, offset + 1_777)
                let block = Array(samples[offset..<next]), time = Double(offset) / 16_000
                if isOwn { finder.microphone.add(block, at: time) } else { finder.call.add(block, at: time) }
                offset = next
            }
        }
        return finder.likeness(from: start, to: end) ?? -1
    }

    func testAnEchoFollowsTheCall() {
        let call = AudioFixture.babble(seconds: 12, seed: 5)
        for delay in [0.0, 0.12, 0.45] {
            let echo = Tone.silence(seconds: delay) + call.map { $0 * 0.1 }
            XCTAssertGreaterThan(likeness(echo, call, from: 3, to: 6), 0.9, "\(delay)")
        }
    }

    func testAnotherVoiceDoesNot() {
        for seed in 20..<32 {
            let call = AudioFixture.babble(seconds: 10, seed: UInt64(seed)), own = AudioFixture.babble(seconds: 10, seed: UInt64(seed) + 500)
            XCTAssertLessThan(likeness(own, call, from: 2, to: 5), 0.75, "\(seed)")
            let both = zip(own, call).map { $0 + $1 * 0.2 }
            XCTAssertLessThan(likeness(both, call, from: 2, to: 5), 0.88, "The user talks over an echo")
        }
    }

    func testTooLittleToTell() {
        let finder = EchoFinder()
        XCTAssertNil(finder.likeness(from: 0, to: 5))
        XCTAssertEqual(likeness(AudioFixture.babble(seconds: 5, seed: 1), Tone.silence(seconds: 5), from: 1, to: 4), -1, "A silent call has no echo")
    }
}
