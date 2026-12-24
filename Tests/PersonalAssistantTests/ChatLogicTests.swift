import XCTest
@testable import AssistantCore
@testable import PersonalAssistant

final class MarkdownParserTests: XCTestCase {
    func testAnOrdinaryAnswer() {
        let blocks = MarkdownParser.blocks("""
        ## Where it is
        It's the date plus the terms.
        In one file.

        - **Screen:** sends an email
          to the supplier
        - Script
          1. Run it
        ---
        > Said before
        """)
        XCTAssertEqual(blocks, [
            .heading(level: 2, "Where it is"), .paragraph("It's the date plus the terms.\nIn one file."),
            .point(level: 0, marker: "•", "**Screen:** sends an email\nto the supplier"), .point(level: 0, marker: "•", "Script"),
            .point(level: 1, marker: "1.", "Run it"), .rule, .quote("Said before")
        ])
    }

    func testCodeKeepsItsSpacesAndMarks() {
        let blocks = MarkdownParser.blocks("Try this:\n```sql\nSELECT *\n\n  FROM orders -- # not a heading\n```\nDone")
        XCTAssertEqual(blocks, [.paragraph("Try this:"), .code(language: "sql", "SELECT *\n\n  FROM orders -- # not a heading"), .paragraph("Done")])
    }

    func testCodeThatIsStillArrivingIsAlreadyCode() {
        XCTAssertEqual(MarkdownParser.blocks("```ts\nconst a = 1"), [.code(language: "ts", "const a = 1")])
        XCTAssertEqual(MarkdownParser.blocks("```"), [.code(language: "", "")])
    }

    func testALongerFenceHoldsAShorterOne() {
        XCTAssertEqual(MarkdownParser.blocks("````\n```\ninside\n```\n````"), [.code(language: "", "```\ninside\n```")])
    }

    func testATable() {
        XCTAssertEqual(MarkdownParser.blocks("| File | Lines |\n|---|:---:|\n| a \\| b | 2 |"), [.table([["File", "Lines"], ["a | b", "2"]])])
    }

    func testNothingBecomesALinkButAFile() {
        let styled = InlineText.styled("See [the docs](https://example.com), https://example.com and `src/due-date.ts:3`. ![x](https://example.com/a.png)")
        let links = styled.runs.compactMap(\.link)
        XCTAssertEqual(links.compactMap { FileReference(link: $0) }.map(\.path), ["src/due-date.ts"])
        XCTAssertEqual(links.count, 1)
        XCTAssertTrue(String(styled.characters).contains("the docs"))
        XCTAssertTrue(styled.runs.allSatisfy { $0.imageURL == nil })
    }
}

final class FileReferenceTests: XCTestCase {
    func testWhatIsAFile() {
        for (text, path, line) in [("src/a/b.service.ts:212", "src/a/b.service.ts", 212), ("due-date.ts:3", "due-date.ts", 3), ("./db/schema.sql:5-9", "db/schema.sql", 5),
                                   ("Dockerfile:4", "Dockerfile", 4), ("api/[id]/page.tsx:10:4", "api/[id]/page.tsx", 10), (".env.example:2", ".env.example", 2)] {
            let found = FileReference(text)
            XCTAssertEqual(found?.path, path, text)
            XCTAssertEqual(found?.line, line, text)
        }
    }
    func testWhatIsNot() {
        for text in ["localhost:3000", "example.com:443", "10.0.0.1:80", "http://a.com/b.ts:3", "note: 3", "a.ts:0", "12:30", "orders.delivery_date", "src/a.ts"] {
            XCTAssertNil(FileReference(text), text)
        }
    }
    func testTheLinkComesBackTheSame() throws {
        let file = try XCTUnwrap(FileReference("src/a & b/c#d?.ts:7") ?? FileReference("src/a&b/c#d.ts:7"))
        XCTAssertEqual(FileReference(link: try XCTUnwrap(file.link)), file)
        XCTAssertNil(FileReference(link: try XCTUnwrap(URL(string: "https://example.com/open?path=a.ts&line=3"))))
    }
}

