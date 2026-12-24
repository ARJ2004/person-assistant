@testable import AssistantCore
import XCTest

/// A request from paste to done, with fake-claude as a real process.
final class PipelineTests: AppTestCase {
    func testFromPasteToDone() async throws {
        try app.play(Answers.steps(questions: [Answers.question(), Answers.question("Which year?")]))
        let project = try await app.addProject()
        let id = try await app.start(in: project)

        let asked = try await app.waitForItem(.question, of: id)
        XCTAssertEqual(try app.state(of: id), .needsAnswers)
        XCTAssertTrue(asked.blocksWork)
        XCTAssertEqual(asked.need, "Two questions, starting with: Do closed orders move too?")
        let sorted = try XCTUnwrap(try app.store.request(id))
        XCTAssertEqual(sorted.type, .dataChange)
        XCTAssertEqual(sorted.title, "Move the delivery date of 12 orders")
        XCTAssertEqual(sorted.context?.guesses, ["The year is 2027"])

        let questions = try app.store.questions(ofItem: asked.id)
        try await app.assistant.answer(asked.id, replies: [questions[0].id: .init(.choice, "All of them"), questions[1].id: .init(.typed, " 2028 ")])
        let toCheck = try await app.waitForItem(.brief, of: id)
        XCTAssertEqual(toCheck.why, "It has one guess. A wrong guess would send the investigation the wrong way.")
        XCTAssertEqual(try app.state(of: id), .preparing)
        let briefing = try XCTUnwrap(app.sent(with: Answers.briefTask).first)
        XCTAssertTrue(briefing.prompt.contains("Do closed orders move too? Answer: All of them"))
        XCTAssertTrue(briefing.prompt.contains("Which year? Answer: 2028"))
        let gathering = try XCTUnwrap(app.sent(with: Answers.gatherTask).first)
        XCTAssertTrue(briefing.arguments.contains("--resume"))
        XCTAssertEqual(briefing.session, gathering.session, "The answers go to the conversation that asked")

        var edited = try XCTUnwrap(try app.store.briefs(of: id).last).body
        edited.goal = "Only orders of March."
        try await app.assistant.acceptBrief(of: id, edited: edited)
        try await app.waitForItem(.report, of: id)
        XCTAssertEqual(try app.state(of: id), .reportReady)
        let briefs = try app.store.briefs(of: id)
        XCTAssertEqual(briefs.map(\.writtenByUser), [false, true])
        XCTAssertNil(briefs[0].acceptedAt)
        let investigating = try XCTUnwrap(app.sent(with: Answers.investigateTask).first)
        XCTAssertTrue(investigating.prompt.contains("Only orders of March."))
        XCTAssertNotEqual(investigating.session, gathering.session, "The investigation starts fresh")

        let report = try app.report(of: id)
        XCTAssertNotNil(report.checkedAt)
        let claims = try app.store.claims(of: report.id)
        XCTAssertEqual(claims.map(\.verdict), [.confirmed, .notConfirmed])
        XCTAssertEqual(claims[0].evidence.map(\.matches), [true, true])
        XCTAssertEqual(claims[1].note, "Searched for and not found.")
        XCTAssertFalse(try XCTUnwrap(app.sent(with: Answers.checkTask).first).prompt.contains(Answers.words), "The check sees only the claims")

        try await app.approve(id, option: 1)
        XCTAssertEqual(try app.state(of: id), .approved)
        XCTAssertNil(try app.item(.report, of: id))
        try app.assistant.markDone(id)
        XCTAssertEqual(try app.state(of: id), .done)
        XCTAssertTrue(try app.store.attention().isEmpty)
        XCTAssertEqual(try app.store.timeline(of: id).map(\.kind), [
            "draft", "preparing", "needs_answers", "preparing", "investigating", "report_ready", "approved", "done"])
        XCTAssertEqual(try app.store.runs(of: id).map(\.stage), [.sort, .gather, .brief, .investigate, .check])
        XCTAssertTrue(try app.store.runs(of: id).allSatisfy { $0.state == .succeeded && $0.pid != nil && $0.endedAt != nil && $0.engineVersion == "2.1.357" })
    }

