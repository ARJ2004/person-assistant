@testable import AssistantCore
import XCTest

/// Quitting, crashing and coming back, in every state a request can be in.
final class RestartTests: AppTestCase {
    private let slow: [(Stage, String)] = [(.sort, Answers.sortTask), (.gather, Answers.gatherTask), (.brief, Answers.briefTask),
                                           (.investigate, Answers.investigateTask), (.check, Answers.checkTask)]

    /// Starts a request that waits in the middle of one step.
    private func hold(_ stage: Stage, _ words: String, act: String? = nil) async throws -> (RowID, Run) {
        var step = TestApp.Step(when: words, act: act, waitFor: app.gate(stage.rawValue), once: true)
        step.answer = Answers.steps().first { $0.when == words }?.answer
        try app.play(Answers.steps(first: [step]))
        let id = try await app.start(in: try await app.addProject("Project \(stage.rawValue)"))
        if stage == .investigate || stage == .check {
            try await app.waitForItem(.brief, of: id)
            try await app.assistant.acceptBrief(of: id)
        }
        return (id, try await app.waitForRun(stage, of: id))
    }
    private func finish(_ id: RowID) async throws {
        if [.preparing].contains(try app.state(of: id)) {
            try await app.waitForItem(.brief, of: id)
            try await app.assistant.acceptBrief(of: id)
        }
        try await app.waitForItem(.report, of: id)
        XCTAssertEqual(try app.store.reports(of: id).count, 1)
        XCTAssertEqual(try app.store.claims(of: app.report(of: id).id).map(\.verdict), [.confirmed, .notConfirmed])
    }

    func testAQuitInEachStepCarriesOnAtTheNextLaunch() async throws {
        for (stage, words) in slow {
            let (id, run) = try await hold(stage, words)
            let state = try app.state(of: id)
            await app.assistant.prepareToQuit()
            XCTAssertFalse(TestApp.isAlive(try XCTUnwrap(run.pid)))
            XCTAssertEqual(try app.store.run(run.id)?.state, .interrupted)
            XCTAssertEqual(try app.state(of: id), state)
            XCTAssertTrue(try app.store.attention().isEmpty, "A quit isn't a problem to report")
            try await app.restart()
            try await finish(id)
            if stage != .sort {
                let sent = app.sent.filter { $0.session == app.sent.first { $0.pid == run.pid }?.session }
                XCTAssertGreaterThanOrEqual(sent.count, 2, "The \(stage.rawValue) conversation is carried on")
            }
            try await app.assistant.cancel(id)
        }
    }

    func testACrashWhileARunGoesOn() async throws {
        for (stage, words) in slow {
            let (id, run) = try await hold(stage, words)
            try await app.crash()
            XCTAssertEqual(try app.store.run(run.id)?.state, .running, "It's followed again")
            XCTAssertTrue(TestApp.isAlive(try XCTUnwrap(run.pid)))
            app.open(gate: stage.rawValue)
            try await finish(id)
            XCTAssertEqual(app.sent.filter { $0.pid == run.pid }.count, 1)
            XCTAssertEqual(try app.store.runs(of: id).filter { $0.stage == stage }.count, 1, "The \(stage.rawValue) isn't done twice")
            try await app.assistant.cancel(id)
        }
    }

    func testARunThatEndedWhileTheAppWasGone() async throws {
        let (id, run) = try await hold(.gather, Answers.gatherTask), old = app.assistant, pid = try XCTUnwrap(run.pid)
        try await app.crash {
            app.open(gate: Stage.gather.rawValue)
            try await app.wait("the run to end") { !TestApp.isAlive(pid) }
        }
        try await finish(id)
        XCTAssertEqual(app.sent(with: Answers.gatherTask).count, 1, "Its result was waiting in its folder")
        _ = old
    }

    func testARunThatDiedWithTheApp() async throws {
        let (id, run) = try await hold(.investigate, Answers.investigateTask), pid = try XCTUnwrap(run.pid)
        try await app.crash {
            kill(pid, SIGKILL)
            try await app.wait("the run to end") { !TestApp.isAlive(pid) }
        }
        try await finish(id)
        XCTAssertEqual(app.sent(with: Answers.carryOn).first?.session, app.sent.first { $0.pid == pid }?.session)
    }

    func testACrashBetweenStartingAProcessAndSavingIt() async throws {
        let (id, run) = try await hold(.gather, Answers.gatherTask)
        var early = run
        early.state = .starting; early.pid = nil; early.pidStartedAt = nil
        try app.store.update(early)
        try await app.crash()
        XCTAssertEqual(try app.store.run(run.id)?.pid, run.pid, "The note in the run's folder leads to it")
        app.open(gate: Stage.gather.rawValue)
        try await finish(id)
        XCTAssertEqual(app.sent(with: Answers.gatherTask).count, 1)
    }