final class ChatRowsTests: XCTestCase {
    private func message(_ author: ChatMessage.Author, _ text: String) -> ChatMessage {
        ChatMessage(id: newID(), chatID: "chat", author: author, text: text, createdAt: Date())
    }

    func testAQuestionSentAgainIsShownOnce() {
        let all = [message(.user, "Where?"), message(.assistant, "In part"), message(.problem, "It stopped"), message(.user, "Where?"), message(.assistant, "Here")]
        XCTAssertEqual(ChatRows.visible(all).map(\.text), ["In part", "Where?", "Here"])
    }
    func testTheSameQuestionAskedTwiceOnPurposeStays() {
        let all = [message(.user, "And now?"), message(.assistant, "No"), message(.user, "And now?"), message(.assistant, "Yes")]
        XCTAssertEqual(ChatRows.visible(all), all)
    }
    func testOnlyAProblemAtTheEndCanBeRetried() {
        let question = message(.user, "Where?"), problem = message(.problem, "It stopped")
        XCTAssertEqual(ChatRows.questionToRetry([question, problem]), "Where?")
        XCTAssertNil(ChatRows.questionToRetry([question, problem, message(.user, "Hello")]))
        XCTAssertNil(ChatRows.questionToRetry([]))
    }
}

final class ScrollFollowerTests: XCTestCase {
    func testItFollowsNewText() {
        var follower = ScrollFollower()
        XCTAssertTrue(follower.saw(.init(top: 0, content: 2000, view: 500)), "A chat opens at its end")
        XCTAssertFalse(follower.saw(.init(top: 1500, content: 2000, view: 500)))
        XCTAssertTrue(follower.saw(.init(top: 1500, content: 2300, view: 500)), "A long block arrived at once")
    }
    func testItLetsGoWhenTheUserScrollsUp() {
        var follower = ScrollFollower()
        _ = follower.saw(.init(top: 1500, content: 2000, view: 500))
        XCTAssertFalse(follower.saw(.init(top: 1300, content: 2000, view: 500)))
        XCTAssertFalse(follower.isFollowing)
        XCTAssertFalse(follower.saw(.init(top: 1300, content: 2600, view: 500)), "New text doesn't pull the user away")
        _ = follower.saw(.init(top: 2080, content: 2600, view: 500))
        XCTAssertTrue(follower.isFollowing, "Back at the end it follows again")
    }
    func testANewWindowSizeIsNotTheUser() {
        var follower = ScrollFollower()
        _ = follower.saw(.init(top: 1500, content: 2000, view: 500))
        XCTAssertTrue(follower.saw(.init(top: 1200, content: 2400, view: 700)))
        XCTAssertTrue(follower.isFollowing)
    }
}

@MainActor
final class ChatStoreTests: AssistantTestCase {
    func testSearchLooksInTitlesAndMessages() throws {
        let ids = try DemoData.fill(assistant)
        let chats = try assistant.store.chats()
        XCTAssertEqual(ChatSearch.matches(chats, "invoice due", in: assistant.store), [ids.chat])
        XCTAssertEqual(ChatSearch.matches(chats, "NIGHTLY job", in: assistant.store), [ids.chat], "Said in an answer, in any order")
        XCTAssertEqual(ChatSearch.matches(chats, "payslip", in: assistant.store), [])
    }

    func testAMessageBecomesADraft() async throws {
        let ids = try DemoData.fill(assistant)
        let model = AppModel(assistant: assistant)
        ChatActions(model: model).makeRequest(from: "Skip some invoices", in: ids.portal)
        try await eventually {
            guard case .request(let id) = model.screen, let request = try assistant.store.request(id) else { return false }
            return request.state == .draft && request.projectID == ids.portal
        }
    }
}