    func testAStatementAboutTheClientsSheetIsCompared() async throws {
        let project = try await app.addProject(), id = try app.draft(in: project), file = app.base.appendingPathComponent("orders.csv")
        try Data("order,date\n1042,15 Jan\n".utf8).write(to: file)
        try app.assistant.addFile(file, to: id)
        let path = app.assistant.paths.absolute(try XCTUnwrap(try app.store.sources(of: id).compactMap(\.readablePath).first)).path
        let quote = ReportBody.ClaimDraft.Quote(file: path, line: 2, quote: "1042,15 Jan")
        let claims = [ReportBody.ClaimDraft(id: "c1", text: "The sheet moves order 1042.", status: .found, evidence: [quote])]
        try app.play(Answers.steps(first: [.init(when: Answers.checkTask, answer: Answers.check(quote: quote)),
                                           .init(when: Answers.investigateTask, answer: Answers.report(Answers.reportBody(claims: claims)))]))
        try await app.assistant.start(id)
        try await app.waitForItem(.brief, of: id)
        try await app.assistant.acceptBrief(of: id)
        try await app.waitForItem(.report, of: id)
        XCTAssertEqual(try app.store.claims(of: app.report(of: id).id).map(\.verdict), [.confirmed])
    }

    func testAQuestionSkipsTheBriefUnlessTheProjectSaysOtherwise() async throws {
        try app.play(Answers.steps(type: .question))
        var project = try await app.addProject()
        let id = try await app.start(in: project)
        try await app.waitForItem(.report, of: id)
        XCTAssertNotNil(try app.store.briefs(of: id).first?.acceptedAt)

        project.skipBriefForQuestions = false
        try app.assistant.save(project)
        let second = try await app.start("Another one", in: project)
        try await app.waitForItem(.brief, of: second)
    }

    func testYouDecideUsesTheSuggestionAndMarksItAsAGuess() async throws {
        try app.play(Answers.steps(questions: [Answers.question()]))
        let id = try await app.start(in: try await app.addProject())
        try await app.waitForItem(.question, of: id)
        try await app.answerAll(id, .init(.youDecide))
        try await app.waitForItem(.brief, of: id)
        let question = try XCTUnwrap(try app.store.questions(of: id).first)
        XCTAssertEqual(question.answer, "Only open ones")
        XCTAssertEqual(question.answerKind, .youDecide)
        let prompt = try XCTUnwrap(app.sent(with: Answers.briefTask).first?.prompt)
        XCTAssertTrue(prompt.contains("You decide. Use your suggestion (Only open ones) and mark everything that rests on it as a guess."))
    }

    func testAnswersThatCantBeSent() async throws {
        try app.play(Answers.steps(questions: [Answers.question()]))
        let id = try await app.start(in: try await app.addProject())
        let item = try await app.waitForItem(.question, of: id)
        let question = try XCTUnwrap(try app.store.questions(ofItem: item.id).first).id
        var words = await problem { try await app.assistant.answer(item.id, replies: [:]) }
        XCTAssertEqual(words, "Answer every question first.")
        words = await problem { try await app.assistant.answer(item.id, replies: [question: .init(.typed, "  ")]) }
        XCTAssertEqual(words, "Answer every question first.")
        words = await problem { try await app.assistant.answer(item.id, replies: [question: .init(.typed, "The password: hunter2hunter2")]) }
        XCTAssertTrue(words.contains("a password or key"), words)
        XCTAssertNil(try app.store.questions(of: id).first?.answer, "A refused answer isn't saved")
        XCTAssertEqual(try app.state(of: id), .needsAnswers)
        try await app.answerAll(id)
        words = await problem { try await app.assistant.answer(item.id, replies: [question: .init(.typed, "Again")]) }
        XCTAssertEqual(words, "These questions were already answered.")
    }

