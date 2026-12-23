import XCTest
@testable import AssistantCore
@testable import MeetingKit
@testable import PersonAssistant

/// A recorder without devices. It leaves real sound files, as the real one does.
private actor FakeCapture: MeetingCapture {
    var startProblem: Error?
    let write: @Sendable (URL) throws -> RecordingResult
    private var folder: URL?
    init(startProblem: Error? = nil, write: @escaping @Sendable (URL) throws -> RecordingResult) { self.startProblem = startProblem; self.write = write }

    func start(folder: URL, captureCallAudio: Bool) async throws {
        if let startProblem { throw startProblem }
        self.folder = folder
    }
    func fix() { startProblem = nil }
    func stop() async -> RecordingResult {
        defer { folder = nil }
        return folder.flatMap { try? write($0) } ?? RecordingResult(micPieces: [], callPieces: [], duration: 0)
    }
    func pause() async {}
    func resume() async {}
    func statusUpdates() async -> AsyncStream<RecorderStatus> {
        AsyncStream { $0.yield(RecorderStatus(phase: .recording, elapsed: 3)) }
    }
}

private final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    var isOn: Bool { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
}

@MainActor
final class RecorderModelTests: AssistantTestCase {
    private let hasModel = Switch(true)
    private let speechFails = Switch(false)
    private let browser = MicApp(name: "Browser", bundleID: "browser", pid: 1)
    private var events: AsyncStream<MicEvent>.Continuation?
    private var ignored: Set<String> = []

    private func make(_ capture: FakeCapture? = nil) throws -> RecorderModel {
        let hasModel = hasModel, speechFails = speechFails
        let recording = try writeRecording(to: root.appendingPathComponent("fixture"), pieces: [(.microphone, at: 0, seconds: 2), (.call, at: 0, seconds: 2)])
        let capture = capture ?? FakeCapture { folder in
            for piece in recording.micPieces + recording.callPieces {
                try FileManager.default.copyItem(at: piece.url, to: folder.appendingPathComponent(piece.url.lastPathComponent))
            }
            return try RecordingResult.recover(from: folder)
        }
        let (stream, continuation) = AsyncStream.makeStream(of: MicEvent.self)
        events = continuation
        return RecorderModel(assistant: assistant, tools: RecorderTools(
            capture: capture, watch: { _ in (stream, NSObject()) }, isInstalled: { _ in hasModel.isOn }, download: { _, _ in hasModel.isOn = true },
            transcribe: { audio, _, progress in
                if speechFails.isOn { throw AssistantError("The model broke.") }
                progress(SpeechProgress(stage: .transcribing, fraction: 0.5))
                guard case .tracks(let found) = audio, !found.isEmpty else { return [SpokenSegment(start: 0, end: 4, text: "From a file", track: .call, speaker: "Speaker")] }
                return [SpokenSegment(start: 0, end: 1, text: "Move 12 orders", track: .call, speaker: "Caller"),
                        SpokenSegment(start: 1, end: 2, text: "Okay", track: .microphone, speaker: "You")]
            },
            unload: {}, showPanel: { _, _ in }))
    }
    private func onlyMeeting() throws -> Meeting { try XCTUnwrap(assistant.store.meetings().first) }
    private func audio(of meeting: Meeting) throws -> URL { assistant.paths.absolute(try XCTUnwrap(meeting.audioFolder)) }

    func testARecordingBecomesText() async throws {
        let recorder = try make()
        recorder.start()
        XCTAssertTrue(recorder.isBusy)
        XCTAssertEqual(try onlyMeeting().state, .recording, "Saved before anything is recorded")
        await eventually { recorder.status.phase == .recording }
        await recorder.stop()
        XCTAssertFalse(recorder.isBusy)
        try await eventually { try onlyMeeting().state == .ready }
        let meeting = try onlyMeeting()
        XCTAssertEqual(meeting.duration, 2, accuracy: 0.2)
        XCTAssertNil(meeting.problem)
        XCTAssertEqual(try assistant.store.segments(of: meeting.id).map(\.speaker), ["Caller", "You"])
    }

    func testAFailedStartIsToldAndCanBeTriedAgain() async throws {
        let recording = try writeRecording(to: root.appendingPathComponent("other"), pieces: [(.microphone, at: 0, seconds: 1)])
        let capture = FakeCapture(startProblem: RecorderError.microphoneRefused) { folder in
            try FileManager.default.copyItem(at: recording.micPieces[0].url, to: folder.appendingPathComponent(recording.micPieces[0].url.lastPathComponent))
            return try RecordingResult.recover(from: folder)
        }
        let recorder = try make(capture)
        recorder.start()
        try await eventually { try onlyMeeting().state == .failed }
        XCTAssertEqual(try onlyMeeting().problem, RecorderError.microphoneRefused.localizedDescription)
        XCTAssertFalse(recorder.isBusy)
        await capture.fix()
        recorder.recordAgain(try onlyMeeting().id)
        XCTAssertTrue(recorder.isBusy)
        try await Task.sleep(for: .milliseconds(50))
        await recorder.stop()
        try await eventually { try onlyMeeting().state == .ready }
        XCTAssertEqual(try assistant.store.meetings().count, 1)
    }

