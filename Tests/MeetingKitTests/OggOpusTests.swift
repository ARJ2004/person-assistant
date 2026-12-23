import AudioToolbox
import XCTest
@testable import MeetingKit

final class OggOpusTests: FolderTestCase {
    private func samples(of data: Data) throws -> [Float] {
        let url = folder.appendingPathComponent("\(UUID().uuidString).opus")
        try data.write(to: url)
        return try AudioReader.samples(of: url)
    }

    private func toneFile(seconds: Double = 3, channels: Int = 1, framesPerPacket: Int = 960) throws -> Data {
        AudioFixture.ogg(try AudioFixture.opus(
            Tone.samples(seconds: seconds, rate: 48_000), channels: channels, framesPerPacket: framesPerPacket
        ))
    }

    func testDecodesAVoiceNote() throws {
        let samples = try samples(of: toneFile())
        XCTAssertEqual(Double(samples.count) / 16_000, 3, accuracy: 0.03)
        XCTAssertEqual(Tone.frequency(of: samples), 440, accuracy: 6)
        XCTAssertEqual(Loudness.peak(samples), 0.3, accuracy: 0.1)
    }

    func testDecodesOtherPacketLengths() throws {
        for frames in [480, 1_920, 2_880] {
            let samples = try samples(of: toneFile(framesPerPacket: frames))
            XCTAssertEqual(Double(samples.count) / 16_000, 3, accuracy: 0.03, "\(frames)")
            XCTAssertEqual(Tone.frequency(of: samples), 440, accuracy: 6, "\(frames)")
        }
    }

    func testDecodesStereoAsMono() throws {
        let samples = try samples(of: toneFile(channels: 2))
        XCTAssertEqual(Double(samples.count) / 16_000, 3, accuracy: 0.03)
        XCTAssertEqual(Tone.frequency(of: samples), 440, accuracy: 6)
    }

    func testDecodesMixedPacketLengths() throws {
        let long = try AudioFixture.opus(Tone.samples(seconds: 1, rate: 48_000), framesPerPacket: 960)
        let short = try AudioFixture.opus(Tone.samples(seconds: 1, rate: 48_000), framesPerPacket: 480)
        var mixed = long
        mixed.packets += short.packets
        mixed.totalFrames = 2 * 48_000
        let stream = try OggOpusStream(data: AudioFixture.ogg(mixed))
        XCTAssertEqual(Set(stream.packets.map(\.frames)), [480, 960])
        let samples = try samples(of: AudioFixture.ogg(mixed))
        XCTAssertEqual(Double(samples.count) / 16_000, 2, accuracy: 0.05)
        XCTAssertEqual(Tone.frequency(of: samples), 440, accuracy: 12)
    }

    func testDropsTheWarmUpAndTheTail() throws {
        var opus = try AudioFixture.opus(Tone.samples(seconds: 1, rate: 48_000))
        opus.preSkip = 960
        opus.totalFrames = 24_000
        let stream = try OggOpusStream(data: AudioFixture.ogg(opus))
        XCTAssertEqual(stream.preSkip, 960)
        XCTAssertEqual(stream.playableFrames, 24_000)
        XCTAssertEqual(try samples(of: AudioFixture.ogg(opus)).count, 8_000, accuracy: 40)
    }

    func testJoinsAPacketThatRunsOverTwoPages() throws {
        let packet = Data([0x78]) + Data((0..<700).map { UInt8($0 % 250) })
        var file = AudioFixture.page([AudioFixture.head(channels: 1, preSkip: 0)], flags: 2, position: 0, sequence: 0)
        file += AudioFixture.page(segments: [255, 255], body: packet[0..<510], flags: 0, position: -1, sequence: 1)
        file += AudioFixture.page(segments: [191], body: packet[510...], flags: 5, position: 960, sequence: 2)
        let stream = try OggOpusStream(data: file)
        XCTAssertEqual(stream.packets.map(\.data), [packet])
    }

    func testSkipsAPacketWhoseStartWasLost() throws {
        let packet = Data([0x78]) + Data((0..<700).map { UInt8($0 % 250) })
        let good = Data([0x78, 1, 2, 3])
        var file = AudioFixture.page([AudioFixture.head(channels: 1, preSkip: 0)], flags: 2, position: 0, sequence: 0)
        // Page 1, with the start of the packet, is missing.
        file += AudioFixture.page(
            segments: [191, 4], body: packet[510...] + good, flags: 5, position: 1_920, sequence: 2
        )
        XCTAssertEqual(try OggOpusStream(data: file).packets.map(\.data), [good])
    }