    func testQuestionsDuringTheInvestigationGoBackToIt() async throws {
        try app.play(Answers.steps(first: [
            .init(when: Answers.answeredTask, answer: Answers.report()),
            .init(when: Answers.investigateTask, answer: Answers.ask([Answers.question("Which table?")]))]))
        let id = try await app.start(in: try await app.addProject())
        try await app.waitForItem(.brief, of: id)
        try await app.assistant.acceptBrief(of: id)
        try await app.waitForItem(.question, of: id)
        XCTAssertEqual(try app.store.request(id)?.resumeState, .investigating)
        try await app.answerAll(id, .init(.typed, "The orders table"))
        try await app.waitForItem(.report, of: id)
        let asked = try XCTUnwrap(app.sent(with: Answers.investigateTask).first), answered = try XCTUnwrap(app.sent(with: Answers.answeredTask).first)
        XCTAssertEqual(asked.session, answered.session)
        XCTAssertTrue(answered.prompt.contains("Which table? Answer: The orders table"))
    }

    func testThreeQuestionsAtMostAcrossRounds() async throws {
        let three = [Answers.question("One?"), Answers.question("Two?"), Answers.question("Three?")]
        try app.play(Answers.steps(first: [.init(when: Answers.investigateTask, answer: Answers.ask([three[2], Answers.question("Four?")]), once: true),
                                           .init(when: "only 1 are left", answer: Answers.ask([three[2]]), once: true)],
                                   questions: Array(three[0...1])))
        let id = try await app.start(in: try await app.addProject())
        try await app.waitForItem(.question, of: id)
        XCTAssertTrue(try XCTUnwrap(app.sent(with: Answers.gatherTask).first).prompt.contains("You may ask 3 at most"))
        try await app.answerAll(id)
        try await app.waitForItem(.brief, of: id)
        try await app.assistant.acceptBrief(of: id)
        let last = try await app.waitForItem(.question, of: id)
        XCTAssertEqual(last.need, "Three?", "Two questions were refused with one left, and the second try asked one")
        try await app.answerAll(id)
        try await app.waitForItem(.report, of: id)
        XCTAssertEqual(try app.store.questions(of: id).map(\.number), [1, 2, 3])
        let schema = try XCTUnwrap(app.sent(with: Answers.answeredTask).last?.arguments)
        XCTAssertFalse(schema.joined().contains(#""report","questions""#), "With none left, asking isn't one of the outcomes")
    }

    func testAskMoreWithAnAnswerLeavesTheReport() async throws {
        let id = try await app.reachReport(in: try await app.addProject())
        let before = try app.report(of: id)
        try await app.assistant.decide(.askMore, on: id, note: "Where is it?", shown: before.sha256)
        try await app.wait("the answer") { try app.store.followUps(of: id).first?.answer != nil }
        let item = try await app.waitForItem(.report, of: id)
        XCTAssertEqual(item.need, "Your question is answered. The report is the same.")
        XCTAssertEqual(try app.report(of: id), before)
        XCTAssertEqual(try app.store.followUps(of: id).map(\.answer), ["It's in src/orders.py:6."])
        let asked = try XCTUnwrap(app.sent(with: Answers.askTask).first)
        XCTAssertEqual(asked.session, app.sent(with: Answers.investigateTask).first?.session)
    }

    func testAskMoreWithANewReportIsCheckedAgain() async throws {
        try app.play(Answers.steps(first: [.init(when: Answers.askTask, answer: Answers.report(Answers.reportBody("Move 10 orders"), answer: "Ten, not twelve."))]))
        let id = try await app.reachReport(in: try await app.addProject())
        try await app.assistant.decide(.askMore, on: id, note: "How many?", shown: app.report(of: id).sha256)
        try await app.waitForItem(.report, of: id)
        let report = try app.report(of: id)
        XCTAssertEqual(report.version, 2)
        XCTAssertEqual(report.body.oneLine, "Move 10 orders")
        XCTAssertNotNil(report.checkedAt)
        XCTAssertEqual(try app.store.followUps(of: id).map(\.answer), ["Ten, not twelve."])
        XCTAssertEqual(app.sent(with: Answers.checkTask).count, 2)
    }

    func testAskingForAChangeGivesANewVersionAndSuggestsAGuideLine() async throws {
        try app.play(Answers.steps(first: [.init(when: Answers.reviseTask, answer: Answers.report(
            Answers.reportBody("Move 11 orders"), guideLine: "Closed orders never change."))]))
        let project = try await app.addProject()
        let id = try await app.reachReport(in: project)
        let old = try app.report(of: id).sha256
        let words = await problem { try await app.assistant.decide(.change, on: id, note: " ", shown: old) }
        XCTAssertEqual(words, "Say what should be different.")
        XCTAssertEqual(try app.state(of: id), .reportReady)
        try await app.assistant.decide(.change, on: id, note: "Leave out one", shown: old)
        try await app.waitForItem(.report, of: id)
        XCTAssertEqual(try app.report(of: id).version, 2)
        let late = await problem { try await app.assistant.decide(.approve, on: id, option: 0, shown: old) }
        XCTAssertEqual(late, "The report has changed. Read the new version first.", "An approval covers what was on the screen")

        let line = try XCTUnwrap(try app.store.attention().first { $0.kind == .guide })
        XCTAssertEqual(line.why, "Closed orders never change.")
        try app.assistant.settleGuideLine(line, add: true)
        XCTAssertTrue(app.assistant.guideText(of: project).contains("- Closed orders never change."))
        XCTAssertNil(try app.store.attention().first { $0.kind == .guide })
    }

    func testDeclineTakeBackAndDecisions() async throws {
        let project = try await app.addProject()
        let first = try await app.reachReport(in: project)
        try await app.assistant.decide(.decline, on: first, note: "Not now", shown: app.report(of: first).sha256)
        XCTAssertEqual(try app.state(of: first), .declined)
        XCTAssertNil(try app.item(.report, of: first))
        let closed = await problem { try await app.assistant.cancel(first) }
        XCTAssertEqual(closed, "This request is declined, so that can't be done now.")

        let second = try await app.reachReport(in: project)
        let noOption = await problem { try await app.assistant.decide(.approve, on: second, option: 7, shown: app.report(of: second).sha256) }
        XCTAssertEqual(noOption, "Choose the option you approve.")
        try await app.approve(second)
        try await app.assistant.decide(.takeBack, on: second, shown: app.report(of: second).sha256)
        XCTAssertEqual(try app.state(of: second), .reportReady)
        XCTAssertNotNil(try app.item(.report, of: second))
        try await app.approve(second, option: 1)
        XCTAssertEqual(try app.store.decisions(of: second).map(\.kind), [.approve, .takeBack, .approve])
        XCTAssertEqual(try app.store.decisions(of: second).last?.option, 1)
    }

    func testCancelAndStopAtEachStep() async throws {
        let project = try await app.addProject()
        for (stage, words) in [(Stage.sort, Answers.sortTask), (.gather, Answers.gatherTask), (.brief, Answers.briefTask), (.investigate, Answers.investigateTask),
                               (.check, Answers.checkTask)] {
            for isCancel in [true, false] {
                try app.play(Answers.steps(first: [.init(when: words, act: "hang", once: true)]))
                let id = try await app.start("\(stage.rawValue) \(isCancel)", in: project)
                if stage == .investigate || stage == .check {
                    try await app.waitForItem(.brief, of: id)
                    try await app.assistant.acceptBrief(of: id)
                }
                let run = try await app.waitForRun(stage, of: id)
                let pid = try XCTUnwrap(run.pid)
                if isCancel { try await app.assistant.cancel(id) } else { try await app.assistant.stop(id) }
                XCTAssertEqual(try app.state(of: id), isCancel ? .cancelled : .stuck)
                try await app.wait("the process to go", seconds: 4) { !TestApp.isAlive(pid) }
                try await app.waitUntilIdle()
                XCTAssertEqual(try app.store.run(run.id)?.state, .cancelled)
                if isCancel {
                    XCTAssertTrue(try app.store.attention().isEmpty)
                } else {
                    let item = try XCTUnwrap(try app.item(.stuck, of: id))
                    XCTAssertFalse(item.blocksWork, "The user knows, because they stopped it")
                    try await app.assistant.retry(id)
                    XCTAssertNil(try app.item(.stuck, of: id))
                    try await app.waitForItem(stage == .investigate || stage == .check ? .report : .brief, of: id)
                    try await app.assistant.cancel(id)
                }
            }
        }
    }

    func testStoppingWhatWaitsInTheQueue() async throws {
        var settings = AppSettings()
        settings.runsAtOnce = 1
        try await app.assistant.save(settings)
        try app.play(Answers.steps(first: [.init(when: "first", answer: Answers.sort(), waitFor: app.gate("a"), once: true)]))
        let project = try await app.addProject()
        let first = try await app.start("first", in: project)
        try await app.waitForRun(.sort, of: first)
        let second = try await app.start("second", in: project)
        try await app.assistant.stop(second)
        XCTAssertEqual(try app.state(of: second), .stuck)
        XCTAssertEqual(try app.store.runs(of: second).map(\.state), [.cancelled])
        try await app.assistant.retry(second)
        app.open(gate: "a")
        try await app.waitForItem(.brief, of: second)
        try await app.waitForItem(.brief, of: first)
        XCTAssertEqual(app.sent(with: "second").filter { $0.prompt.contains(Answers.sortTask) }.count, 1)
    }

    func testStoppingRightAfterStarting() async throws {
        let project = try await app.addProject()
        for round in 0..<12 {
            let id = try await app.start("round \(round)", in: project)
            if round % 3 == 0 { try await Task.sleep(for: .milliseconds(round * 5)) }
            try await app.assistant.stop(id)
            if try app.state(of: id) == .stuck {
                // Straight on, while the first try may still be going away.
                do { try await app.assistant.retry(id) } catch {
                    XCTAssertEqual(error.localizedDescription, "The last step is still stopping. Try again in a moment.")
                    try await app.waitUntilIdle()
                    try await app.assistant.retry(id)
                }
            }
            try await app.waitForItem(.brief, of: id)
            XCTAssertNil(try app.item(.stuck, of: id))
        }
    }

    func testWhatCantStart() async throws {
        let project = try await app.addProject()
        let empty = try app.draft("", in: project)
        let nothing = await problem { try await app.assistant.start(empty) }
        XCTAssertEqual(nothing, "Paste a message or add a file first.")
        let homeless = try app.assistant.saveDraft(nil, text: "Hello", project: nil, sender: "", channel: "", receivedAt: nil)
        let words = await problem { try await app.assistant.start(homeless) }
        XCTAssertEqual(words, "Choose a project for this request first.")
        XCTAssertEqual(try app.state(of: homeless), .draft)
        try app.assistant.setProject(project.id, of: homeless)
        try await app.assistant.start(homeless)
        let twice = await problem { try await app.assistant.start(homeless) }
        XCTAssertEqual(twice, "This request has already started.")
    }

    func testADraftSavedLateDoesntTouchTheStartedRequest() async throws {
        let project = try await app.addProject()
        let id = try await app.start(in: project)
        XCTAssertEqual(try app.assistant.saveDraft(id, text: "Changed later", project: nil, sender: "", channel: "", receivedAt: nil), id)
        XCTAssertEqual(try app.store.sources(of: id).map(\.text), [Answers.words])
        XCTAssertEqual(try app.store.request(id)?.projectID, project.id)
    }

    func testDraftsKeepTheirText() async throws {
        let project = try await app.addProject()
        let id = try app.assistant.saveDraft(nil, text: "One", project: nil, sender: "", channel: "", receivedAt: nil)
        XCTAssertEqual(try app.assistant.saveDraft(id, text: " Two ", project: project.id, sender: "Client", channel: "Email", receivedAt: nil), id)
        XCTAssertEqual(try app.store.sources(of: id).map(\.text), ["Two"])
        XCTAssertEqual(try app.store.request(id)?.sender, "Client")
        _ = try app.assistant.saveDraft(id, text: "", project: project.id, sender: "", channel: "", receivedAt: nil)
        XCTAssertTrue(try app.store.sources(of: id).isEmpty)
    }
}
