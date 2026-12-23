import XCTest
@testable import MeetingKit

final class RecordingLogicTests: XCTestCase {
    func testClockStandsStillDuringAPause() {
        let time = FakeTime()
        let clock = RecordingClock(now: { time.now })
        XCTAssertEqual(clock.elapsed, 0)
        clock.start()
        time.now += 5
        clock.start()
        clock.pause()
        time.now += 100
        XCTAssertEqual(clock.elapsed, 5)
        clock.start()
        time.now += 2
        XCTAssertEqual(clock.elapsed, 7)
    }

    func testWarnsAfterSixSecondsOfZeros() {
        var monitor = SilenceMonitor(startingAt: 0)
        for second in 0..<6 { monitor.add(peak: 0, at: Double(second)) }
        XCTAssertFalse(monitor.isSilent(at: 5.9))
        XCTAssertTrue(monitor.isSilent(at: 6))
        XCTAssertFalse(monitor.hasHeardSound)
    }

    func testSoundEndsTheWarning() {
        var monitor = SilenceMonitor(startingAt: 0)
        XCTAssertTrue(monitor.isSilent(at: 8))
        monitor.add(peak: 0.2, at: 8)
        XCTAssertFalse(monitor.isSilent(at: 13))
        XCTAssertTrue(monitor.hasHeardSound)
        XCTAssertTrue(monitor.isSilent(at: 14))
    }

    func testAQuietRoomIsNotSilence() {
        var monitor = SilenceMonitor(startingAt: 0)
        // About -66 dB: the hiss of a working microphone.
        monitor.add(peak: 0.0005, at: 7)
        XCTAssertFalse(monitor.isSilent(at: 7))
        monitor.add(peak: 0.0001, at: 14)
        XCTAssertTrue(monitor.isSilent(at: 14))
    }

    func testLevelIsTheLoudestMomentSinceTheLastLook() {
        var monitor = SilenceMonitor(startingAt: 0)
        monitor.add(peak: 0.001, at: 1)
        monitor.add(peak: 1, at: 1.1)
        monitor.add(peak: 0.01, at: 1.2)
        XCTAssertEqual(monitor.takeLevel(), 1, accuracy: 0.001)
        XCTAssertEqual(monitor.takeLevel(), 0)
        monitor.add(peak: 0.0316, at: 2)
        XCTAssertEqual(monitor.takeLevel(), 0.5, accuracy: 0.01)
    }

    func testMixdownIgnoresEmptyChannels() {
        let mixed = ([0.5, 0, 0, 0.5, 0, 0] as [Float]).withUnsafeBufferPointer {
            Mixdown.deinterleavedMono($0, channels: 3)
        }
        XCTAssertEqual(mixed, [0.5, 0.5])
        let stereo = ([1, 0, 0, 1] as [Float]).withUnsafeBufferPointer { Mixdown.deinterleavedMono($0, channels: 2) }
        XCTAssertEqual(stereo, [0.5, 0.5])
    }

    func testResamplerKeepsLengthAndPitchAcrossBlocks() throws {
        for rate in [8_000.0, 24_000, 44_100, 48_000, 96_000] {
            let resampler = try Resampler(inputRate: rate)
            let tone = Tone.samples(seconds: 2, rate: rate)
            var result: [Float] = []
            var offset = 0
            while offset < tone.count {
                let end = min(offset + 777, tone.count)
                result += try resampler.process(Array(tone[offset..<end]))
                offset = end
            }
            result += try resampler.finish()
            XCTAssertEqual(Double(result.count) / 16_000, 2, accuracy: 0.01, "\(rate)")
            XCTAssertEqual(Tone.frequency(of: result), 440, accuracy: 3, "\(rate)")
        }
        XCTAssertThrowsError(try Resampler(inputRate: 0))
        XCTAssertThrowsError(try Resampler(inputRate: .nan))
    }

