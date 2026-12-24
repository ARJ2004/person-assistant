import XCTest
@testable import AssistantCore
@testable import PersonalAssistant

@MainActor
final class AppModelTests: AssistantTestCase {
    func testQuickChangesToTheSettingsAllReachTheDisk() async throws {
        let model = AppModel(assistant: assistant)
        for count in 1...6 {
            model.update { $0.acceptedCodexLimits = count % 2 == 0 }
            model.update { $0.runsAtOnce = count }
        }
        await model.settingsSaved()
        XCTAssertEqual(assistant.store.appSettings().runsAtOnce, 6)
        XCTAssertTrue(assistant.store.appSettings().acceptedCodexLimits)
        model.refresh()
        XCTAssertEqual(model.settings.runsAtOnce, 6)
    }

    func testWhatStopsClaudeCodeIsSaidUntilItsFixed() async throws {
        let model = AppModel(assistant: assistant)
        XCTAssertNil(model.trouble(with: .claudeCode), "Nothing is known before the first look")
        await model.checkEngine(.claudeCode)
        XCTAssertEqual(model.trouble(with: .claudeCode)?.failure, .notInstalled)
        XCTAssertEqual(model.trouble(with: .claudeCode)?.short, "Install Claude Code")

        var probe = EngineProbe.missing
        probe.program = root
        model.pretend(probe, for: .claudeCode)
        XCTAssertEqual(model.trouble(with: .claudeCode)?.short, "Sign in to Claude Code")
        probe.signIn = .subscription(expires: nil)
        model.pretend(probe, for: .claudeCode)
        XCTAssertNil(model.trouble(with: .claudeCode))
    }

    func testAPlanLimitIsSaidThoughTheProgramIsReady() throws {
        let model = AppModel(assistant: assistant)
        var probe = EngineProbe.missing
        probe.program = root
        probe.signIn = .subscription(expires: nil)
        model.pretend(probe, for: .claudeCode)
        for (failure, isShown) in [(RunFailure.planLimit(resets: nil), true), (.signedOut, false)] {
            try assistant.store.open(AttentionItem(
                id: newID(), kind: .stuck, need: "Need", why: "Why", blocksWork: true,
                payload: JSON.encode(EngineProblem(engine: .claudeCode, failure: failure, action: nil)), dedupeKey: "engine:claude_code", createdAt: Date()))
            model.refresh()
            XCTAssertEqual(model.trouble(with: .claudeCode)?.endsByItself, isShown ? true : nil)
        }
    }

    func testAScreenAboutSomethingDeletedIsKnownToBeGone() async throws {
        let ids = try DemoData.fill(assistant)
        let model = AppModel(assistant: assistant)
        for screen in [Screen.home, .settings, .chat(nil), .project(ids.hr), .request(ids.report), .chat(ids.chat), .meeting(ids.meeting)] {
            XCTAssertTrue(model.exists(screen), "\(screen)")
        }
        try await assistant.deleteRequest(ids.report)
        try await assistant.deleteChat(ids.chat)
        model.refresh()
        XCTAssertFalse(model.exists(.request(ids.report)))
        XCTAssertFalse(model.exists(.chat(ids.chat)))
    }

    func testAnItemIsNamedAfterWhatItsAbout() throws {
        let ids = try DemoData.fill(assistant)
        let model = AppModel(assistant: assistant)
        let heard = try XCTUnwrap(model.attention.first { $0.meetingID == ids.meeting })
        XCTAssertEqual(model.title(of: heard), "Weekly call")
        XCTAssertEqual(model.waitingCount(in: ids.hr), 2)
    }

    func testARunTheUserStoppedIsNotCalledAFault() {
        func item(_ need: String) -> AttentionItem {
            AttentionItem(id: "1", kind: .stuck, need: need, why: "", blocksWork: false, payload: "{}", dedupeKey: "stuck:1", createdAt: Date())
        }
        XCTAssertEqual(item("You stopped it. Everything found so far is saved.").label, "Stopped by you")
        XCTAssertEqual(item("The folder has moved.").label, "Something stuck")
    }
}

@MainActor
final class WorkDraftsTests: AssistantTestCase {
    func testTextThatWasntSentComesBackAfterARestart() throws {
        let ids = try DemoData.fill(assistant)
        let brief = try XCTUnwrap(assistant.store.briefs(of: ids.brief).last)
        let question = try XCTUnwrap(assistant.store.questions(of: ids.questions).first)
        let before = WorkDrafts()
        before.chats = [ids.chat: "Half a mess", "new": "Another", "gone": "Its chat was deleted"]
        before.request(ids.questions).answers.choose(.typed, for: question)
        before.request(ids.questions).answers.typed[question.id] = "Only the open ones"
        before.request(ids.report).change = "Leave one out"
        var edited = BriefDraft(brief)
        edited.goal = "Something else"
        before.request(ids.brief).save(edited)
        before.guides[ids.hr] = GuideTyping(base: "a", text: "b")
        before.save(for: assistant)

        let after = WorkDrafts()
        after.load(from: assistant)
        XCTAssertEqual(after.chats, [ids.chat: "Half a mess", "new": "Another"])
        XCTAssertEqual(after.request(ids.questions).answers.replies(to: [question])?[question.id]?.text, "Only the open ones")
        XCTAssertEqual(after.request(ids.report).change, "Leave one out")
        XCTAssertEqual(after.request(ids.brief).brief(for: brief).goal, "Something else")
        XCTAssertEqual(after.guides[ids.hr]?.text, "b")
    }

    func testTheFileIsPrivateAndGoesWhenNothingIsTyped() throws {
        let file = root.appendingPathComponent("unsent.json")
        let drafts = WorkDrafts()
        drafts.chats["new"] = "Hello"
        drafts.save(for: assistant)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int, 0o600)
        drafts.chats["new"] = nil
        drafts.save(for: assistant)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
    }
}