    func testACutFileGivesWhatCameBefore() throws {
        let file = try toneFile(seconds: 4)
        let half = try samples(of: file.prefix(file.count / 2))
        XCTAssertGreaterThan(half.count, 16_000)
        XCTAssertLessThan(half.count, 48_000)
        XCTAssertEqual(Tone.frequency(of: half), 440, accuracy: 8)
    }

    func testEveryCutIsSafe() throws {
        let file = try toneFile(seconds: 0.5)
        for length in 0...file.count {
            _ = try? OggOpusStream(data: file.prefix(length))
        }
        // A slice that doesn't start at zero must work the same.
        let shifted = (Data([1, 2, 3]) + file).dropFirst(3)
        XCTAssertEqual(try OggOpusStream(data: shifted).packets, try OggOpusStream(data: file).packets)
    }

    func testDamagedFilesNeverCrash() throws {
        let file = try toneFile(seconds: 1)
        var random = SeededRandom(seed: 7)
        for round in 0..<300 {
            var damaged = file
            for _ in 0..<Int.random(in: 1...20, using: &random) {
                damaged[Int.random(in: 0..<damaged.count, using: &random)] = .random(in: 0...255, using: &random)
            }
            // Every other file gets right checksums again, so the damage reaches the packet reader.
            if round.isMultiple(of: 2) { damaged = withFixedChecksums(damaged) }
            if let stream = try? OggOpusStream(data: damaged) {
                XCTAssertLessThanOrEqual(stream.playableFrames, stream.packets.reduce(0) { $0 + $1.frames })
                if round.isMultiple(of: 10) { try? OpusDecoder.decode(stream) { _ in } }
            }
        }
    }

    func testDamagedPacketsDoNotHangTheDecoder() throws {
        var opus = try AudioFixture.opus(Tone.samples(seconds: 1, rate: 48_000))
        for index in stride(from: 5, to: 30, by: 3) {
            opus.packets[index] = Data([opus.packets[index][0]] + (0..<40).map { UInt8(($0 * 37 + index) % 256) })
        }
        _ = try? samples(of: AudioFixture.ogg(opus))
    }

    func testRefusesOtherOggFiles() {
        let vorbis = AudioFixture.page([Data([1]) + Data("vorbis".utf8) + Data(count: 23)], flags: 2, position: 0, sequence: 0)
        XCTAssertThrowsError(try OggOpusStream(data: vorbis)) {
            guard case .unsupported = $0 as? AudioReadError else { return XCTFail("\($0)") }
        }
        var surround = AudioFixture.head(channels: 6, preSkip: 0)
        surround[18] = 1
        XCTAssertThrowsError(try OggOpusStream(
            data: AudioFixture.page([surround], flags: 2, position: 0, sequence: 0)
        ))
        XCTAssertThrowsError(try OggOpusStream(data: Data("OggS".utf8)))
        XCTAssertThrowsError(try OggOpusStream(data: Data()))
        XCTAssertThrowsError(try OggOpusStream(data: Data(repeating: 0x4F, count: 10_000)))
    }

    func testReadsPacketLengths() {
        XCTAssertEqual(OggOpusStream.frames(in: Data([0x78])), 960)
        XCTAssertEqual(OggOpusStream.frames(in: Data([0x18])), 2_880)
        XCTAssertEqual(OggOpusStream.frames(in: Data([0x79])), 1_920)
        XCTAssertEqual(OggOpusStream.frames(in: Data([0x7B, 3])), 2_880)
        XCTAssertNil(OggOpusStream.frames(in: Data([0x7B])))
        XCTAssertNil(OggOpusStream.frames(in: Data([0x7B, 0])))
        XCTAssertNil(OggOpusStream.frames(in: Data([0x7B, 63])))
        XCTAssertNil(OggOpusStream.frames(in: Data()))
    }

    private func withFixedChecksums(_ data: Data) -> Data {
        var data = data
        var offset = 0
        while let found = data.range(of: Data("OggS".utf8), in: offset..<data.count) {
            let start = found.lowerBound
            offset = start + 4
            guard data.count - start >= 27 else { break }
            let count = Int(data[start + 26])
            guard data.count - start - 27 >= count else { continue }
            let body = data[(start + 27)..<(start + 27 + count)].reduce(0) { $0 + Int($1) }
            let end = start + 27 + count + body
            guard end <= data.count else { continue }
            let sum = OggPageReader.checksum(of: data[start..<end])
            data.replaceSubrange((start + 22)..<(start + 26), with: withUnsafeBytes(of: sum.littleEndian) { Array($0) })
            offset = end
        }
        return data
    }
}

struct SeededRandom: RandomNumberGenerator {
    private var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
        return (state ^ (state >> 29)) &* 0xBF58_476D_1CE4_E5B9
    }
}
