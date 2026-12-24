import XCTest
@testable import AssistantCore
@testable import MeetingKit
@testable import PersonalAssistant

/// A recorder without devices. It leaves real sound files, as the real one does.
private actor FakeCapture: MeetingCapture {
    var startProblem: Error?
    let write: @Sendable (URL) throws -> RecordingResult
    private var folder: URL?
    private(set) var folders: [URL] = []
    private let status: Status
    init(startProblem: Error? = nil, status: Status = Status(), write: @escaping @Sendable (URL) throws -> RecordingResult) {
        self.startProblem = startProblem
        self.status = status
        self.write = write
    }

    func start(folder: URL, captureCallAudio: Bool) async throws {
        if let startProblem { throw startProblem }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        self.folder = folder
        folders.append(folder)
    }
    func fix() { startProblem = nil }
    func stop() async -> RecordingResult {
        defer { folder = nil }
        return folder.flatMap { try? write($0) } ?? RecordingResult(micPieces: [], callPieces: [], duration: 0)
    }
    func pause() async {}
    func resume() async {}
    func statusUpdates() async -> AsyncStream<RecorderStatus> {
        let status = status
        return AsyncStream { continuation in
            continuation.yield(status.value)
            status.changed = { continuation.yield($0) }
        }
    }
}

/// What the fake recorder says about itself.
private final class Status: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: RecorderStatus
    var changed: (@Sendable (RecorderStatus) -> Void)?
    init(_ value: RecorderStatus = RecorderStatus(phase: .recording, elapsed: 3)) { stored = value }
    var value: RecorderStatus {
        get { lock.withLock { stored } }
        set { lock.withLock { stored = newValue }; changed?(newValue) }
    }
    static func call(quietFor time: TimeInterval) -> RecorderStatus {
        RecorderStatus(phase: .recording, elapsed: 900, microphone: .init(state: .recording, hasHeardSound: true),
                       call: .init(state: .recording, hasHeardSound: true, quietFor: time))
    }
}

private final class Switch: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Bool
    init(_ value: Bool) { self.value = value }
    var isOn: Bool { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
}

private final class Log: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    func add(_ line: String) { lock.withLock { lines.append(line) } }
    var all: [String] { lock.withLock { lines } }
}

@MainActor
final class RecorderModelTests: AssistantTestCase {
    private let hasModel = Switch(true)
    /// Only the older of the two models is here, until the other one is downloaded.
    private let hasOnlyHinglish = Switch(false)
    private let downloaded = Log(), wordsGiven = Log()
    private let speechFails = Switch(false)
    private let browser = MicApp(name: "Browser", bundleID: "browser", pid: 1)
    private var events: AsyncStream<MicEvent>.Continuation?
    private var ignored: Set<String> = []

