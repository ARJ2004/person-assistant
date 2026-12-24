@testable import AssistantCore
import XCTest

/// Runs that go wrong, and an engine that can't be used.
final class TroubleTests: AppTestCase {
    private func start(_ steps: [TestApp.Step]) async throws -> RowID {
        try app.play(Answers.steps(first: steps))
        return try await app.start(in: try await app.addProject())
    }
    private func attempts(_ stage: Stage, _ id: RowID) throws -> [Run] { try app.store.runs(of: id).filter { $0.stage == stage } }

    func testACrashIsTriedOnceMoreByItself() async throws {
        let id = try await start([.init(when: Answers.gatherTask, act: "crash", once: true)])
        try await app.waitForItem(.brief, of: id)
        let runs = try attempts(.gather, id)
        XCTAssertEqual(runs.map(\.state), [.failed, .succeeded])
        XCTAssertEqual(runs.first?.failure, .crashed("Something broke"))
        XCTAssertNil(try app.item(.stuck, of: id))
    }

    func testTwoCrashesAreStuckAndTryAgainGoesOn() async throws {
        let id = try await start([.init(when: Answers.gatherTask, act: "crash", once: true), .init(when: Answers.carryOn, act: "crash", once: true)])
        let item = try await app.waitForItem(.stuck, of: id)
        XCTAssertEqual(item.need, "The run ended unexpectedly. Something broke")
        XCTAssertTrue(item.blocksWork)
        XCTAssertEqual(try app.store.request(id)?.resumeState, .preparing)
        try await app.assistant.retry(id)
        try await app.waitForItem(.brief, of: id)
        XCTAssertNil(try app.item(.stuck, of: id))
    }

    func testAnswersSurviveACrashOfTheStepTheyWentTo() async throws {
        try app.play(Answers.steps(first: [.init(when: Answers.briefTask, act: "crash", once: true)], questions: [Answers.question()]))
        let id = try await app.start(in: try await app.addProject())
        try await app.waitForItem(.question, of: id)
        try await app.answerAll(id, .init(.typed, "Only March"))
        try await app.waitForItem(.brief, of: id)
        let second = try XCTUnwrap(app.sent(with: Answers.carryOn).first)
        XCTAssertTrue(second.prompt.contains("Answer: Only March"), "The first try may have ended before it saved the answers")
    }

    func testNoAnswerThenAGoodOne() async throws {
        let id = try await start([.init(when: Answers.gatherTask, act: "noAnswer", once: true), .init(when: "ended without the answer", answer: Answers.gather())])
        try await app.waitForItem(.brief, of: id)
        let runs = try attempts(.gather, id)
        XCTAssertEqual(runs.first?.failure, .noAnswer)
        XCTAssertEqual(app.sent(with: "ended without the answer").first?.session, app.sent(with: Answers.gatherTask).first?.session)
    }

    func testABadAnswerIsExplainedOnce() async throws {
        var bad = Answers.reportBody()
        bad.today = ["c9"]
        let id = try await start([.init(when: Answers.investigateTask, answer: Answers.report(bad), once: true),
                                  .init(when: "couldn't be used", answer: Answers.report())])
        try await app.waitForItem(.brief, of: id)
        try await app.assistant.acceptBrief(of: id)
        try await app.waitForItem(.report, of: id)
        let second = try XCTUnwrap(app.sent(with: "couldn't be used").first)
        XCTAssertTrue(second.prompt.contains("It uses the claim id c9, which isn't in claims."))
        XCTAssertEqual(try app.store.reports(of: id).count, 1)
    }