    func testStatusCodesReadAsWords() {
        XCTAssertEqual(AudioStatusError.describe(0x2164_6174), "'!dat'")
        XCTAssertEqual(AudioStatusError.describe(-50), "code -50")
        XCTAssertNoThrow(try check(noErr, "Nothing"))
        XCTAssertThrowsError(try check(-50, "Reading"))
    }
}

final class FakeTime: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: TimeInterval = 1_000
    var now: TimeInterval {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue } }
    }
}

final class ReopeningSourceTests: XCTestCase {
    private final class FakeCapture: AudioCapture, @unchecked Sendable {
        var onDeviceChange: (@Sendable () -> Void)?
        private let lock = NSLock()
        private var _opens = 0
        private var _closes = 0
        private var _failures: Int
        private var _onAudio: (@Sendable (AudioChunk) -> Void)?

        init(failures: Int = 0) { _failures = failures }

        var opens: Int { lock.withLock { _opens } }
        var closes: Int { lock.withLock { _closes } }

        /// Holds `open` up, like a permission question does.
        let door = DispatchSemaphore(value: 0)
        var isHeldUp = false

        func open(_ onAudio: @escaping @Sendable (AudioChunk) -> Void) throws {
            if isHeldUp { door.wait() }
            try lock.withLock {
                _opens += 1
                if _failures > 0 {
                    _failures -= 1
                    throw CaptureError("No device")
                }
                _onAudio = onAudio
            }
        }

        func close() { lock.withLock { _closes += 1 } }

        func send(_ value: Float) {
            lock.withLock { _onAudio }?(AudioChunk(samples: [value], sampleRate: 48_000))
        }
    }

    private let quick = ReopeningSource.Timing(settle: 0.05, stall: 60, firstRetry: 0.05, longestRetry: 0.1)

    func testOpensAgainWhenTheDeviceChanges() async {
        let capture = FakeCapture()
        let source = ReopeningSource(capture, name: "test", timing: quick)
        let events = Collector<AudioSourceEvent>()
        source.start { events.add($0) }
        await eventually { capture.opens == 1 }
        capture.send(1)
        // A headset connecting sends several changes in a row.
        for _ in 0..<5 { capture.onDeviceChange?() }
        await eventually { capture.opens == 2 }
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(capture.opens, 2)
        capture.send(2)
        source.stop()
        capture.send(3)
        XCTAssertEqual(events.values, [
            .started, .audio(AudioChunk(samples: [1], sampleRate: 48_000)),
            .started, .audio(AudioChunk(samples: [2], sampleRate: 48_000))
        ])
        await eventually { capture.closes >= 2 }
    }

    func testKeepsTryingUntilADeviceIsThere() async {
        let capture = FakeCapture(failures: 3)
        let source = ReopeningSource(capture, name: "test", timing: quick)
        let events = Collector<AudioSourceEvent>()
        source.start { events.add($0) }
        await eventually { events.values.last == .started }
        XCTAssertEqual(events.values, [.lost("No device"), .lost("No device"), .lost("No device"), .started])
        let closes = capture.closes
        source.stop()
        await eventually { capture.closes == closes + 1 }
        let opens = capture.opens
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(capture.opens, opens)
    }

    func testStopDoesNotWaitForAPermissionQuestion() async {
        let capture = FakeCapture()
        capture.isHeldUp = true
        let source = ReopeningSource(capture, name: "test", timing: quick)
        let events = Collector<AudioSourceEvent>()
        source.start { events.add($0) }
        try? await Task.sleep(nanoseconds: 50_000_000)
        let start = Date()
        source.stop()
        XCTAssertLessThan(Date().timeIntervalSince(start), 0.5)
        capture.door.signal()
        await eventually { capture.closes >= 1 }
        capture.send(1)
        XCTAssertEqual(events.values, [])
    }

    func testOpensAgainWhenAudioStops() async {
        let capture = FakeCapture()
        let timing = ReopeningSource.Timing(settle: 0.01, stall: 0.2, firstRetry: 0.05, longestRetry: 0.4)
        let source = ReopeningSource(capture, name: "test", timing: timing)
        source.start { _ in }
        await eventually { capture.opens >= 2 }
        source.stop()
    }
}
