import CoreAudio
import MeetingKitRealtime
import XCTest

final class RingTests: XCTestCase {
    private func read(_ ring: OpaquePointer, _ count: Int) -> [Float] {
        var block = [Float](repeating: -1, count: count)
        let got = MKRingRead(ring, &block, UInt32(count))
        return Array(block.prefix(Int(got)))
    }

    func testKeepsOrderAcrossTheEnd() throws {
        let ring = try XCTUnwrap(MKRingCreate(5))
        defer { MKRingDestroy(ring) }
        XCTAssertEqual(MKRingCapacity(ring), 8)
        XCTAssertEqual(MKRingWrite(ring, [1, 2, 3, 4, 5, 6], 6), 6)
        XCTAssertEqual(read(ring, 4), [1, 2, 3, 4])
        XCTAssertEqual(MKRingWrite(ring, [7, 8, 9, 10], 4), 4)
        XCTAssertEqual(MKRingAvailable(ring), 6)
        XCTAssertEqual(read(ring, 100), [5, 6, 7, 8, 9, 10])
        XCTAssertEqual(read(ring, 1), [])
    }

    func testCountsWhatDoesNotFit() throws {
        let ring = try XCTUnwrap(MKRingCreate(4))
        defer { MKRingDestroy(ring) }
        XCTAssertEqual(MKRingWrite(ring, [1, 2, 3, 4, 5, 6], 6), 4)
        XCTAssertEqual(MKRingDroppedFrames(ring), 2)
        XCTAssertEqual(read(ring, 10), [1, 2, 3, 4])
    }

    func testAveragesChannels() throws {
        let ring = try XCTUnwrap(MKRingCreate(4))
        defer { MKRingDestroy(ring) }
        XCTAssertEqual(MKRingWriteMixed(ring, [1, 0, 0.5, 0.5], 2, 2), 2)
        XCTAssertEqual(read(ring, 4), [0.5, 0.5])
    }

    func testRefusesSillySizes() {
        XCTAssertNil(MKRingCreate(0))
        XCTAssertNil(MKRingCreate(.max))
    }

    func testTwoThreadsLoseNothing() throws {
        let ring = try XCTUnwrap(MKRingCreate(256))
        defer { MKRingDestroy(ring) }
        let total = 200_000
        let writer = Thread {
            var next = 0
            while next < total {
                let block = (next..<min(next + 37, total)).map(Float.init)
                var offset = 0
                while offset < block.count {
                    let count = min(block.count - offset, 256 - Int(MKRingAvailable(ring)))
                    if count > 0 { offset += Int(MKRingWrite(ring, Array(block[offset..<(offset + count)]), UInt32(count))) }
                }
                next += block.count
            }
        }
        writer.start()
        var expected: Float = 0
        let end = Date().addingTimeInterval(60)
        while Int(expected) < total, Date() < end {
            for value in read(ring, 64) {
                guard value == expected else { return XCTFail("Got \(value), expected \(expected)") }
                expected += 1
            }
        }
        XCTAssertEqual(Int(expected), total)
        XCTAssertEqual(MKRingDroppedFrames(ring), 0)
    }

    func testAudioCallbackTakesTheLastStreamAndPlaysNothing() throws {
        let reader = try XCTUnwrap(MKTapReaderCreate(1_024))
        var microphone: [Float] = [9, 9, 9, 9]
        var call: [Float] = [0.2, 0.4, 0.6, 0.8]
        var speakers: [Float] = [7, 7]
        var time = AudioTimeStamp()
        microphone.withUnsafeMutableBytes { microphone in
            call.withUnsafeMutableBytes { call in
                speakers.withUnsafeMutableBytes { speakers in
                    let input = AudioBufferList.allocate(maximumBuffers: 2)
                    defer { free(input.unsafeMutablePointer) }
                    input[0] = AudioBuffer(mNumberChannels: 1, mDataByteSize: 16, mData: microphone.baseAddress)
                    input[1] = AudioBuffer(mNumberChannels: 2, mDataByteSize: 16, mData: call.baseAddress)
                    var output = AudioBufferList(
                        mNumberBuffers: 1,
                        mBuffers: AudioBuffer(mNumberChannels: 1, mDataByteSize: 8, mData: speakers.baseAddress)
                    )
                    let status = MKTapReaderIOProc(
                        1, &time, input.unsafePointer, &time, &output, &time, UnsafeMutableRawPointer(reader)
                    )
                    XCTAssertEqual(status, noErr)
                }
            }
        }
        let heard = read(MKTapReaderRing(reader), 10)
        XCTAssertEqual(heard.count, 2)
        XCTAssertEqual(heard.first ?? 0, 0.3, accuracy: 0.0001)
        XCTAssertEqual(heard.last ?? 0, 0.7, accuracy: 0.0001)
        XCTAssertEqual(speakers, [0, 0])
        XCTAssertTrue(MKTapReaderDestroy(reader))
    }

    func testCatchesObjectiveCExceptions() {
        XCTAssertNil(MKReasonOfException {})
        let reason = MKReasonOfException { _ = NSArray().object(at: 3) }
        XCTAssertNotNil(reason)
    }
}