    func testTwoBadAnswersAreStuck() async throws {
        let id = try await start([.init(when: Answers.sortTask, answer: #"{"type":"poem","title":"x","reason":"y"}"#)])
        let item = try await app.waitForItem(.stuck, of: id)
        XCTAssertEqual(item.need, "The answer couldn't be used, twice. It didn't fit the required form.")
        XCTAssertTrue(app.sent.last?.prompt.contains("An earlier answer to this couldn't be used") ?? false, "A step that saves nothing is told too")
        XCTAssertEqual(try app.store.runs(of: id).count, 2)
    }

    func testRulesForAnswers() async throws {
        let id = try await app.reachReport(in: try await app.addProject()), flow = app.assistant.flow
        var run = try XCTUnwrap(try app.store.runs(of: id).first { $0.stage == .investigate })
        func problem(_ change: (inout ReportBody) -> Void) -> String? {
            var body = Answers.reportBody()
            change(&body)
            return flow.problem(with: Answers.report(body), of: run)
        }
        XCTAssertNil(problem { _ in })
        XCTAssertEqual(problem { $0.claims[1].id = "c1" }, "Two claims have the same id.")
        XCTAssertEqual(problem { $0.changes[0].claims = ["c7"] }, "It uses the claim id c7, which isn't in claims.")
        XCTAssertEqual(problem { $0.dataChange?.depends = ["c8"] }, "It uses the claim id c8, which isn't in claims.")
        XCTAssertEqual(problem { $0.claims[0].evidence = [] }, "Claim c1 is marked found but has no quote.")
        XCTAssertEqual(problem { $0.options = [] }, "It has no options.")
        XCTAssertEqual(flow.problem(with: #"{"outcome":"report"}"#, of: run), "The outcome is report, but there's no report.")
        XCTAssertEqual(flow.problem(with: Answers.ask([]), of: run), "The outcome is questions, but there are none.")
        XCTAssertEqual(flow.problem(with: Answers.reply("Yes"), of: run), "Nothing was asked, so the outcome has to be report.")
        run.stage = .gather
        var question = Answers.question()
        XCTAssertEqual(flow.problem(with: Answers.gather([question, question, question, question]), of: run), "It asks 4 questions, but only 3 are left.")
        question.suggestion = " "
        XCTAssertEqual(flow.problem(with: Answers.gather([question]), of: run), "Each question needs a suggestion.")
        question.choices = ["One"]
        XCTAssertEqual(flow.problem(with: Answers.gather([question]), of: run), "Each question needs at least two choices.")
        XCTAssertEqual(flow.problem(with: "not JSON", of: run), "It didn't fit the required form.")
    }

    func testUnsafeToolsEndTheRunAtOnce() async throws {
        for act in ["badTools", "badToolsWithAnswer"] {
            let id = try await start([.init(when: Answers.gatherTask, answer: Answers.gather(), act: act)])
            let item = try await app.waitForItem(.stuck, of: id)
            XCTAssertTrue(item.need.contains("tools it shouldn't have: Bash"), item.need)
            let run = try XCTUnwrap(try attempts(.gather, id).last)
            XCTAssertEqual(run.failure, .unsafeTools(["Bash"]), "Not tried again, and its answer isn't used")
            XCTAssertNil(run.result)
            XCTAssertFalse(TestApp.isAlive(try XCTUnwrap(run.pid)), "The process is gone before the user hears about it")
            XCTAssertEqual(try attempts(.gather, id).count, 1)
            try await app.assistant.deleteRequest(id)
            try await app.assistant.removeProject(try XCTUnwrap(run.projectID))
        }
    }

    func testARunThatDoesntShowItsToolsIsntTrusted() async throws {
        let id = try await start([.init(when: Answers.gatherTask, answer: Answers.gather(), act: "noTools")])
        let item = try await app.waitForItem(.stuck, of: id)
        XCTAssertTrue(item.need.contains("didn't say which tools this run had"), item.need)
    }

    func testAStepThatTakesTooLongIsAskedOnceToFinish() async throws {
        try app.play(Answers.steps(), signedIn: false)
        let id = try app.draft(in: try await app.addProject())
        try app.assistant.setType(.bug, of: id)
        try app.assistant.rename(id, to: "Move dates")
        try await app.assistant.start(id)
        try await app.wait("the item") { try !app.store.attention().isEmpty }
        try await app.waitUntilIdle()
        var run = try XCTUnwrap(try app.store.openRun(of: id))
        run.spec.timeout = 2
        try app.store.update(run)
        try app.play(Answers.steps(first: [.init(when: Answers.gatherTask, act: "hang", once: true)]))
        await app.assistant.tryAgain(.claudeCode)
        try await app.waitForItem(.brief, of: id)
        XCTAssertEqual(try attempts(.gather, id).map(\.failure), [.timedOut, nil])
        let second = try XCTUnwrap(app.sent(with: "You ran out of time.").first)
        XCTAssertEqual(second.session, app.sent(with: Answers.gatherTask).first?.session, "What it read isn't read again")
    }

    func testABusyServiceIsTriedAgainAndThenStuck() async throws {
        let id = try await start([.init(when: Answers.gatherTask, act: "busy"), .init(when: Answers.carryOn, act: "busy")])
        let item = try await app.waitForItem(.stuck, of: id)
        XCTAssertEqual(item.need, "The AI service was too busy. Nothing is lost. Try again in a few minutes.")
        XCTAssertEqual(try attempts(.gather, id).map(\.failure), [.serviceBusy, .serviceBusy])
    }

    func testAMissingConversationIsBuiltAgainFromWhatsSaved() async throws {
        try app.play(Answers.steps(questions: [Answers.question()]))
        let project = try await app.addProject()
        let id = try await app.start(in: project)
        try await app.waitForItem(.question, of: id)
        // Claude Code cleans up old conversations, and a question can wait longer than that.
        try FileManager.default.removeItem(at: app.config.appendingPathComponent("projects"))
        try await app.answerAll(id, .init(.typed, "Only those of March"))
        try await app.waitForItem(.brief, of: id)
        let brief = try XCTUnwrap(app.sent(with: Answers.briefTask).last)
        XCTAssertTrue(brief.arguments.contains("--session-id"))
        for part in ["Do closed orders move too? Answer: Only those of March", Answers.words, "Moves the date", "Guess: The year is 2027"] {
            XCTAssertTrue(brief.prompt.contains(part), part)
        }
        let sessions = try app.store.sessions(of: id).filter { $0.purpose == "prepare" }
        XCTAssertEqual(sessions.count, 2)
        XCTAssertEqual(sessions.last?.replacesID, sessions.first?.id)
        XCTAssertNil(try app.item(.stuck, of: id), "The user isn't bothered with it")
    }

    func testAConversationThatOnlyTheEngineFindsMissing() async throws {
        try app.play(Answers.steps(first: [.init(when: Answers.reviseTask, act: "gone", once: true)]))
        let id = try await app.reachReport(in: try await app.addProject())
        try await app.assistant.decide(.change, on: id, note: "Leave out one", shown: app.report(of: id).sha256)
        try await app.waitForItem(.report, of: id)
        XCTAssertEqual(try app.report(of: id).version, 2)
        let again = try XCTUnwrap(app.sent(with: Answers.reviseTask).last)
        XCTAssertTrue(again.prompt.contains("# The report so far"))
        XCTAssertTrue(again.prompt.contains("Leave out one"))
        XCTAssertNotEqual(again.session, app.sent(with: Answers.investigateTask).first?.session)
    }

    func testAConversationOfAnotherAccountStartsAgain() async throws {
        try app.play(Answers.steps(first: [.init(when: Answers.briefTask, answer: Answers.brief(), act: "otherAccount")]))
        let id = try await app.start(in: try await app.addProject())
        try await app.waitForItem(.brief, of: id)
        XCTAssertEqual(try attempts(.brief, id).map(\.failure), [.conversationGone, nil])
        XCTAssertTrue(try XCTUnwrap(app.sent(with: Answers.briefTask).last).prompt.contains(Answers.words))
    }

    func testAConversationThatGoesOnUnderANewId() async throws {
        try app.play(Answers.steps(first: [.init(when: Answers.briefTask, answer: Answers.brief(), act: "newSession")]))
        let id = try await app.start(in: try await app.addProject())
        try await app.waitForItem(.brief, of: id)
        let sessions = try app.store.sessions(of: id).filter { $0.purpose == "prepare" }
        XCTAssertEqual(sessions.count, 2, "The old one is still known, so it can be deleted too")
        XCTAssertEqual(sessions.last?.replacesID, sessions.first?.id)
        XCTAssertEqual(try attempts(.brief, id).last?.sessionID, sessions.last?.id)
        let folder = app.config.appendingPathComponent("projects/fake")
        for session in sessions { XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("\(session.externalID).jsonl").path)) }
        try await app.assistant.deleteRequest(id)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), [], "Nothing of it is left")
    }

    func testAnAccountWithoutTheSmallModel() async throws {
        let id = try await start([.init(when: Answers.sortTask, answer: Answers.sort(), act: "smallModelRefused")])
        try await app.waitForItem(.brief, of: id)
        XCTAssertEqual(app.sent(with: Answers.sortTask).map { $0.arguments.contains("--model") }, [true, false])
    }

    func testHarmlessToolsOfANewerVersionDontStopARun() async throws {
        let id = try await start([.init(when: Answers.gatherTask, answer: Answers.gather(), act: "moreTools")])
        try await app.waitForItem(.brief, of: id)
        XCTAssertEqual(try attempts(.gather, id).count, 1)
    }

    // MARK: The engine

    func testSignedOutIsOneItemAndTryAgainGoesOnWithAll() async throws {
        try app.play(Answers.steps(), signedIn: false)
        let project = try await app.addProject()
        var ids: [RowID] = []
        for number in 0..<3 { ids.append(try await app.start("Request \(number)", in: project)) }
        try await app.wait("the item") { try !app.store.attention().isEmpty }
        try await app.waitUntilIdle()
        let item = try XCTUnwrap(try app.store.attention().first)
        XCTAssertEqual(try app.store.attention().count, 1)
        XCTAssertEqual(item.need, "Claude Code is signed out")
        XCTAssertNil(item.requestID)
        let facts = try JSON.decode(EngineProblem.self, from: item.payload)
        XCTAssertEqual(facts.action, "claude auth login")
        XCTAssertEqual(facts.failure, .signedOut)
        XCTAssertEqual(try app.store.runs(states: [.queued]).count, 3, "They wait, and nobody is stuck")
        XCTAssertTrue(app.sent.isEmpty)

        await app.assistant.tryAgain(.claudeCode)
        try await app.waitUntilIdle()
        XCTAssertEqual(try app.store.attention().map(\.need), ["Claude Code is signed out"], "Still true, so still said once")

        try app.play(Answers.steps())
        await app.assistant.tryAgain(.claudeCode)
        for id in ids { try await app.waitForItem(.brief, of: id) }
        XCTAssertTrue(try app.store.attention().allSatisfy { $0.kind == .brief })
    }

    func testSignedOutInTheMiddle() async throws {
        let id = try await start([.init(when: Answers.gatherTask, act: "signedOut", once: true)])
        try await app.wait("the item") { try app.store.attention().first?.need == "Claude Code is signed out" }
        XCTAssertEqual(try app.state(of: id), .preparing)
        await app.assistant.tryAgain(.claudeCode)
        try await app.waitForItem(.brief, of: id)
        XCTAssertEqual(try attempts(.gather, id).count, 1, "It's the same run, carried on")
    }

    func testAnAPIKeyOrAnUnknownAnswerStopsBeforeAnyRun() async throws {
        try app.play(Answers.steps(), method: "api_key")
        _ = try await app.start(in: try await app.addProject())
        try await app.wait("the item") { try app.store.attention().first?.need == "Claude Code isn't using your subscription" }
        try app.play(Answers.steps(), version: "2.0.9")
        await app.assistant.tryAgain(.claudeCode)
        try await app.wait("the item") { try app.store.attention().first?.need == "Claude Code 2.0.9 is too old" }
        XCTAssertTrue(app.sent.isEmpty)
    }

    func testAPlanLimitHoldsEveryRunAndGoesOnByItself() async throws {
        await app.assistant.center.setResetMargin(0)
        let reset = Int(Date().timeIntervalSince1970) + 4
        let id = try await start([.init(when: Answers.gatherTask, act: "limit", message: "Claude AI usage limit reached|\(reset)", once: true)])
        try await app.wait("the item") { try app.store.attention().first?.need == "Your Claude plan has reached its limit" }
        let item = try XCTUnwrap(try app.store.attention().first)
        XCTAssertTrue(item.why.hasPrefix("Requests carry on by themselves at about"), item.why)
        let project = try XCTUnwrap(try app.store.projects().first)
        let second = try await app.start("Another", in: project)
        try await app.waitUntilIdle()
        XCTAssertTrue(app.sent(with: "Another").isEmpty)
        try await app.waitForItem(.brief, of: id)
        try await app.waitForItem(.brief, of: second)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince1970, Double(reset))
        XCTAssertNil(try app.store.attention().first { $0.requestID == nil })
        XCTAssertEqual(app.sent(with: Answers.carryOn).count, 1, "What was read before the limit isn't read again")
    }

