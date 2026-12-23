@testable import AssistantCore
import XCTest

/// What the user does in the short moments when the queue is waiting for something. An engine that does nothing by
/// itself holds each of those moments open for as long as the test needs.
final class RaceTests: XCTestCase {
    private final class HeldEngine: Engine, @unchecked Sendable {
        let id = EngineID.claudeCode
        private let lock = NSLock()
        private var held: [String: CheckedContinuation<Void, Never>] = [:]
        private var holds: Set<String> = []
        private var runs: [(spec: RunSpec, events: AsyncStream<RunEvent>.Continuation)] = []
        private var stops = 0

        var launched: [RunSpec] { lock.withLock { runs.map(\.spec) } }
        var stopCount: Int { lock.withLock { stops } }
        func hold(_ moment: String) { lock.withLock { _ = holds.insert(moment) } }
        func isHeld(_ moment: String) -> Bool { lock.withLock { held[moment] != nil } }
        func release(_ moment: String) {
            let waiting = lock.withLock { () -> CheckedContinuation<Void, Never>? in
                holds.remove(moment)
                return held.removeValue(forKey: moment)
            }
            waiting?.resume()
        }
        private func pass(_ moment: String) async {
            await withCheckedContinuation { continuation in
                let waits = lock.withLock { () -> Bool in
                    guard holds.contains(moment) else { return false }
                    held[moment] = continuation
                    return true
                }
                if !waits { continuation.resume() }
            }
        }
        /// Ends a run the way the engine would.
        func end(_ index: Int, _ outcome: RunOutcome) {
            let events = lock.withLock { runs[index].events }
            events.yield(.finished(outcome))
            events.finish()
        }

        func probe() async -> EngineProbe {
            await pass("probe")
            return EngineProbe(program: URL(fileURLWithPath: "/x"), version: "2.1.357", fit: .tested, signIn: .subscription(expires: nil))
        }
        func launch(_ spec: RunSpec, folder: URL, probe: EngineProbe) async throws -> RunHandle {
            await pass("launch")
            let (events, continuation) = AsyncStream.makeStream(of: RunEvent.self)
            lock.withLock { runs.append((spec, continuation)) }
            return RunHandle(process: nil, events: events, stop: { [self] in
                lock.withLock { stops += 1 }
                continuation.yield(.finished(.stopped))
                continuation.finish()
            })
        }
        func reattach(_ spec: RunSpec, folder: URL, process: ProcessMark?) async -> RunHandle? { nil }
        func canResume(_ conversation: String) async -> Bool { await pass("canResume"); return true }
        func forget(_ conversation: String) async {}
    }

    private var base: URL!
    private var engine: HeldEngine!
    private var assistant: Assistant!

    override func setUp() async throws {
        try await super.setUp()
        base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("race-\(newID())")
        try FileManager.default.createDirectory(at: base.appendingPathComponent("code"), withIntermediateDirectories: true)
        engine = HeldEngine()
        assistant = try Assistant(paths: AppPaths(root: base.appendingPathComponent("data")), engines: [engine])
        await assistant.open()
    }
    override func tearDown() async throws {
        for moment in ["probe", "launch", "canResume"] { engine.release(moment) }
        await assistant.prepareToQuit()
        assistant = nil
        try? FileManager.default.removeItem(at: base)
        try await super.tearDown()
    }