    private func make(_ capture: FakeCapture? = nil, status: Status = Status()) throws -> RecorderModel {
        let hasModel = hasModel, speechFails = speechFails, hasOnlyHinglish = hasOnlyHinglish, downloaded = downloaded, wordsGiven = wordsGiven
        let recording = try writeRecording(to: root.appendingPathComponent("fixture"), pieces: [(.microphone, at: 0, seconds: 2), (.call, at: 0, seconds: 2)])
        let capture = capture ?? FakeCapture(status: status) { folder in
            for piece in recording.micPieces + recording.callPieces {
                try FileManager.default.copyItem(at: piece.url, to: folder.appendingPathComponent(piece.url.lastPathComponent))
            }
            return try RecordingResult.recover(from: folder)
        }
        let (stream, continuation) = AsyncStream.makeStream(of: MicEvent.self)
        events = continuation
        return RecorderModel(assistant: assistant, tools: RecorderTools(
            capture: capture, watch: { _ in (stream, NSObject()) }, isInstalled: { hasModel.isOn && (!hasOnlyHinglish.isOn || $0 == .hinglish) },
            ready: { !hasModel.isOn ? [] : hasOnlyHinglish.isOn ? [.hinglish] : $0.parts },
            download: { model, _ in
                downloaded.add(model.id)
                hasModel.isOn = true
                hasOnlyHinglish.isOn = false
            },
            transcribe: { audio, model, words, progress in
                wordsGiven.add("\(model.id): \(words.joined(separator: ", "))")
                if speechFails.isOn { throw AssistantError("The model broke.") }
                progress(SpeechProgress(stage: .transcribing, fraction: 0.5))
                guard case .tracks(let found) = audio, !found.isEmpty else { return [SpokenSegment(start: 0, end: 4, text: "From a file", track: .call, speaker: "Speaker")] }
                return [SpokenSegment(start: 0, end: 1, text: "Move 12 orders", track: .call, speaker: "Caller"),
                        SpokenSegment(start: 1, end: 2, text: "Okay", track: .microphone, speaker: "You")]
            },
            unload: {}, playTestSound: { true }, showPanel: { _, _ in }))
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

    func testAnOlderModelWorksUntilTheNewOneIsHere() async throws {
        hasOnlyHinglish.isOn = true
        let recorder = try make()
        recorder.speech.refresh()
        XCTAssertEqual(recorder.speech.chosen, .best)
        XCTAssertEqual(recorder.speech.standIn, .hinglish)
        XCTAssertEqual(recorder.speech.usable, .best, "The transcriber is asked for the pair, and takes what's here of it")
        XCTAssertFalse(recorder.speech.missing.isEmpty)
        XCTAssertFalse(recorder.speech.missing.contains(.hinglish), "What's here isn't downloaded again")
        recorder.start()
        try await Task.sleep(for: .milliseconds(50))
        await recorder.stop()
        try await eventually { try onlyMeeting().state == .ready }
        XCTAssertEqual(try onlyMeeting().textSetup?.model, "hinglish")
        XCTAssertTrue(recorder.speech.hasOlderText(try onlyMeeting()), "The pair would hear more in the same sound")
        recorder.speech.startDownload()
        await eventually { recorder.speech.standIn == nil }
        XCTAssertFalse(downloaded.all.contains("hinglish"))
        XCTAssertTrue(recorder.speech.missing.isEmpty)
        recorder.speech.textAgain(try onlyMeeting().id, better: true)
        try await eventually { try onlyMeeting().textSetup?.model == "best" }
        XCTAssertFalse(recorder.speech.hasOlderText(try onlyMeeting()))
    }

    func testMakingATextAgainKeepsTheOldOneUntilTheNewOneIsComplete() async throws {
        let recorder = try make()
        recorder.start()
        try await Task.sleep(for: .milliseconds(50))
        await recorder.stop()
        try await eventually { try onlyMeeting().state == .ready }
        let id = try onlyMeeting().id
        XCTAssertFalse(recorder.speech.hasOlderText(try onlyMeeting()))
        try assistant.renameSpeaker("Caller", to: "Meera", in: id)
        let before = try assistant.store.segments(of: id)

        speechFails.isOn = true
        recorder.speech.textAgain(id)
        try await eventually { try onlyMeeting().textAgain?.problem == "The model broke." }
        XCTAssertEqual(try assistant.store.segments(of: id), before)
        XCTAssertEqual(try onlyMeeting().state, .ready)

        speechFails.isOn = false
        recorder.speech.textAgain(id)
        try await eventually { try onlyMeeting().textAgain == nil }
        let after = try assistant.store.segments(of: id)
        XCTAssertNotEqual(after.map(\.id), before.map(\.id), "It's a new text")
        XCTAssertEqual(after.map(\.speaker), ["Meera", "You"], "With the names of the old one")
    }

    func testATextThatWasBeingMadeAgainGoesOnAtTheNextLaunch() async throws {
        let recorder = try make()
        recorder.start()
        try await Task.sleep(for: .milliseconds(50))
        await recorder.stop()
        try await eventually { try onlyMeeting().state == .ready }
        let id = try onlyMeeting().id, before = try assistant.store.segments(of: id)
        // The app went away right after it was asked for.
        try assistant.beginTextAgain(of: id)
        await assistant.open()
        XCTAssertEqual(try onlyMeeting().state, .ready)
        XCTAssertEqual(try assistant.store.segments(of: id), before)
        let next = try make()
        next.launch()
        try await eventually { try onlyMeeting().textAgain == nil }
        XCTAssertNotEqual(try assistant.store.segments(of: id).map(\.id), before.map(\.id))
    }

    func testTheProjectsWordsReachTheModel() async throws {
        let folder = root.deletingLastPathComponent().appendingPathComponent("code-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let project = try assistant.addProject(name: "Orders Portal", folders: [folder])
        try assistant.setSpeechWords(["GRN", "dispatch"], of: project)
        let recorder = try make()
        _ = try await recorder.text(fromVoiceNote: root.appendingPathComponent("note.ogg"), project: project)
        _ = try await recorder.text(fromVoiceNote: root.appendingPathComponent("note.ogg"))
        XCTAssertEqual(wordsGiven.all, ["best: GRN, dispatch", "best: "])
        XCTAssertTrue(try assistant.store.meetings().isEmpty)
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

    private func automatic(_ recorder: RecorderModel) throws -> AppModel {
        var settings = AppSettings()
        settings.meetingOffer = .automatic
        try assistant.store.saveSetting("app", settings)
        let model = AppModel(assistant: assistant)
        recorder.model = model
        recorder.patience = .milliseconds(150)
        recorder.launch()
        return model
    }

    /// A muted user's app can let go of the microphone while the others talk on.
    func testAnAutomaticRecordingGoesOnWhileTheCallIsHeard() async throws {
        let status = Status(Status.call(quietFor: 0)), recorder = try make(status: status)
        let model = try automatic(recorder)
        events?.yield(.started(browser))
        await eventually { recorder.isBusy && recorder.status.call.hasHeardSound }
        events?.yield(.stopped(browser))
        await eventually { recorder.hasCallEnded }
        try await Task.sleep(for: .milliseconds(600))
        XCTAssertTrue(recorder.isBusy, "Others are still talking")
        status.value = Status.call(quietFor: 5)
        await eventually { !recorder.isBusy }
        withExtendedLifetime(model) {}
    }

    func testARecordingByHandIsNeverStoppedByItself() async throws {
        let recorder = try make(), model = try automatic(recorder)
        recorder.start()
        events?.yield(.started(browser))
        events?.yield(.stopped(browser))
        await eventually { recorder.hasCallEnded }
        XCTAssertNil(recorder.stopsAt)
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertTrue(recorder.isBusy, "A short voice message in another app doesn't end a meeting in a room")
        await recorder.stop()
        withExtendedLifetime(model) {}
    }

    func testStoppingInTheMiddleOfACallDoesNotStartItAgain() async throws {
        let recorder = try make(), model = try automatic(recorder)
        events?.yield(.started(browser))
        await eventually { recorder.isBusy }
        await recorder.stop()
        events?.yield(.started(browser))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertFalse(recorder.isBusy)
        XCTAssertNil(recorder.offered)
        withExtendedLifetime(model) {}
    }

    func testACallThatStartedDuringAnotherIsRecordedNext() async throws {
        let recorder = try make(), model = try automatic(recorder)
        events?.yield(.started(browser))
        await eventually { recorder.isBusy }
        let first = recorder.recordingID
        events?.yield(.started(MicApp(name: "Other", bundleID: "other", pid: 2)))
        events?.yield(.stopped(browser))
        await eventually { recorder.recordingID != nil && recorder.recordingID != first }
        XCTAssertEqual(recorder.meeting?.title, "Call in Other")
        await recorder.stop()
        withExtendedLifetime(model) {}
    }

    func testAVeryLongSilenceIsAskedAboutOnce() async throws {
        let status = Status(Status.call(quietFor: 0)), recorder = try make(status: status)
        recorder.start()
        await eventually { recorder.status.call.hasHeardSound }
        status.value = Status.call(quietFor: RecorderModel.longQuiet)
        await eventually { recorder.hasCallEnded }
        XCTAssertNil(recorder.stopsAt, "Only asked")
        recorder.keepRecording()
        status.value = Status.call(quietFor: RecorderModel.longQuiet + 1)
        try await Task.sleep(for: .milliseconds(80))
        XCTAssertFalse(recorder.hasCallEnded)
        await recorder.stop()
    }

    func testATrySaysWhatWasHeardAndLeavesNothing() async throws {
        let status = Status(Status.call(quietFor: 0)), recording = try writeRecording(to: root.appendingPathComponent("try"), pieces: [(.microphone, at: 0, seconds: 1)])
        let capture = FakeCapture(status: status) { _ in recording }
        let recorder = try make(capture)
        recorder.trialLength = .milliseconds(100)
        recorder.tryRecording()
        XCTAssertTrue(recorder.isTrying)
        await eventually { !recorder.isTrying }
        guard case .done(.checked(let check, hadSound: true)) = recorder.trial else { return XCTFail("\(String(describing: recorder.trial))") }
        XCTAssertEqual(check.microphone, .heard)
        guard case .unavailable = check.call else { return XCTFail("No file, so not recorded") }
        XCTAssertTrue(try assistant.store.meetings().isEmpty)
        let used = await capture.folders
        XCTAssertEqual(used.count, 1)
        XCTAssertFalse(used.contains { FileManager.default.fileExists(atPath: $0.path) })
        recorder.closeTrial()
        XCTAssertNil(recorder.trial)
    }

    func testARealCallCutsATryShort() async throws {
        let recorder = try make()
        recorder.trialLength = .seconds(30)
        recorder.tryRecording()
        try await Task.sleep(for: .milliseconds(100))
        recorder.start()
        XCTAssertNil(recorder.trial)
        try await Task.sleep(for: .milliseconds(200))
        await recorder.stop()
        try await eventually { try onlyMeeting().state == .ready }
        XCTAssertFalse(recorder.isTrying)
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