    func testAPlanLimitOutlastsARestart() async throws {
        let id = try await start([.init(when: Answers.gatherTask, act: "limit", message: "Claude AI usage limit reached|\(Int(Date().timeIntervalSince1970) + 3600)", once: true)])
        try await app.wait("the item") { try app.store.attention().first?.need == "Your Claude plan has reached its limit" }
        let count = app.sent.count
        try await app.restart()
        try await app.waitUntilIdle()
        XCTAssertEqual(app.sent.count, count, "Nothing is started that would only be refused")
        XCTAssertEqual(try app.store.attention().count, 1)
        await app.assistant.tryAgain(.claudeCode)
        try await app.waitForItem(.brief, of: id)
    }

    func testAnEngineProblemFromLastTimeIsLookedAtAgain() async throws {
        try app.play(Answers.steps(), signedIn: false)
        let id = try await app.start(in: try await app.addProject())
        try await app.wait("the item") { try !app.store.attention().isEmpty }
        try app.play(Answers.steps())
        try await app.restart()
        try await app.waitForItem(.brief, of: id)
        XCTAssertEqual(try app.store.attention().count, 1, "The item about the sign-in is gone")
    }

    func testAnEngineTheAppDoesntHaveIsAnItemAndNotALoop() async throws {
        var project = try await app.addProject()
        project.engine = .codex
        try app.assistant.save(project)
        let id = try await app.start(in: project)
        try await app.wait("the item") { try app.store.attention().first?.need == "Codex isn't installed on this Mac" }
        try await app.waitUntilIdle()
        XCTAssertEqual(try app.store.runs(of: id).map(\.state), [.queued])
    }

