import XCTest
@testable import AssistantCore
@testable import PersonalAssistant

final class AnswerSheetTests: XCTestCase {
    private func question(_ id: String, choices: [String] = ["Yes", "No"], suggestion: String = "Yes") -> Question {
        Question(id: id, itemID: "item", requestID: "request", number: 1, text: "Really?", depends: "", choices: choices, suggestion: suggestion)
    }

    func testNothingIsSentUntilEveryQuestionHasAnAnswer() throws {
        let one = question("1"), two = question("2")
        var sheet = AnswerSheet()
        sheet.choose(.choice("No"), for: one)
        XCTAssertNil(sheet.replies(to: [one, two]))
        sheet.choose(.typed, for: two)
        XCTAssertFalse(sheet.isAnswered(two), "Picking \"type an answer\" isn't an answer yet")
        sheet.typed["2"] = "  \n"
        XCTAssertFalse(sheet.isAnswered(two))
        sheet.typed["2"] = " Only the open ones "
        let replies = try XCTUnwrap(sheet.replies(to: [one, two]))
        XCTAssertEqual(replies["1"]?.kind, .choice)
        XCTAssertEqual(replies["1"]?.text, "No")
        XCTAssertEqual(replies["2"]?.kind, .typed)
        XCTAssertEqual(replies["2"]?.text, "Only the open ones")
    }

    func testSuggestionsFillOnlyWhatIsLeft() {
        let one = question("1"), two = question("2"), three = question("3", suggestion: "")
        var sheet = AnswerSheet()
        sheet.choose(.choice("No"), for: one)
        sheet.useSuggestions(for: [one, two, three])
        XCTAssertEqual(sheet.pick(for: one), .choice("No"))
        XCTAssertEqual(sheet.pick(for: two), .choice("Yes"))
        XCTAssertNil(sheet.pick(for: three))
    }

    func testChoosingAgainTakesItBack() {
        let one = question("1")
        var sheet = AnswerSheet()
        sheet.choose(.youDecide, for: one)
        XCTAssertTrue(sheet.isAnswered(one))
        sheet.choose(.youDecide, for: one)
        XCTAssertFalse(sheet.isAnswered(one))
    }

    func testAPasswordIsNotAnAnswer() {
        let one = question("1")
        var sheet = AnswerSheet()
        sheet.choose(.typed, for: one)
        sheet.typed["1"] = "use password: correct-horse-battery"
        XCTAssertNotNil(sheet.secret(in: one))
        XCTAssertNil(sheet.replies(to: [one]))
    }

    func testASuggestionThatIsNoChoiceIsStillShown() {
        XCTAssertEqual(AnswerSheet.choices(of: question("1", choices: ["Yes", "No", "Yes"], suggestion: "Ask first")), ["Yes", "No", "Ask first"])
        XCTAssertEqual(AnswerSheet.choices(of: question("1", suggestion: "")), ["Yes", "No"])
    }
}

final class BriefDraftTests: XCTestCase {
    private let brief = Brief(
        id: "brief", requestID: "request", version: 1, writtenByUser: false,
        body: BriefBody(goal: "Move the date", background: [.init(text: "One date for each order", status: .known), .init(text: "The year is 2027", status: .guess)],
                        limits: ["Change nothing"], finishedWhen: ["A count query"]),
        acceptedAt: nil, createdAt: Date())

    func testAnUntouchedBriefIsNotSavedAsEdited() { XCTAssertNil(BriefDraft(brief).edited) }

    func testACheckedGuessIsKnown() {
        var draft = BriefDraft(brief)
        XCTAssertEqual(draft.uncheckedGuesses, 1)
        draft.background[1].isChecked = true
        XCTAssertEqual(draft.uncheckedGuesses, 0)
        XCTAssertEqual(draft.edited?.background.map(\.status), [.known, .known])
    }

    func testEmptyLinesAreLeftOut() {
        var draft = BriefDraft(brief)
        draft.limits.append(.init("   "))
        XCTAssertNil(draft.edited)
        draft.limits.append(.init(" Leave the invoices alone "))
        XCTAssertEqual(draft.edited?.limits, ["Change nothing", "Leave the invoices alone"])
    }
}

@MainActor
final class RequestDetailsTests: AssistantTestCase {
    private func load(_ id: RowID) throws -> RequestDetails {
        try XCTUnwrap(RequestDetails.load(id, from: assistant.store, items: assistant.store.attention()))
    }

    func testEachRequestOpensOnWhatWaitsForTheUser() throws {
        let ids = try DemoData.fill(assistant)
        XCTAssertEqual(try load(ids.questions).firstTab, .questions)
        XCTAssertEqual(try load(ids.brief).firstTab, .brief)
        XCTAssertEqual(try load(ids.report).firstTab, .report)
        XCTAssertEqual(try load(ids.change).firstTab, .change)
        XCTAssertNil(try load(ids.working).firstTab, "There's nothing to read yet")
        XCTAssertNil(try load(ids.stuck).firstTab)
    }

    func testAMissingFolderIsFoundAndPutRight() throws {
        let ids = try DemoData.fill(assistant)
        XCTAssertEqual(try load(ids.report).missingFolders, [])
        let folders = try assistant.store.folders(of: ids.portal)
        try FileManager.default.removeItem(atPath: folders[1].path)
        let details = try load(ids.report)
        let missing = try XCTUnwrap(details.missingFolders.first)
        XCTAssertEqual(missing.id, folders[1].id)
        XCTAssertEqual(details.folders(replacing: missing, with: root).map(\.path), [folders[0].path, root.path])
    }

    func testATitleIsMadeFromTheFirstWords() throws {
        let id = try assistant.saveDraft(nil, text: "Please change the date\nThanks", project: nil, sender: "", channel: "", receivedAt: nil)
        XCTAssertEqual(try load(id).title, "Please change the date")
        XCTAssertNil(try load(id).firstTab)
    }

    func testTheTimelineIsInPlainWords() {
        func words(_ kind: String, _ detail: String = "") -> String {
            TimelineWords.words(for: TimelineEvent(id: 1, requestID: "request", kind: kind, detail: detail, createdAt: Date()))
        }
        XCTAssertEqual(words("approved", "Change the 9 orders"), "Approved: Change the 9 orders")
        XCTAssertEqual(words("approved", "change dropped"), "Change thrown away")
        XCTAssertEqual(words("investigating", "brief edited"), "Brief changed and accepted, investigation started")
        XCTAssertEqual(words("changing", "assistant/dates-1234"), "Change started on assistant/dates-1234")
        for state in RequestState.allCases { XCTAssertFalse(words(state.rawValue).contains("_"), "\(state) has no words") }
    }
}
