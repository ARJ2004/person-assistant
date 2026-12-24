import XCTest
@testable import MeetingKit

/// Plays a tone, silence or nothing in real time, like a device would.
private final class FakeSource: AudioSource, @unchecked Sendable {
    nonisolated(unsafe) static var lost = 0
    private let level: Float
    private let failure: String?
    /// Seconds until a source that failed gets through after all.
    private let recovery: Double?
    private let speed: Double
    private let queue = DispatchQueue(label: "fake source")
    private var timer: DispatchSourceTimer?

    init(level: Float = 0.3, failure: String? = nil, recovery: Double? = nil, speed: Double = 1) {
        self.recovery = recovery
        self.level = level
        self.failure = failure
        self.speed = speed
    }

    func start(_ handler: @escaping @Sendable (AudioSourceEvent) -> Void) {
        queue.async { [self] in
            if let failure {
                handler(.lost(failure))
                guard let recovery else { return }
                queue.asyncAfter(deadline: .now() + recovery) { self.play(handler) }
            } else { play(handler) }
        }
    }

    private func play(_ handler: @escaping @Sendable (AudioSourceEvent) -> Void) {
        handler(.started)
        let block = Tone.samples(seconds: 0.05, rate: 48_000, frequency: 440, level: level)
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.05 / speed, repeating: 0.05 / speed)
        timer.setEventHandler { [weak timer] in
            FakeSource.lost += Int(timer?.data ?? 1) - 1
            handler(.audio(AudioChunk(samples: block, sampleRate: 48_000)))
        }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        queue.sync {
            timer?.cancel()
            timer = nil
        }
    }
}

final class MeetingRecorderTests: FolderTestCase {
    private func environment(
        microphone: FakeSource = FakeSource(),
        call: FakeSource = FakeSource(),
        allowed: Bool = true,
        speed: Double = 1
    ) -> MeetingRecorder.Environment {
        MeetingRecorder.Environment(
            microphone: { microphone },
            call: { call },
            askForMicrophone: { allowed },
            now: { ProcessInfo.processInfo.systemUptime * speed },
            pieceLength: 60,
            statusInterval: 0.02,
            microphoneTimeout: 5,
            callTimeout: 5,
            secondChance: 1
        )
    }

    func testRecordsBothTracks() async throws {
        let recorder = MeetingRecorder(environment: environment())
        try await recorder.start(folder: folder, captureCallAudio: true)
        await eventually { await recorder.currentStatus.elapsed > 1.2 }
        let status = await recorder.currentStatus
        XCTAssertEqual(status.phase, .recording)
        XCTAssertEqual(status.microphone.state, .recording)
        XCTAssertEqual(status.call.state, .recording)
        XCTAssertTrue(status.call.hasHeardSound)
        XCTAssertEqual(status.silentTracks, [])
        let result = await recorder.stop()
        XCTAssertGreaterThan(result.duration, 1.2)
        for pieces in [result.micPieces, result.callPieces] {
            let piece = try XCTUnwrap(pieces.first)
            XCTAssertGreaterThan(piece.duration, 0.9)
            XCTAssertLessThanOrEqual(piece.end, result.duration + 0.1)
            XCTAssertEqual(Tone.frequency(of: try AudioReader.samples(of: piece)), 440, accuracy: 8)
        }
        let after = await recorder.currentStatus
        XCTAssertEqual(after, RecorderStatus())
        XCTAssertEqual(try RecordingResult.recover(from: folder).micPieces.count, 1)
    }