    // MARK: The project's folder

    func testAFolderThatMoved() async throws {
        try app.play(Answers.steps(first: [.init(when: Answers.gatherTask, answer: Answers.gather(), waitFor: app.gate("a"))]))
        let project = try await app.addProject()
        let folder = try XCTUnwrap(try app.store.folders(of: project.id).first).url, moved = app.code.appendingPathComponent("moved")
        let id = try await app.start(in: project)
        try await app.waitForRun(.gather, of: id)
        try FileManager.default.moveItem(at: folder, to: moved)
        app.open(gate: "a")
        let item = try await app.waitForItem(.stuck, of: id)
        XCTAssertEqual(item.need, "The folder orders-portal has moved or been renamed. Choose it again in the settings of Orders Portal.")
        let still = await problem { try await app.assistant.retry(id) }
        XCTAssertEqual(still, item.need)
        XCTAssertEqual(try app.state(of: id), .stuck)
        let new = await problem { _ = try await app.start("Another", in: project) }
        XCTAssertEqual(new, item.need)

        try app.assistant.setFolders([moved], of: project.id)
        try await app.assistant.retry(id)
        try await app.waitForItem(.brief, of: id)
        XCTAssertEqual(app.sent(with: Answers.briefTask).last?.folder, moved.path)
    }