    func testAProblemWithTheTextKeepsTheSound() async throws {
        speechFails.isOn = true
        let recorder = try make()
        recorder.start()
        try await Task.sleep(for: .milliseconds(50))
        await recorder.stop()
        try await eventually { try onlyMeeting().problem == "The model broke." }
        let meeting = try onlyMeeting()
        XCTAssertEqual(meeting.state, .recorded)
        XCTAssertFalse(try RecordingResult.recover(from: audio(of: meeting)).isEmpty)
        speechFails.isOn = false
        recorder.speech.toText(meeting.id)
        try await eventually { try onlyMeeting().state == .ready }
    }

    func testARecordingWaitsForTheModel() async throws {
        hasModel.isOn = false
        let recorder = try make()
        recorder.start()
        try await Task.sleep(for: .milliseconds(50))
        await recorder.stop()
        XCTAssertEqual(try onlyMeeting().state, .recorded)
        XCTAssertNil(try onlyMeeting().problem)
        XCTAssertFalse(recorder.speech.isModelReady)
        recorder.speech.startDownload()
        try await eventually { try onlyMeeting().state == .ready }
        XCTAssertTrue(recorder.speech.isModelReady)
    }

    func testARecordingCutOffByACrashIsFinishedAtTheNextLaunch() async throws {
        let begun = try assistant.beginMeeting(title: "Call", appName: "", projects: [])
        _ = try writeRecording(to: audio(of: begun), pieces: [(.microphone, at: 0, seconds: 3)])
        await assistant.open()
        XCTAssertEqual(try onlyMeeting().problem, SpeechWork.cutOff, "The app looks for the core's own words")
        let recorder = try make()
        recorder.launch()
        try await eventually { try onlyMeeting().state == .ready }
        XCTAssertEqual(try onlyMeeting().duration, 3, accuracy: 0.2)
    }

    func testACrashBeforeAnySoundIsSaidPlainly() async throws {
        _ = try assistant.beginMeeting(title: "Call", appName: "", projects: [])
        await assistant.open()
        let recorder = try make()
        recorder.launch()
        try await eventually { try onlyMeeting().state == .failed }
    }

    func testQuittingSavesTheRecordingAndStartsNothing() async throws {
        let recorder = try make()
        recorder.start()
        try await Task.sleep(for: .milliseconds(50))
        await recorder.stopForQuit()
        let meeting = try onlyMeeting()
        XCTAssertEqual(meeting.state, .recorded)
        XCTAssertNil(meeting.problem, "So the next launch goes on by itself")
        XCTAssertFalse(recorder.isBusy)
    }

    func testACallIsOfferedAndThenRecordedUnderItsName() async throws {
        let model = AppModel(assistant: assistant), recorder = try make()
        recorder.model = model
        recorder.launch()
        events?.yield(.started(browser))
        await eventually { recorder.offered == self.browser }
        recorder.start()
        XCTAssertNil(recorder.offered)
        XCTAssertEqual(try onlyMeeting().title, "Call in Browser")
        events?.yield(.stopped(browser))
        await eventually { recorder.hasCallEnded }
        XCTAssertTrue(recorder.isBusy, "In ask mode only the user stops it")
        XCTAssertNil(recorder.stopsAt)
        await recorder.stop()
    }

    func testAnAutomaticRecordingStopsByItself() async throws {
        var settings = AppSettings()
        settings.meetingOffer = .automatic
        try assistant.store.saveSetting("app", settings)
        let model = AppModel(assistant: assistant), recorder = try make()
        recorder.model = model
        recorder.patience = .milliseconds(150)
        recorder.launch()
        events?.yield(.started(browser))
        await eventually { recorder.isBusy }
        events?.yield(.stopped(browser))
        await eventually { recorder.hasCallEnded }
        events?.yield(.started(browser))
        await eventually { !recorder.hasCallEnded }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertTrue(recorder.isBusy, "The call came back, so it goes on")
        events?.yield(.stopped(browser))
        await eventually { !recorder.isBusy }
        try await eventually { try onlyMeeting().state == .ready }
    }

    func testAnAudioFileBecomesAMeeting() async throws {
        let recorder = try make()
        let file = root.appendingPathComponent("Standup call.m4a")
        try Data("sound".utf8).write(to: file)
        let id = try await recorder.add(file)
        try await eventually { try onlyMeeting().state == .ready }
        XCTAssertEqual(try onlyMeeting().title, "Standup call")
        XCTAssertEqual(try assistant.store.segments(of: id).map(\.text), ["From a file"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path), "The original stays")
    }

    func testAVoiceNoteBecomesTextOrSaysWhatIsMissing() async throws {
        let recorder = try make(), file = root.appendingPathComponent("note.ogg")
        let text = try await recorder.text(fromVoiceNote: file)
        XCTAssertEqual(text, "From a file")
        hasModel.isOn = false
        do {
            _ = try await recorder.text(fromVoiceNote: file)
            XCTFail("It should have thrown")
        } catch { XCTAssertTrue(error.localizedDescription.contains("speech model"), error.localizedDescription) }
    }

    func testJobsRunOneAfterTheOther() async throws {
        let line = OneAtATime()
        var order: [Int] = []
        async let first: Void = line.run { try await Task.sleep(for: .milliseconds(60)); order.append(1) }
        try await Task.sleep(for: .milliseconds(10))
        async let second: Void = line.run { order.append(2) }
        _ = try await (first, second)
        XCTAssertEqual(order, [1, 2])
        do { try await line.run { throw AssistantError("No") } } catch {}
        try await line.run { order.append(3) }
        XCTAssertEqual(order, [1, 2, 3], "One failure doesn't hold up the rest")
    }
}
