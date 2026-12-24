@testable import AssistantCore
import XCTest

final class ChatTests: AppTestCase {
    private func chat(_ steps: [TestApp.Step]) async throws -> RowID {
        try app.play(steps)
        return try app.assistant.newChat(in: try await app.addProject().id)
    }
    private func messages(_ chat: RowID) throws -> [String] { try app.store.messages(of: chat).map { "\($0.author.rawValue): \($0.text)" } }
    private func wait(_ count: Int, in chat: RowID) async throws {
        try await app.wait("\(count) messages") { try app.store.messages(of: chat).count == count }
    }

    func testAConversation() async throws {
        let chat = try await chat([.init(when: "second", answer: "Two."), .init(when: "first", answer: "One.")])
        try await app.assistant.send("  My first question\nwith more ", in: chat)
        try await wait(2, in: chat)
        XCTAssertEqual(try app.store.chat(chat)?.title, "My first question")
        try await app.assistant.send("The second", in: chat)
        try await wait(4, in: chat)
        XCTAssertEqual(try messages(chat), ["user: My first question\nwith more", "assistant: One.", "user: The second", "assistant: Two."])
        XCTAssertEqual(app.sent[1].session, app.sent[0].session)
        XCTAssertTrue(app.sent[0].arguments.contains("--session-id"))
        XCTAssertTrue(app.sent[1].arguments.contains("--resume"))
        XCTAssertEqual(app.sent[1].prompt, "The second", "The conversation has the rest")
        XCTAssertFalse(app.sent[0].arguments.contains("--json-schema"))
        XCTAssertTrue(app.sent[0].prompt.contains("# Project\nOrders Portal"))
        try await app.assistant.send("   ", in: chat)
        XCTAssertEqual(try app.store.messages(of: chat).count, 4)
    }

    func testTextShowsAsItsWritten() async throws {
        let chat = try await chat([.init(when: "long", answer: "One two three four")])
        let seen = Seen(), live = app.assistant.live
        live.observe { seen.add(live.snapshot().values.first?.text) }
        try await app.assistant.send("A long one", in: chat)
        try await wait(2, in: chat)
        XCTAssertTrue(seen.texts.contains("One "), "\(seen.texts)")
        XCTAssertTrue(seen.texts.contains { $0.hasPrefix("One two three four") })
        try await app.waitUntilIdle()
        XCTAssertTrue(live.snapshot().isEmpty)
    }

    func testAConversationThatIsGoneIsBuiltAgainWithItsHistory() async throws {
        let chat = try await chat([.init(when: "second", answer: "Two."), .init(when: "first", answer: "One.")])
        try await app.assistant.send("My first", in: chat)
        try await wait(2, in: chat)
        try FileManager.default.removeItem(at: app.config.appendingPathComponent("projects"))
        try await app.assistant.send("The second", in: chat)
        try await wait(4, in: chat)
        let last = try XCTUnwrap(app.sent.last)
        XCTAssertTrue(last.arguments.contains("--session-id"))
        XCTAssertNotEqual(last.session, app.sent[0].session)
        for part in ["Developer: My first", "You: One.", "# The developer's message\nThe second"] { XCTAssertTrue(last.prompt.contains(part), part) }
        try await app.assistant.send("A second one", in: chat)
        try await wait(6, in: chat)
        XCTAssertEqual(app.sent.last?.session, last.session, "The new conversation is the one that goes on")
    }

    func testAMessageThatLooksLikeACommandIsAQuestion() async throws {
        let chat = try await chat([.init(when: "", answer: "Fine.")])
        try await app.assistant.send("First", in: chat)
        try await wait(2, in: chat)
        try await app.assistant.send("/orders is slow, why?", in: chat)
        try await wait(4, in: chat)
        XCTAssertEqual(app.sent.last?.prompt, "# The developer's message\n/orders is slow, why?")
        XCTAssertEqual(try messages(chat)[2], "user: /orders is slow, why?")
        let refused = await problem { try await app.assistant.send(String(repeating: "x", count: 200_001), in: chat) }
        XCTAssertTrue(refused.hasPrefix("That message is too long to send."))
    }

    func testAStartedOverChatGetsWhatFitsNewestFirst() async throws {
        let project = try await app.addProject(), prompts = Prompts(store: app.store, paths: app.assistant.paths)
        let chat = try XCTUnwrap(try app.store.chat(try app.assistant.newChat(in: project.id)))
        let history = (0..<20).map {
            ChatMessage(id: newID(), chatID: chat.id, author: $0.isMultiple(of: 2) ? .user : .assistant, text: "MESSAGE\($0). " + String(repeating: "x", count: 30_000), createdAt: Date())
        }
        let prompt = try prompts.chat(chat, project, message: "And now?", history: history)
        XCTAssertLessThan(prompt.count, Prompts.longestText + 40_000)
        XCTAssertTrue(prompt.contains("MESSAGE19."))
        XCTAssertFalse(prompt.contains("MESSAGE2."))
        XCTAssertTrue(prompt.hasSuffix("# The developer's message\nAnd now?"))
    }