    func testFoldersThatArentAProject() async throws {
        for folder in [URL(fileURLWithPath: "/"), URL(fileURLWithPath: NSHomeDirectory()), app.root, app.root.appendingPathComponent("runs"), app.base] {
            XCTAssertThrowsError(try app.assistant.addProject(name: "X", folders: [folder]), folder.path)
        }
        XCTAssertTrue(try app.store.projects().isEmpty, "A refused project leaves nothing behind")
        XCTAssertThrowsError(try app.assistant.addProject(name: " ", folders: [app.code]))
        XCTAssertThrowsError(try app.assistant.addProject(name: "X", folders: []))
        // Its name only begins like the app's own folder.
        let near = URL(fileURLWithPath: app.root.path + "-more")
        try FileManager.default.createDirectory(at: near, withIntermediateDirectories: true)
        XCTAssertNoThrow(try app.assistant.addProject(name: "X", folders: [near, near]))
    }
}

/// Runs held to a time, straight through the engine because the app's own limits are minutes long.
final class TimeoutTests: AppTestCase {
    private func launch(_ step: TestApp.Step, timeout: Double = 30, quiet: Double = 30) async throws -> (RunOutcome, Int32, Double) {
        try app.play([step])
        let engine = TestApp.engine(config: app.config, script: app.script, log: app.log)
        let folder = app.base.appendingPathComponent(newID())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let spec = RunSpec(access: .readProject, conversation: .new(newID()), workingFolder: app.code.path, prompt: "Hi", rules: "", schema: "{}",
                           maxTurns: 1, timeout: timeout, quietTimeout: quiet)
        let handle = try await engine.launch(spec, folder: folder, probe: await engine.probe()), began = Date()
        var last: RunOutcome?
        for await event in handle.events { if case .finished(let outcome) = event { XCTAssertNil(last, "Only once"); last = outcome } }
        return (try XCTUnwrap(last), try XCTUnwrap(handle.process?.pid), Date().timeIntervalSince(began))
    }

    func testARunThatNeverEnds() async throws {
        let (outcome, pid, seconds) = try await launch(.init(when: "", act: "hang"), timeout: 0.4)
        XCTAssertEqual(outcome, .failed(.timedOut))
        XCTAssertFalse(TestApp.isAlive(pid))
        XCTAssertLessThan(seconds, 4, "It ends when it's asked to, without being forced")
    }
    func testARunThatGoesQuiet() async throws {
        let (outcome, _, _) = try await launch(.init(when: "", act: "hang"), quiet: 0.4)
        XCTAssertEqual(outcome, .failed(.timedOut))
    }
    func testHalfALineIsNoAnswer() async throws {
        let (outcome, _, _) = try await launch(.init(when: "", act: "halfLine"))
        XCTAssertEqual(outcome, .failed(.crashed("Claude Code ended early with code 143.")))
    }
}
