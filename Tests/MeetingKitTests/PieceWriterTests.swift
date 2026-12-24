import AudioToolbox
import XCTest
@testable import MeetingKit

final class PieceWriterTests: FolderTestCase {
    private func write(_ samples: [Float], with writer: PieceWriter, from start: Double = 0) throws {
        var offset = 0
        while offset < samples.count {
            let block = Array(samples[offset..<min(offset + 1_600, samples.count)])
            offset += block.count
            try writer.append(block, endingAt: start + Double(offset) / 16_000)
        }
    }

    func testSplitsIntoPiecesThatMeet() throws {
        let writer = PieceWriter(folder: folder, track: .microphone, pieceLength: 2)
        try write(Tone.samples(seconds: 5), with: writer)
        writer.closePiece()
        XCTAssertEqual(writer.pieces.map(\.startOffset), [0, 2, 4])
        XCTAssertEqual(writer.pieces.map(\.duration), [2, 2, 1])
        for piece in writer.pieces {
            let samples = try AudioReader.samples(of: piece)
            XCTAssertEqual(samples.count, Int(piece.duration * 16_000), accuracy: 200)
            XCTAssertEqual(Tone.frequency(of: samples), 440, accuracy: 6)
        }
    }

    func testAPieceReadsBackAtTheRightTime() throws {
        let writer = PieceWriter(folder: folder, track: .call)
        try write(Tone.silence(seconds: 1) + Tone.samples(seconds: 1), with: writer)
        writer.closePiece()
        let piece = try XCTUnwrap(writer.pieces.first)
        let onset = try XCTUnwrap(Tone.onset(in: AudioReader.samples(of: piece)))
        XCTAssertEqual(onset, 1, accuracy: 0.03)
    }

    func testAHoleStartsANewPieceInTheRightPlace() throws {
        let writer = PieceWriter(folder: folder, track: .call)
        try write(Tone.samples(seconds: 1), with: writer, from: 0.5)
        try write(Tone.samples(seconds: 1), with: writer, from: 9)
        writer.closePiece()
        XCTAssertEqual(writer.pieces.count, 2)
        XCTAssertEqual(writer.pieces[0].startOffset, 0.5, accuracy: 0.002)
        XCTAssertEqual(writer.pieces[1].startOffset, 9, accuracy: 0.002)
    }

    /// A headset that gives twice as much sound as it says, until that is noticed.
    func testTooMuchSoundDoesNotMakeTheRestLate() throws {
        let writer = PieceWriter(folder: folder, track: .call, pieceLength: 5)
        let block = Tone.samples(seconds: 0.1)
        for index in 1...40 { try writer.append(block + block, endingAt: Double(index) / 10) }
        for index in 41...200 { try writer.append(block, endingAt: Double(index) / 10) }
        writer.closePiece()
        XCTAssertEqual(try XCTUnwrap(writer.pieces.last).end, 20, accuracy: 0.31)
        XCTAssertGreaterThan(writer.pieces.reduce(0) { $0 + $1.duration }, 23.9, "Nothing is thrown away")
    }

    func testAnHourIsSmall() throws {
        let writer = PieceWriter(folder: folder, track: .call)
        // Something like speech, because the encoder needs next to nothing for a clean tone.
        try write(AudioFixture.babble(seconds: 20, seed: 2), with: writer)
        writer.closePiece()
        let size = FileDownload.size(of: try XCTUnwrap(writer.pieces.first).url)
        print("SIZE \(size * 180 / 1_000_000) MB an hour")
        XCTAssertLessThan(size * 180, 33_000_000)
        XCTAssertGreaterThan(size * 180, 18_000_000)
    }