    func testStopping() async throws {
        let chat = try await chat([.init(when: "wait", act: "hang"), .init(when: "", answer: "Fine.")])
        try await app.assistant.send("Please wait", in: chat)
        try await app.waitForRun(.chat, of: chat)
        let refused = await problem { try await app.assistant.send("More", in: chat) }
        XCTAssertEqual(refused, "Wait for the answer, or stop it first.")
        try await app.assistant.stopChat(chat)
        try await wait(2, in: chat)
        XCTAssertEqual(try messages(chat).last, "problem: You stopped this answer.")
        try await app.assistant.send("Go on", in: chat)
        try await wait(4, in: chat)
        XCTAssertEqual(try messages(chat).last, "assistant: Fine.")
    }

    func testStoppingBeforeItStarts() async throws {
        try app.play([], signedIn: false)
        let chat = try app.assistant.newChat(in: try await app.addProject().id)
        try await app.assistant.send("Hello", in: chat)
        try await app.wait("the item") { try !app.store.attention().isEmpty }
        try await app.waitUntilIdle()
        try await app.assistant.stopChat(chat)
        XCTAssertEqual(try messages(chat), ["user: Hello", "problem: You stopped this answer."])
        XCTAssertNil(try app.store.openRun(of: chat))
    }

    func testAFailureIsAMessage() async throws {
        let chat = try await chat([.init(when: "", act: "crash")])
        try await app.assistant.send("Hello", in: chat)
        try await wait(2, in: chat)
        XCTAssertEqual(try messages(chat).last, "problem: The run ended unexpectedly. Something broke")
        XCTAssertEqual(app.sent.count, 2, "It was tried twice")
        XCTAssertTrue(app.sent[1].prompt.hasPrefix(Answers.carryOn))
    }

    func testTwoAtOnce() async throws {
        let one = try await chat([.init(when: "one", answer: "1", waitFor: app.gate("a")), .init(when: "two", answer: "2", waitFor: app.gate("a"))])
        let two = try app.assistant.newChat(in: try XCTUnwrap(try app.store.chat(one)).projectID)
        try await app.assistant.send("one", in: one)
        try await app.assistant.send("two", in: two)
        try await app.waitForRun(.chat, of: one)
        try await app.waitForRun(.chat, of: two)
        XCTAssertEqual(app.assistant.live.snapshot().count, 2)
        app.open(gate: "a")
        try await wait(2, in: one)
        try await wait(2, in: two)
        XCTAssertEqual(try messages(one).last, "assistant: 1")
        XCTAssertEqual(try messages(two).last, "assistant: 2")
        XCTAssertNotEqual(app.sent[0].session, app.sent[1].session)
    }

    func testAQuitAndACrashInTheMiddle() async throws {
        let chat = try await chat([.init(when: "first", answer: "One.", waitFor: app.gate("a"))])
        try await app.assistant.send("The first", in: chat)
        try await app.waitForRun(.chat, of: chat)
        try await app.restart()
        try await app.wait("the second try") { app.sent.count == 2 }
        try await app.crash()
        app.open(gate: "a")
        try await wait(2, in: chat)
        XCTAssertEqual(app.sent[0].session, app.sent[1].session)
        XCTAssertEqual(try app.store.messages(of: chat).filter { $0.author == .user }.count, 1)
    }

    func testAnotherFolderOrEngineStartsAConversationWithTheHistory() async throws {
        let chat = try await chat([.init(when: "", answer: "Fine.")]), project = try XCTUnwrap(try app.store.projects().first)
        try await app.assistant.send("Hello", in: chat)
        try await wait(2, in: chat)
        let moved = app.code.appendingPathComponent("moved")
        try FileManager.default.moveItem(at: try XCTUnwrap(try app.store.folders(of: project.id).first).url, to: moved)
        let words = await problem { try await app.assistant.send("Again", in: chat) }
        XCTAssertTrue(words.contains("has moved or been renamed"))
        try app.assistant.setFolders([moved], of: project.id)
        try await app.assistant.send("Again", in: chat)
        try await wait(4, in: chat)
        XCTAssertNotEqual(app.sent[1].session, app.sent[0].session)
        XCTAssertTrue(app.sent[1].prompt.contains("Developer: Hello"))
    }
}

final class Seen: @unchecked Sendable {
    private let lock = NSLock()
    private var list: [String] = []
    var texts: [String] { lock.withLock { list } }
    func add(_ text: String?) { if let text, !text.isEmpty { lock.withLock { list.append(text) } } }
}