    func testACrashWhileStopping() async throws {
        let (id, run) = try await hold(.gather, Answers.gatherTask, act: "stubborn"), pid = try XCTUnwrap(run.pid)
        try await app.assistant.stop(id)
        XCTAssertEqual(try app.store.run(run.id)?.state, .stopping)
        try await app.crash()
        try await app.wait("the process to go", seconds: 3) { !TestApp.isAlive(pid) }
        XCTAssertEqual(try app.store.run(run.id)?.state, .cancelled)
        XCTAssertEqual(try app.state(of: id), .stuck)
        try await app.assistant.retry(id)
        try await app.waitForItem(.brief, of: id)
    }

    func testAnotherProgramWithTheSameNumberIsLeftAlone() async throws {
        let (id, run) = try await hold(.gather, Answers.gatherTask)
        await app.assistant.prepareToQuit()
        // The number now belongs to this test itself, which started at another time.
        var stale = run
        stale.state = .stopping; stale.pid = getpid(); stale.pidStartedAt = 12345
        try app.store.update(stale)
        try await app.restart()
        XCTAssertEqual(try app.store.run(run.id)?.state, .cancelled)
        XCTAssertFalse(ChildProcess.isRunning(ProcessMark(pid: getpid(), startedAt: 0)), "Without a start time, nothing is certain")
        _ = id
    }

    func testEverythingThatWaitsOnTheUserStillDoes() async throws {
        try app.play(Answers.steps(questions: [Answers.question()]))
        let project = try await app.addProject()
        let asked = try await app.start("asked", in: project)
        try await app.waitForItem(.question, of: asked)
        try app.play(Answers.steps())
        let briefed = try await app.start("briefed", in: project)
        try await app.waitForItem(.brief, of: briefed)
        let reported = try await app.reachReport("reported", in: project)
        let approved = try await app.reachReport("approved", in: project)
        try await app.approve(approved)
        let draft = try app.draft("draft", in: project)
        let before = try app.store.attention(), count = app.sent.count

        try await app.restart()
        try await app.waitUntilIdle()
        XCTAssertEqual(try app.store.attention(), before)
        XCTAssertEqual(app.sent.count, count, "Nothing runs until the user decides")
        XCTAssertEqual(try app.state(of: draft), .draft)
        XCTAssertEqual(try app.state(of: approved), .approved)

        try await app.answerAll(asked)
        try await app.waitForItem(.brief, of: asked)
        XCTAssertEqual(app.sent(with: Answers.briefTask).last?.session, app.sent(with: "asked").last { $0.prompt.contains(Answers.gatherTask) }?.session)
        try await app.assistant.acceptBrief(of: briefed)
        try await app.waitForItem(.report, of: briefed)
        try await app.approve(reported)
        try app.assistant.markDone(approved)
    }

    func testARequestWithNothingRunningIsShownAsStuck() async throws {
        let (id, _) = try await hold(.gather, Answers.gatherTask)
        await app.assistant.prepareToQuit()
        // This should never happen, so it's made to.
        try app.store.write { try app.store.database.run("DELETE FROM run") }
        try await app.restart()
        XCTAssertEqual(try app.item(.stuck, of: id)?.need, "The app was closed before the next step could start.")
        try await app.assistant.retry(id)
        try await app.waitForItem(.brief, of: id)
    }

    func testQuittingWhenRunsFinish() async throws {
        let (id, run) = try await hold(.gather, Answers.gatherTask), assistant = app.assistant
        let quitting = Task { await assistant.finishThenStop() }
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertTrue(TestApp.isAlive(try XCTUnwrap(run.pid)), "It isn't stopped")
        app.open(gate: Stage.gather.rawValue)
        await quitting.value
        XCTAssertEqual(try app.store.run(run.id)?.state, .succeeded)
        XCTAssertEqual(try app.store.runs(of: id).last?.state, .queued, "The next step is saved and not started")
        try await app.restart()
        try await finish(id)
    }

    func testQuittingWithSeveralRunsAndAFullQueue() async throws {
        try app.play(Answers.steps(first: [.init(when: Answers.sortTask, act: "hang")]))
        let project = try await app.addProject()
        var ids: [RowID] = []
        for number in 0..<5 { ids.append(try await app.start("Request \(number)", in: project)) }
        try await app.wait("three runs") { try app.store.runs(states: [.running]).count == 3 }
        await app.assistant.prepareToQuit()
        XCTAssertEqual(try app.store.runs(states: [.interrupted]).count, 3)
        XCTAssertEqual(try app.store.runs(states: [.queued]).count, 2)
        try app.play(Answers.steps())
        try await app.restart()
        for id in ids { try await app.waitForItem(.brief, of: id) }
    }
}