    /// The same as a crash: the file is read while it's still open and was never finished.
    func testAPieceThatWasNeverClosedCanBeRecovered() throws {
        let writer = PieceWriter(folder: folder, track: .microphone, pieceLength: 4)
        try write(Tone.samples(seconds: 7), with: writer)
        XCTAssertEqual(writer.pieces.count, 1)

        let copy = folder.appendingPathComponent("after-crash")
        try FileManager.default.createDirectory(at: copy, withIntermediateDirectories: true)
        for name in try FileManager.default.contentsOfDirectory(atPath: folder.path) where name.hasSuffix(".aac") {
            try FileManager.default.copyItem(
                at: folder.appendingPathComponent(name), to: copy.appendingPathComponent(name)
            )
        }
        try Data("not audio".utf8).write(to: copy.appendingPathComponent("mic-0009-000099000.aac"))
        try Data("notes".utf8).write(to: copy.appendingPathComponent("notes.txt"))

        let recovered = try RecordingResult.recover(from: copy)
        XCTAssertEqual(recovered.micPieces.count, 2)
        XCTAssertEqual(recovered.callPieces, [])
        XCTAssertEqual(recovered.micPieces.last?.startOffset ?? 0, 4, accuracy: 0.001)
        XCTAssertEqual(recovered.duration, 7, accuracy: 0.6)
        let last = try AudioReader.samples(of: try XCTUnwrap(recovered.micPieces.last))
        XCTAssertEqual(Tone.frequency(of: last), 440, accuracy: 6)
    }

    func testNamesRoundTrip() {
        let name = PieceName(track: .call, number: 12, startOffset: 61.2345)
        XCTAssertEqual(name.fileName, "call-0012-000061235.aac")
        XCTAssertEqual(PieceName(fileName: name.fileName), name)
        for bad in ["call-1.aac", "x-0001-000000000.aac", "mic-0001-000000000.m4a", "mic--1-5.aac", ".aac", ""] {
            XCTAssertNil(PieceName(fileName: bad), bad)
        }
    }

    func testDeletingLeavesNothing() throws {
        let place = folder.appendingPathComponent("recording")
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let writer = PieceWriter(folder: place, track: .call, pieceLength: 1)
        try write(Tone.samples(seconds: 2.5), with: writer)
        writer.closePiece()
        try Data().write(to: place.appendingPathComponent(".DS_Store"))
        try RecordingFiles.delete(RecordingResult(micPieces: [], callPieces: writer.pieces, duration: 2.5))
        XCTAssertFalse(FileManager.default.fileExists(atPath: place.path))
    }

    func testDeletingAFolderKeepsOtherFiles() throws {
        let writer = PieceWriter(folder: folder, track: .microphone)
        try write(Tone.samples(seconds: 1), with: writer)
        writer.closePiece()
        let transcript = folder.appendingPathComponent("transcript.json")
        try Data("{}".utf8).write(to: transcript)
        try RecordingFiles.deleteAudio(in: folder)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["transcript.json"])
    }

    func testReadsOtherFormatsAndRates() throws {
        for (name, type, format, rate, channels) in [
            ("a.wav", kAudioFileWAVEType, kAudioFormatLinearPCM, 44_100.0, 2),
            ("b.m4a", kAudioFileM4AType, kAudioFormatMPEG4AAC, 48_000.0, 1),
            ("c.aac", kAudioFileAAC_ADTSType, kAudioFormatMPEG4AAC, 44_100.0, 2)
        ] {
            let url = folder.appendingPathComponent(name)
            try AudioFixture.write(
                Tone.samples(seconds: 2, rate: rate), to: url, type: type, format: format, rate: rate, channels: channels
            )
            let samples = try AudioReader.samples(of: url)
            XCTAssertEqual(Double(samples.count) / 16_000, 2, accuracy: 0.15, name)
            XCTAssertEqual(Tone.frequency(of: samples), 440, accuracy: 25, name)
            XCTAssertEqual(Loudness.peak(samples), 0.3, accuracy: 0.05, name)
        }
    }

    func testSaysWhatIsWrongWithABadFile() throws {
        XCTAssertThrowsError(try AudioReader.samples(of: folder.appendingPathComponent("gone.m4a"))) {
            XCTAssertEqual($0 as? AudioReadError, .missing("gone.m4a"))
        }
        let text = folder.appendingPathComponent("text.mp3")
        try Data(repeating: 65, count: 5_000).write(to: text)
        XCTAssertThrowsError(try AudioReader.samples(of: text)) { XCTAssertTrue($0 is AudioReadError) }
        let empty = folder.appendingPathComponent("empty.wav")
        try Data().write(to: empty)
        XCTAssertThrowsError(try AudioReader.samples(of: empty)) { XCTAssertTrue($0 is AudioReadError) }
    }
}
