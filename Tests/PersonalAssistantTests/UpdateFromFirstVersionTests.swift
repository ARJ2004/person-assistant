import XCTest
@testable import AssistantCore
@testable import MeetingKit
@testable import PersonalAssistant

/// Models on a made-up disk, with a network and a speech engine that do what the test says.
private final class ModelShelf: @unchecked Sendable {
    enum Mode { case works, stopsAfterOne, offline, full }
    struct Job: Equatable { var model: String, with: [String], words: [String] }

    private let lock = NSLock()
    private var installed: Set<String>, mode = Mode.works, hangs = false, asked: [String] = [], heard: [Job] = []
    init(_ installed: Set<String>) { self.installed = installed }

    func set(_ mode: Mode) { lock.withLock { self.mode = mode } }
    /// Speech to text stays in its second pass until it's stopped.
    func hang(_ value: Bool) { lock.withLock { hangs = value } }
    var here: Set<String> { lock.withLock { installed } }
    var fetched: [String] { lock.withLock { asked } }
    var jobs: [Job] { lock.withLock { heard } }

    func has(_ model: SpeechModel) -> Bool { model.parts.allSatisfy { here.contains($0.id) } }
    func ready(_ model: SpeechModel) -> [SpeechModel] { model.parts.compactMap { part in ([part] + part.older).first(where: has) } }

    func fetch(_ model: SpeechModel, _ progress: @Sendable (ModelDownloadProgress) -> Void) async throws {
        for part in model.parts where !has(part) {
            let mode = lock.withLock { self.mode }
            if mode == .offline { throw URLError(.notConnectedToInternet) }
            if mode == .full { throw ModelStoreError.noSpace(needed: 2_200_000_000) }
            lock.withLock { asked.append(part.id) }
            progress(ModelDownloadProgress(received: 1, total: 2))
            lock.withLock { _ = installed.insert(part.id) }
            if mode == .stopsAfterOne { try await Task.sleep(for: .seconds(60)) }
        }
    }

    func transcribe(_ model: SpeechModel, _ words: [String], _ progress: @Sendable (SpeechProgress) -> Void) async throws -> [SpokenSegment] {
        let parts = ready(model)
        let hangs = lock.withLock { heard.append(Job(model: model.id, with: parts.map(\.id), words: words)); return self.hangs }
        progress(SpeechProgress(stage: .transcribing, fraction: 0.7, pass: 2, passes: 2))
        if hangs { try await Task.sleep(for: .seconds(60)) }
        guard parts.count == 2 else { return [SpokenSegment(start: 0, end: 4, text: "nan ka add isi vah", track: .call, speaker: "Caller")] }
        return [
            SpokenSegment(start: 0, end: 4, text: "Please add this patch date to the order page", track: .call, speaker: "Caller 1", otherText: "Please add dispatch date to the order page"),
            SpokenSegment(start: 5, end: 8, text: "Okay, we will add an export button too", track: .microphone, speaker: "You"),
            SpokenSegment(start: 10, end: 14, text: "Close the invoice by 16 January", track: .call, speaker: "Caller 1", otherText: "Close the invoice by 15 January")
        ]
    }
}

/// Answers like `ScriptedEngine`, and can leave one kind of run hanging until the app stops it.
private final class HeldEngine: Engine, @unchecked Sendable {
    let id = EngineID.claudeCode, script = ScriptedEngine()
    private let lock = NSLock()
    private var held: String?
    func hold(_ words: String?) { lock.withLock { held = words } }

    func probe() async -> EngineProbe { await script.probe() }
    func launch(_ spec: RunSpec, folder: URL, probe: EngineProbe) async throws -> RunHandle {
        let isHeld = lock.withLock { held.map { spec.prompt.contains($0) } ?? false }, handle = try await script.launch(spec, folder: folder, probe: probe)
        guard isHeld else { return handle }
        let (events, continuation) = AsyncStream.makeStream(of: RunEvent.self)
        return RunHandle(process: nil, events: events) { continuation.finish() }
    }
    func reattach(_ spec: RunSpec, folder: URL, process: ProcessMark?) async -> RunHandle? { nil }
    func canResume(_ conversation: String) async -> Bool { await script.canResume(conversation) }
    func forget(_ conversation: String) async {}
}