    // TEMPORARY: where the time goes.
    func testTiming() async throws {
        guard ProcessInfo.processInfo.environment["TIMING"] != nil else { throw XCTSkip("") }
        let clock = ContinuousClock()
        if ProcessInfo.processInfo.environment["TIMING"] == "activity" {
            var token: NSObjectProtocol?
            print("TIMING beginActivity", clock.measure { token = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleSystemSleepDisabled], reason: "x") })
            if let token { ProcessInfo.processInfo.endActivity(token) }
        }
        let recorder = MeetingRecorder(environment: environment())
        let began = clock.now
        try await recorder.start(folder: folder, captureCallAudio: true)
        let started = clock.now - began
        await eventually { await recorder.currentStatus.elapsed > 1.2 }
        let result = await recorder.stop()
        for (name, pieces) in [("mic", result.micPieces), ("call", result.callPieces)] { print("TIMING", name, "start took", started, "begins", pieces.first?.startOffset ?? -1, "long", pieces.first?.duration ?? -1, "of", result.duration, "pieces", pieces.count) }
        print("TIMING lost ticks", FakeSource.lost)
    }

    func testKeepsTheMicrophoneWhenTheCallFails() async throws {
        let recorder = MeetingRecorder(environment: environment(call: FakeSource(failure: "No permission")))
        try await recorder.start(folder: folder, captureCallAudio: true)
        await eventually { await recorder.currentStatus.call.state == .unavailable("No permission") }
        let status = await recorder.currentStatus
        XCTAssertEqual(status.microphone.state, .recording)
        await eventually { await recorder.currentStatus.elapsed > 0.5 }
        let result = await recorder.stop()
        XCTAssertEqual(result.micPieces.count, 1)
        XCTAssertEqual(result.callPieces, [])
    }

    func testRecordsOnlyTheCallWhenTheMicrophoneIsRefused() async throws {
        let recorder = MeetingRecorder(environment: environment(allowed: false))
        try await recorder.start(folder: folder, captureCallAudio: true)
        let status = await recorder.currentStatus
        XCTAssertEqual(status.call.state, .recording)
        guard case .unavailable(let reason) = status.microphone.state else { return XCTFail("\(status)") }
        XCTAssertTrue(reason.contains("Privacy & Security"))
        await recorder.stop()
    }

    func testFailsWhenNothingCanBeRecorded() async throws {
        let refused = MeetingRecorder(environment: environment(allowed: false))
        await assertThrows(RecorderError.microphoneRefused) {
            try await refused.start(folder: self.folder, captureCallAudio: false)
        }
        let broken = MeetingRecorder(environment: environment(
            microphone: FakeSource(failure: "Gone"), call: FakeSource(failure: "Also gone")
        ))
        await assertThrows(RecorderError.nothingToRecord("Also gone")) {
            try await broken.start(folder: self.folder, captureCallAudio: true)
        }
        let phase = await broken.currentStatus.phase
        XCTAssertEqual(phase, .idle)
    }

    func testWaitsForDevicesThatComeBackAfterAMoment() async throws {
        let recorder = MeetingRecorder(environment: environment(
            microphone: FakeSource(failure: "Connecting", recovery: 0.4), call: FakeSource(failure: "Connecting too")
        ))
        try await recorder.start(folder: folder, captureCallAudio: true)
        let status = await recorder.currentStatus
        XCTAssertEqual(status.microphone.state, .recording)
        XCTAssertEqual(status.call.state, .unavailable("Connecting too"))
        await eventually { await recorder.currentStatus.elapsed > 0.8 }
        let result = await recorder.stop()
        XCTAssertEqual(result.micPieces.count, 1)
    }

    func testAShortTrySaysWhatEachTrackGave() async throws {
        let recorder = MeetingRecorder(environment: environment(call: FakeSource(level: 0)))
        try await recorder.start(folder: folder, captureCallAudio: true)
        await eventually { await recorder.currentStatus.elapsed > 0.6 }
        let status = await recorder.currentStatus
        let result = await recorder.stop()
        XCTAssertEqual(RecordingCheck(of: result, status: status), RecordingCheck(microphone: .heard, call: .silent))
        let lost = RecorderStatus(phase: .recording, call: TrackStatus(state: .unavailable("Gone")))
        XCTAssertEqual(RecordingCheck(of: result, status: lost).call, .unavailable("Gone"))
        var nothing = result
        nothing.micPieces = []
        guard case .unavailable = RecordingCheck(of: nothing, status: status).microphone else { return XCTFail("Nothing arrived") }
    }

    func testRefusesASecondStartAndAUsedFolder() async throws {
        let recorder = MeetingRecorder(environment: environment())
        try await recorder.start(folder: folder, captureCallAudio: false)
        await assertThrows(RecorderError.alreadyRecording) {
            try await recorder.start(folder: self.folder, captureCallAudio: false)
        }
        await eventually { await recorder.currentStatus.elapsed > 0.3 }
        await recorder.stop()
        await assertThrows(RecorderError.folder("There's already a recording in this folder.")) {
            try await recorder.start(folder: self.folder, captureCallAudio: false)
        }
    }

    func testSaysWhenATrackIsSilent() async throws {
        // Ten times real time, so six seconds pass quickly.
        let recorder = MeetingRecorder(environment: environment(
            microphone: FakeSource(speed: 10), call: FakeSource(level: 0, speed: 10), speed: 10
        ))
        try await recorder.start(folder: folder, captureCallAudio: true)
        await eventually { await recorder.currentStatus.silentTracks == [.call] }
        let status = await recorder.currentStatus
        XCTAssertFalse(status.call.hasHeardSound)
        XCTAssertEqual(status.call.state, .recording)
        await recorder.stop()
    }

    func testAPauseLeavesNoHoleInTheTime() async throws {
        let recorder = MeetingRecorder(environment: environment())
        try await recorder.start(folder: folder, captureCallAudio: false)
        await eventually { await recorder.currentStatus.elapsed > 0.5 }
        await recorder.pause()
        let paused = await recorder.currentStatus
        XCTAssertEqual(paused.phase, .paused)
        try await Task.sleep(nanoseconds: 700_000_000)
        let later = await recorder.currentStatus
        XCTAssertEqual(later.elapsed, paused.elapsed, accuracy: 0.001)
        await recorder.resume()
        await eventually { await recorder.currentStatus.elapsed > paused.elapsed + 0.5 }
        let result = await recorder.stop()
        XCTAssertEqual(result.micPieces.count, 2)
        let second = try XCTUnwrap(result.micPieces.last)
        XCTAssertEqual(second.startOffset, paused.elapsed, accuracy: 0.2)
        XCTAssertLessThan(result.duration, paused.elapsed + 1.2)
    }

    func testSendsStatusesSeveralTimesASecond() async throws {
        let recorder = MeetingRecorder(environment: environment())
        let stream = await recorder.statusUpdates()
        try await recorder.start(folder: folder, captureCallAudio: false)
        var loudest: Float = 0
        var count = 0
        for await status in stream where status.phase == .recording {
            count += 1
            loudest = max(loudest, status.microphone.level)
            if count == 20 { break }
        }
        XCTAssertEqual(loudest, 0.83, accuracy: 0.05)
        await recorder.stop()
    }

    func testStoppingWhileThePermissionQuestionIsOpen() async throws {
        let answer = Collector<Bool>()
        var environment = environment()
        environment.askForMicrophone = {
            while answer.values.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
            return true
        }
        let recorder = MeetingRecorder(environment: environment)
        let folder = try XCTUnwrap(folder)
        let start = Task { try await recorder.start(folder: folder, captureCallAudio: true) }
        await eventually { await recorder.currentStatus.phase == .starting }
        let result = await recorder.stop()
        XCTAssertTrue(result.isEmpty)
        answer.add(true)
        do {
            try await start.value
            XCTFail("The start should have been cancelled")
        } catch { XCTAssertTrue(error is CancellationError) }
        let phase = await recorder.currentStatus.phase
        XCTAssertEqual(phase, .idle)
    }

    private func assertThrows(
        _ expected: RecorderError, line: UInt = #line, _ body: () async throws -> Void
    ) async {
        do {
            try await body()
            XCTFail("Nothing was thrown", line: line)
        } catch { XCTAssertEqual(error as? RecorderError, expected, line: line) }
    }
}
