import XCTest
@testable import MeetingKit

final class LanguageRunsTests: XCTestCase {
    private func piece(_ start: Double, _ seconds: Double) -> SpeechChunk {
        SpeechChunk(start: start, samples: [Float](repeating: 0.5, count: Int(seconds * 16_000)))
    }

    private func runs(_ pieces: [(Double, Double, String?)], sure: Double = 0.99) -> [LanguageRuns.Run] {
        var runs = LanguageRuns(), result: [LanguageRuns.Run] = []
        for (start, seconds, code) in pieces {
            let guess = code.map { LanguageGuess(code: $0, probability: sure) }
            if let run = runs.add(piece(start, seconds), guess) { result.append(run) }
        }
        if let last = runs.finish() { result.append(last) }
        XCTAssertNil(runs.finish())
        return result
    }

    func testOneLanguageStaysTogetherWithItsPauses() {
        let found = runs([(1, 3, "en"), (4.5, 2, "en"), (7, 1, "en")])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found[0].chunk.start, 1)
        XCTAssertEqual(found[0].chunk.duration, 7, accuracy: 0.001)
        // Silence where nobody spoke, and speech at its old place after it.
        XCTAssertEqual(found[0].chunk.samples[Int(3.2 * 16_000)], 0)
        XCTAssertEqual(found[0].chunk.samples[Int(3.6 * 16_000)], 0.5)
    }

    func testAnotherLanguageStartsAnother() {
        let found = runs([(0, 3, "en"), (3.5, 2, "hi"), (6, 2, "hi"), (8.5, 2, "en")])
        XCTAssertEqual(found.map(\.guess?.code), ["en", "hi", "en"])
        XCTAssertEqual(found.map(\.chunk.start), [0, 3.5, 8.5])
    }

    func testAFewWordsStayInTheirSentence() {
        // "Click on save" inside a Hindi sentence, and one word before a long answer.
        XCTAssertEqual(runs([(0, 3, "hi"), (3.5, 1.4, "en"), (5.5, 3, "hi")]).map(\.guess?.code), ["hi"])
        XCTAssertEqual(runs([(0, 1, "en"), (1.5, 5, "hi")]).map(\.guess?.code), ["hi"])
        // The same words on their own are what they are.
        XCTAssertEqual(runs([(0, 3, "hi"), (6, 1.4, "en")]).map(\.guess?.code), ["hi", "en"])
    }

    func testAFewWordsNeedNoLanguage() {
        var runs = LanguageRuns()
        XCTAssertFalse(runs.takes(piece(0, 1)), "The first has nothing to join")
        XCTAssertNil(runs.add(piece(0, 1), LanguageGuess(code: "hi", probability: 0.9)))
        XCTAssertTrue(runs.takes(piece(1.5, 1.5)))
        XCTAssertNil(runs.add(piece(1.5, 1.5), nil))
        XCTAssertFalse(runs.takes(piece(3.5, 4)), "Long enough to be a switch")
        XCTAssertFalse(runs.takes(piece(6, 1)), "Too late")
        XCTAssertEqual(runs.finish()?.guess?.code, "hi")
    }

    func testHalfSureEnglishIsNotEnglish() {
        XCTAssertTrue(LanguageGuess(code: "en", probability: 0.9995).isClearlyEnglish)
        XCTAssertFalse(LanguageGuess(code: "en", probability: 0.96).isClearlyEnglish)
        XCTAssertFalse(LanguageGuess(code: "hi", probability: 1).isClearlyEnglish)
        XCTAssertEqual(runs([(0, 3, "en"), (3.5, 3, "hi")], sure: 0.9).count, 1)
    }

    func testALongPauseOrTooMuchSpeechStartsAnother() {
        XCTAssertEqual(runs([(0, 3, "en"), (3.9, 3, "en")]).count, 1)
        XCTAssertEqual(runs([(0, 3, "en"), (4.2, 3, "en")]).count, 2)
        let talk = runs((0..<12).map { (Double($0) * 5.5, 5, nil) })
        XCTAssertGreaterThan(talk.count, 1)
        for run in talk { XCTAssertLessThanOrEqual(run.chunk.duration, 28) }
        XCTAssertEqual(talk.reduce(0) { $0 + $1.chunk.samples.filter { $0 > 0 }.count }, 12 * 5 * 16_000)
    }
}