/// What somebody with 0.1.1 goes through: its data and its one speech model, a poor text with a request already kept from it, the
/// update, words, the download, the new text, its correction and the requests. With a quit in every step.
@MainActor
final class UpdateFromFirstVersionTests: AssistantTestCase {
    private static let correcting = "numbered lines of a call", finding = "what was said in a client meeting"
    private let shelf = ModelShelf(["hinglish", "speakers"]), engine = HeldEngine()
    private var data: URL!, model: AppModel!, app: Assistant!

    /// Called by each test. An override of the async `setUp` that calls the one above it ends in a crash inside Swift 6.1's runtime.
    private func makeOldData() throws {
        data = root.appendingPathComponent("first-version", isDirectory: true)
        let paths = try AppPaths(root: data)
        _ = try writeRecording(to: data.appendingPathComponent("meetings/m"), pieces: [(.microphone, at: 0, seconds: 2), (.call, at: 0, seconds: 2)])
        _ = try writeRecording(to: data.appendingPathComponent("meetings/new"), pieces: [(.call, at: 0, seconds: 2)])
        let database = try Database(url: paths.database)
        // The first step of the schema is what 0.1.1 made.
        try Schema.migrate(database, backupFolder: nil, steps: [Schema.steps[0]])
        try database.script("""
            INSERT INTO project (id, name, words, created_at) VALUES ('p', 'Orders Portal', 'orders', 1);
            INSERT INTO meeting (id, title, state, audio_folder, duration, started_at, ended_at) VALUES ('m', 'Weekly call', 'sorted', 'meetings/m', 14, 1000, 2000);
            INSERT INTO meeting (id, title, state, audio_folder, duration, started_at, ended_at) VALUES ('new', 'Short call', 'recorded', 'meetings/new', 2, 3000, 4000);
            INSERT INTO meeting_project (meeting_id, project_id, position) VALUES ('m', 'p', 0);
            INSERT INTO segment (id, meeting_id, starts, ends, speaker, text) VALUES ('s1', 'm', 0, 4, 'Meera', 'nan');
            INSERT INTO segment (id, meeting_id, starts, ends, speaker, text) VALUES ('s2', 'm', 5, 8, 'You', 'Okay we will add an export button too');
            INSERT INTO segment (id, meeting_id, starts, ends, speaker, text) VALUES ('s3', 'm', 10, 14, 'Meera', 'Clothes the in voice');
            INSERT INTO request (id, project_id, title, state, created_at, updated_at) VALUES ('r', 'p', 'Add an export button', 'draft', 1, 1);
            INSERT INTO heard_request (id, meeting_id, project_id, title, summary, quote, speaker, starts, state, request_id)
              VALUES ('h1', 'm', 'p', 'Add an export button', 'A button', 'add an export button too', 'You', 5, 'kept', 'r');
            INSERT INTO heard_request (id, meeting_id, project_id, title, summary, quote, speaker, starts, state) VALUES ('h2', 'm', 'p', 'Clothes', 'Unclear', 'Clothes the in voice', 'Meera', 10, 'open');
            """)
        try database.run("INSERT INTO setting (key, value_json) VALUES ('app', ?)", [.text(#"{"engine":"claude_code","finishedFirstStart":true,"meetingOffer":"off","speechModelID":"hinglish"}"#)])
        engine.script.play([
            (Self.correcting, try JSON.encode(CorrectionOutput(fixes: [
                .init(line: 1, changes: [.init(heard: "this patch", meant: "dispatch", sure: true, why: "A word of the project")]),
                .init(line: 3, changes: [.init(heard: "16 January", meant: "15 January", sure: true, why: "The second version has it")])], unclear: []))),
            (Self.finding, try JSON.encode(FoundRequests(requests: [
                .init(title: "Show the dispatch date", summary: "On the order page", quote: "add dispatch date to the order page", line: 1),
                .init(title: "Add an export button", summary: "The same as before", quote: "we will add an export button too", line: 2)])))
        ])
    }

    private func launch() async throws {
        app = try Assistant(paths: AppPaths(root: data), engines: [engine], secrets: MemorySecrets())
        await app.open()
        let shelf = shelf
        model = AppModel(assistant: app, tools: RecorderTools(
            capture: MeetingRecorder(), watch: { _ in (AsyncStream { _ in }, NSObject()) }, isInstalled: { shelf.has($0) }, ready: { shelf.ready($0) },
            download: { try await shelf.fetch($0, $1) }, transcribe: { try await shelf.transcribe($1, $2, $3) }, unload: {}, showPanel: { _, _ in }))
        model.recorder.launch()
    }
    /// As the app does it when the user presses Quit.
    private func quit() async {
        guard let model else { return }
        await model.recorder.stopForQuit()
        await model.settingsSaved()
        await app.prepareToQuit()
        self.model = nil
        app = nil
    }
    private var speech: SpeechWork { model.recorder.speech }
    private func meeting(_ id: RowID = "m") throws -> Meeting { try XCTUnwrap(try app.store.meeting(id)) }
    private func texts() throws -> [String] { try app.store.segments(of: "m").map(\.text) }
    private func prompts(_ words: String) -> Int { engine.script.prompts.filter { $0.contains(words) }.count }
    private static let old = ["nan", "Okay we will add an export button too", "Clothes the in voice"]

    func testTheWholeWayWithAQuitInEveryStep() async throws {
        try makeOldData()
        try await launch()
        // Right after the update: nothing is lost and nothing starts by itself, and what's here still does its work.
        XCTAssertEqual(speech.chosen, .best)
        XCTAssertEqual(speech.standIn, .hinglish)
        XCTAssertEqual(speech.missing.map(\.id), ["multilingual", "hinglish-apex"])
        try await eventually { try meeting("new").state == .ready }
        XCTAssertEqual(shelf.jobs, [.init(model: "best", with: ["hinglish"], words: [])], "The pair is asked for, and the older model does it until then")
        XCTAssertEqual(try meeting("new").textSetup?.model, "hinglish")
        XCTAssertEqual(shelf.fetched, [], "1.47 GB are never downloaded without being asked for")
        XCTAssertEqual(try texts(), Self.old)
        XCTAssertTrue(speech.hasOlderText(try meeting()))
        XCTAssertTrue(speech.whatToDownload.contains("630 MB to hear English"), speech.whatToDownload)

        // Words, then the one button. Quit in the middle of the download.
        try app.setSpeechWords(["dispatch", "Meera"], of: "p")
        shelf.set(.stopsAfterOne)
        speech.textAgain("m", better: true)
        await eventually { self.shelf.here.contains("multilingual") }
        XCTAssertTrue(speech.isWaitingForDownload(try meeting()))
        speech.queueWaiting()
        XCTAssertNil(speech.jobs["m"], "It waits for the whole pair")
        await quit()
        XCTAssertEqual(shelf.fetched, ["multilingual"])

        // The next launch goes on with the download by itself, and only with what's missing. Quit in the second pass.
        shelf.set(.works)
        shelf.hang(true)
        try await launch()
        XCTAssertEqual(try texts(), Self.old)
        await eventually { self.shelf.jobs.count == 2 }
        await eventually { self.speech.jobs["m"]?.fraction == 0.7 }
        XCTAssertEqual(speech.jobs["m"]?.words, "Second pass: listening again to the parts in Hindi")
        XCTAssertEqual(shelf.fetched, ["multilingual", "hinglish-apex"])
        XCTAssertEqual(shelf.jobs[1], .init(model: "best", with: ["multilingual", "hinglish-apex"], words: ["dispatch", "Meera"]))
        XCTAssertFalse(model.settings.isGettingSpeechModel)
        XCTAssertNil(model.settings.speechModelBefore)
        await quit()

        // Quit in the middle of the correction.
        shelf.hang(false)
        engine.hold(Self.correcting)
        try await launch()
        try await eventually { try meeting().state == .correcting && prompts(Self.correcting) == 1 }
        XCTAssertEqual(try texts().first, "Please add this patch date to the order page", "The new text took the place of the old one")
        XCTAssertNil(try meeting().textAgain)
        await quit()

        // Quit in the middle of the search for requests.
        engine.hold(Self.finding)
        try await launch()
        try await eventually { try meeting().state == .finding && prompts(Self.finding) == 1 }
        await quit()

        engine.hold(nil)
        try await launch()
        try await eventually(within: 10) { try meeting().state == .sorted }
        let lines = try app.store.segments(of: "m")
        XCTAssertEqual(lines.map(\.text), ["Please add dispatch date to the order page", "Okay, we will add an export button too", "Close the invoice by 15 January"])
        XCTAssertEqual(lines.map(\.heardText), ["Please add this patch date to the order page", nil, "Close the invoice by 16 January"])
        XCTAssertEqual(lines.map(\.otherText), ["Please add dispatch date to the order page", nil, "Close the invoice by 15 January"], "Kept through saving and correcting")
        XCTAssertEqual(lines.map(\.unclear), [nil, nil, "First heard as \"16 January\""], "A date that changed is for the user to check")
        XCTAssertEqual(lines.map(\.speaker), ["Meera", "You", "Meera"], "Names stay with their voices")
        let heard = try app.store.heardRequests(of: "m")
        XCTAssertEqual(heard.filter { $0.state == .kept }.map(\.requestID), ["r"], "What was kept stays with its request")
        XCTAssertEqual(heard.filter { $0.state == .open }.map(\.title), ["Show the dispatch date"], "Found once, and the kept one isn't listed again")
        XCTAssertEqual(try app.store.attention().filter { $0.kind == .heardRequests }.count, 1)
        XCTAssertEqual(try app.store.requests().count, 1)

        // Nothing is left to offer, and the older model is still there for the user to delete.
        XCTAssertFalse(speech.hasOlderText(try meeting()))
        XCTAssertTrue(shelf.here.contains("hinglish"))
        XCTAssertEqual(shelf.jobs.count, 3, "One try was cut off by the quit")
        XCTAssertTrue(FileManager.default.fileExists(atPath: data.appendingPathComponent("backups/before-version-\(Schema.steps.count).sqlite").path))
        await quit()
    }

    func testWithoutTheInternetNothingIsLostAndTheButtonStays() async throws {
        try makeOldData()
        try await launch()
        shelf.set(.offline)
        speech.textAgain("m", better: true)
        await eventually { if case .failed = self.speech.download { true } else { false } }
        XCTAssertEqual(speech.download, .failed(URLError(.notConnectedToInternet).localizedDescription))
        XCTAssertTrue(speech.isWaitingForDownload(try meeting()))
        XCTAssertEqual(try texts(), Self.old)
        XCTAssertEqual(try meeting().state, .sorted)
        // The internet is back.
        shelf.set(.works)
        speech.startDownload()
        try await eventually(within: 10) { try meeting().state == .sorted && meeting().textSetup?.model == "best" }
        XCTAssertEqual(try texts().first, "Please add dispatch date to the order page")
        await quit()
    }

    func testAFullDiskSaysWhatToDo() async throws {
        try makeOldData()
        try await launch()
        shelf.set(.full)
        speech.textAgain("m", better: true)
        await eventually { if case .failed = self.speech.download { true } else { false } }
        guard case .failed(let reason) = speech.download else { return XCTFail("\(speech.download)") }
        XCTAssertTrue(reason.contains("free space") && reason.contains("2.2 GB"), reason)
        XCTAssertEqual(try texts(), Self.old)
        XCTAssertEqual(speech.standIn, .hinglish, "What's here goes on working")
        speech.forgetTextAgain("m")
        XCTAssertNil(try meeting().textAgain)
        XCTAssertTrue(speech.hasOlderText(try meeting()), "It's offered again")
        await quit()
    }

    func testAStoppedDownloadWaitsForTheUser() async throws {
        try makeOldData()
        try await launch()
        shelf.set(.stopsAfterOne)
        speech.startDownload()
        await eventually { self.shelf.here.contains("multilingual") }
        speech.stopDownload()
        await eventually { self.speech.download == .none }
        await quit()
        shelf.set(.works)
        try await launch()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(shelf.fetched, ["multilingual"])
        XCTAssertEqual(speech.standIn, .hinglish, "The half that arrived already helps, and the older model does the rest")
        await quit()
    }

    func testKeepingTheOlderModel() async throws {
        try makeOldData()
        try await launch()
        try await eventually { try meeting("new").state == .ready }
        shelf.set(.offline)
        speech.textAgain("m", better: true)
        await eventually { if case .failed = self.speech.download { true } else { false } }
        speech.keepStandIn()
        XCTAssertEqual(speech.chosen, .hinglish)
        XCTAssertTrue(speech.missing.isEmpty)
        XCTAssertNil(try meeting().textAgain, "It waited for a model that isn't wanted any more")
        XCTAssertEqual(try texts(), Self.old)
        await quit()
        shelf.set(.works)
        try await launch()
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(speech.chosen, .hinglish)
        XCTAssertEqual(shelf.fetched, [])
        await quit()
    }
}