    private func wait(_ what: String, line: UInt = #line, until isTrue: () throws -> Bool) async throws {
        let deadline = Date().addingTimeInterval(10)
        while try !isTrue() {
            if Date() > deadline { XCTFail("Waited too long for \(what)", line: line); throw TestApp.GaveUp(what: what) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
    /// A started request whose sort step hasn't been launched yet, or has.
    private func start() async throws -> RowID {
        let project = try assistant.addProject(name: "Orders Portal", folders: [base.appendingPathComponent("code")])
        let id = try assistant.saveDraft(nil, text: "Hello", project: project, sender: "", channel: "", receivedAt: nil)
        try await assistant.start(id)
        return id
    }
    private func runs(_ id: RowID) throws -> [RunState] { try assistant.store.runs(of: id).map(\.state) }
    private func settled() async throws {
        let deadline = Date().addingTimeInterval(10)
        while await assistant.activeRuns > 0, Date() < deadline { try await Task.sleep(for: .milliseconds(5)) }
    }

    /// Takes a request to the point where its gather step is about to continue a conversation.
    private func reachResume() async throws -> RowID {
        let id = try await start()
        try await wait("the sort") { engine.launched.count == 1 }
        engine.hold("canResume")
        engine.end(0, .answer(Answers.sort()))
        try await wait("the look for a conversation") { engine.isHeld("canResume") }
        return id
    }

    func testStopAndTryAgainWhileTheQueueLooksForAConversation() async throws {
        let id = try await reachResume()
        try await assistant.stop(id)
        XCTAssertEqual(try runs(id), [.succeeded, .cancelled])
        try await assistant.retry(id)
        engine.release("canResume")
        try await wait("the new run") { engine.launched.count == 2 }
        try await Task.sleep(for: .milliseconds(100))
        XCTAssertEqual(engine.launched.count, 2, "The one that was stopped never starts")
        XCTAssertEqual(try runs(id), [.succeeded, .cancelled, .running])
        XCTAssertEqual(try assistant.store.request(id)?.state, .preparing)
        XCTAssertTrue(try assistant.store.attention().isEmpty)
    }

    func testCancelAndDeleteWhileTheQueueLooksForAConversation() async throws {
        let id = try await reachResume()
        try await assistant.deleteRequest(id)
        engine.release("canResume")
        try await settled()
        XCTAssertEqual(engine.launched.count, 1)
        XCTAssertEqual(try assistant.store.runs(states: [.queued, .starting, .running, .cancelled, .succeeded]).count, 0)
        XCTAssertTrue(try assistant.store.attention().isEmpty)
    }

    func testStopWhileAProcessIsBeingStarted() async throws {
        engine.hold("launch")
        let id = try await start()
        try await wait("the launch") { engine.isHeld("launch") }
        try await assistant.stop(id)
        let early: String
        do { try await assistant.retry(id); early = "" } catch { early = error.localizedDescription }
        XCTAssertEqual(early, "The last step is still stopping. Try again in a moment.")
        engine.release("launch")
        try await settled()
        XCTAssertEqual(engine.stopCount, 1, "It's stopped as soon as it's there")
        XCTAssertEqual(try runs(id), [.cancelled])
        XCTAssertEqual(try assistant.store.request(id)?.state, .stuck)
        try await assistant.retry(id)
        try await wait("the new run") { engine.launched.count == 2 }
    }

    /// The run has failed and is about to be tried once more by itself.
    func testCancelBetweenAFailureAndItsSecondTry() async throws {
        for failure in [RunFailure.crashed("x"), .serviceBusy] {
            let first = engine.launched.count, id = try await start()
            try await wait("the sort") { engine.launched.count == first + 1 }
            engine.end(first, .answer(Answers.sort()))
            try await wait("the gather") { engine.launched.count == first + 2 }
            engine.hold("canResume")
            engine.end(first + 1, .failed(failure))
            try await wait("the look for a conversation") { engine.isHeld("canResume") }
            try await assistant.cancel(id)
            engine.release("canResume")
            try await settled()
            XCTAssertEqual(engine.launched.count, first + 2, "A cancelled request isn't tried again")
            XCTAssertEqual(try runs(id), [.succeeded, .cancelled])
            XCTAssertEqual(try assistant.store.request(id)?.state, .cancelled)
            try await assistant.removeProject(try XCTUnwrap(try assistant.store.request(id)?.projectID))
        }
    }

    func testCancelWhenARunHitsTheLimit() async throws {
        let id = try await start()
        try await wait("the sort") { engine.launched.count == 1 }
        // The request is closed before the queue hears about the stop.
        _ = try assistant.flow.cancel(id)
        engine.end(0, .failed(.planLimit(resets: nil)))
        try await settled()
        XCTAssertEqual(try runs(id), [.cancelled], "It doesn't come back into the queue")
        XCTAssertTrue(try assistant.store.attention().isEmpty)
    }

    func testAnAnswerThatArrivesAfterAStop() async throws {
        let id = try await start()
        try await wait("the sort") { engine.launched.count == 1 }
        let run = try XCTUnwrap(try assistant.flow.pause(id, hasChecks: false))
        engine.end(0, .answer(Answers.sort()))
        try await settled()
        await assistant.center.stop(run)
        XCTAssertEqual(try runs(id), [.succeeded], "Nothing follows it")
        XCTAssertEqual(try assistant.store.request(id)?.state, .stuck)
        try await assistant.retry(id)
        try await wait("the next step") { engine.launched.count == 2 }
    }

    func testAQuitWhileThingsAreStarting() async throws {
        engine.hold("probe")
        let id = try await start()
        try await wait("the probe") { engine.isHeld("probe") }
        let quitting = Task { [assistant] in await assistant?.prepareToQuit() }
        try await Task.sleep(for: .milliseconds(50))
        engine.release("probe")
        await quitting.value
        XCTAssertEqual(engine.launched.count, 0)
        XCTAssertEqual(try runs(id), [.queued])
    }

    func testTryAgainDuringALook() async throws {
        engine.hold("probe")
        let id = try await start()
        try await wait("the probe") { engine.isHeld("probe") }
        // The user signs in and presses the button while the old look is still going on.
        let assistant = assistant
        Task { await assistant?.tryAgain(.claudeCode) }
        try await Task.sleep(for: .milliseconds(30))
        engine.release("probe")
        try await wait("the sort") { engine.launched.count == 1 }
        XCTAssertEqual(try runs(id), [.running])
    }
}
