import AppKit
import AssistantCore
import XCTest
@testable import PersonalAssistant

final class MessageCutTests: XCTestCase {
    func testAListStartsARequestAtEachItemAndTheOpeningGoesWithTheFirst() throws {
        let cut = try XCTUnwrap(MessageCut("Two things:\n1. Show the phone number\non the printed order.\n2. Fix the filter."))
        XCTAssertEqual(cut.parts, ["Two things:\n1. Show the phone number\non the printed order.", "2. Fix the filter."])
    }

    func testAListWithNoOpeningGivesOneRequestForEachItem() throws {
        let cut = try XCTUnwrap(MessageCut("- Show the phone number\n- Fix the filter"))
        XCTAssertEqual(cut.parts, ["- Show the phone number", "- Fix the filter"])
    }

    func testParagraphsAreCutAtBlankLines() throws {
        let cut = try XCTUnwrap(MessageCut("Change the date.\nIt's urgent.\n\nAlso add a column."))
        XCTAssertEqual(cut.parts, ["Change the date.\nIt's urgent.", "Also add a column."])
    }

    func testOneLineIsCutIntoSentencesButStaysWholeUntilTheUserSaysSo() throws {
        var cut = try XCTUnwrap(MessageCut("Change the date. Also add a column."))
        XCTAssertEqual(cut.parts, ["Change the date. Also add a column."])
        cut.toggle(1)
        XCTAssertEqual(cut.parts, ["Change the date.", "Also add a column."])
        cut.toggle(1)
        XCTAssertEqual(cut.parts.count, 1)
    }

    func testNoWordIsLostOrChanged() throws {
        for text in ["\n\n  1. One\n\n\n2. Two  \n", "नमस्ते।\n\nदूसरी बात: तारीख बदलो।\n", "a\nb\n\nc", "One. Two! Three?"] {
            XCTAssertEqual(try XCTUnwrap(MessageCut(text)).pieces.joined(), text)
        }
    }

    func testThereIsNothingToCutInOneShortMessage() {
        XCTAssertNil(MessageCut("Change the date"))
        XCTAssertNil(MessageCut("  \n \n"))
    }

    func testTheFirstPieceAlwaysStartsARequest() throws {
        var cut = try XCTUnwrap(MessageCut("a\nb"))
        cut.toggle(0)
        cut.toggle(9)
        XCTAssertEqual(cut.parts, ["a\nb"])
    }
}

final class ShortcutKeysTests: XCTestCase {
    func testAShortcutIsReadWithTheSignsMacOSUses() {
        XCTAssertEqual(ShortcutKeys.read(keyCode: 9, characters: "v", flags: [.command, .option]), .shortcut(.standard))
        guard case .shortcut(let all) = ShortcutKeys.read(keyCode: 49, characters: " ", flags: [.command, .option, .control, .shift]) else {
            return XCTFail("refused")
        }
        XCTAssertEqual(all.label, "⌃⌥⇧⌘Space")
    }

    func testAFunctionKeyWorksAlone() {
        guard case .shortcut(let key) = ShortcutKeys.read(keyCode: 96, characters: "\u{F708}", flags: []) else { return XCTFail("refused") }
        XCTAssertEqual(key.label, "F5")
        XCTAssertEqual(key.modifiers, 0)
    }

    func testShortcutsThatWouldBreakOtherAppsAreRefused() {
        for flags in [[], .shift, .command, [.command, .shift], .option] as [NSEvent.ModifierFlags] {
            guard case .refused = ShortcutKeys.read(keyCode: 9, characters: "v", flags: flags) else { return XCTFail("\(flags) was taken") }
        }
    }
}

final class BlockedFilesTests: XCTestCase {
    func testTheUsualListCoversSecretsInAnyFolder() {
        for path in [".env", "api/.env.production", "certs/live.pem", "secrets/db.yml", "api/secrets/a/b.txt", "home/.aws/config", "x/credentials-live.json"] {
            XCTAssertTrue(BlockedFiles.cover(path, by: Project.defaultBlockedFiles), path)
        }
    }
    func testOtherFilesAreNotCovered() {
        for path in ["config.json", "src/env.ts", "docs/secrets.md", "settings.py"] {
            XCTAssertFalse(BlockedFiles.cover(path, by: Project.defaultBlockedFiles), path)
        }
        XCTAssertTrue(BlockedFiles.cover("api/config.json", by: ["api/config.json"]))
        XCTAssertFalse(BlockedFiles.cover("web/config.json", by: ["api/config.json"]))
    }
}

final class WordsTests: XCTestCase {
    func testTheComparisonSaysWhetherTheGuideHelps() {
        XCTAssertNil(ScoreVerdict([]))
        XCTAssertTrue(ScoreVerdict([(1, 3, 4), (2, 2, 2)])?.words.hasPrefix("The guide helps: 5 of 6 parts found with the guide, 3 without it.") ?? false)
        XCTAssertTrue(ScoreVerdict([(2, 1, 4)])?.words.hasPrefix("The guide makes it worse") ?? false)
        XCTAssertTrue(ScoreVerdict([(2, 2, 4)])?.words.hasPrefix("The guide makes no difference") ?? false)
    }

    func testDatesReadLikeSpeech() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let now = Date(timeIntervalSince1970: 1_798_243_200) // 26 December 2026, 00:00 UTC
        XCTAssertTrue(When.words(now.addingTimeInterval(3600), now: now.addingTimeInterval(7200), calendar: calendar).hasPrefix("Today"))
        XCTAssertTrue(When.words(now.addingTimeInterval(-60), now: now, calendar: calendar).hasPrefix("Yesterday"))
        XCTAssertTrue(When.words(now.addingTimeInterval(-9 * 86400), now: now, calendar: calendar).contains("December"))
        XCTAssertTrue(When.words(now.addingTimeInterval(-400 * 86400), now: now, calendar: calendar).contains("2025"))
    }

    func testATitleBecomesAFileNameThatWorksEverywhere() {
        XCTAssertEqual(FilePanels.fileName("Rename \"Vendor\" to \"Supplier\": orders/print"), "Rename Vendor to Supplier orders print")
        XCTAssertEqual(FilePanels.fileName(" ../ "), "Request")
        XCTAssertEqual(FilePanels.fileName(String(repeating: "a", count: 200)).count, 80)
    }

    func testAMessageIsNamedByItsFirstWords() {
        XCTAssertEqual("\n\n  Change the date \nplease".firstWords, "Change the date")
        XCTAssertEqual(String(repeating: "word ", count: 40).firstWords.count, 90)
    }

    func testAFolderNameGivesAStartForTheProjectName() {
        XCTAssertEqual(ProjectName.guess(from: "orders-portal_api"), "Orders Portal Api")
    }
}

@MainActor
final class DraftEditorTests: XCTestCase {
    private var folder = FileManager.default.temporaryDirectory
    private func makeModel(projects: [String]) throws -> AppModel {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("shell-\(UUID().uuidString)")
        let assistant = try Assistant(paths: AppPaths(root: folder.appendingPathComponent("data")), engines: [])
        for name in projects {
            let code = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: code, withIntermediateDirectories: true)
            try assistant.addProject(name: name, folders: [code])
        }
        return AppModel(assistant: assistant)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func testASuggestionIsNeverTakenAsAChoice() throws {
        let model = try makeModel(projects: ["Orders Portal"])
        let editor = DraftEditor(model: model)
        editor.text = "Change the date"
        XCTAssertEqual(editor.suggestion, model.projects[0].id)
        XCTAssertNil(editor.projectID)
        XCTAssertFalse(editor.canStart)
        editor.projectID = model.projects[0].id
        XCTAssertTrue(editor.canStart)
    }

    func testADraftComesBackAsItWasLeft() throws {
        let model = try makeModel(projects: ["Orders Portal", "HR App"])
        let editor = DraftEditor(model: model)
        editor.text = "Change the date"
        editor.sender = "Client"
        editor.channel = "Email"
        editor.projectID = model.projects[1].id
        editor.close()
        let draft = try XCTUnwrap(editor.id)

        let again = DraftEditor(model: model)
        XCTAssertTrue(again.load(draft))
        XCTAssertEqual(again.text, "Change the date")
        XCTAssertEqual(again.sender, "Client")
        XCTAssertEqual(again.channel, "Email")
        XCTAssertEqual(again.projectID, model.projects[1].id)
    }

    func testTypingIsSavedByItself() async throws {
        let model = try makeModel(projects: ["Orders Portal"])
        let editor = DraftEditor(model: model)
        editor.text = "Change"
        editor.text = "Change the date"
        for _ in 0..<60 where editor.id == nil { try await Task.sleep(for: .milliseconds(50)) }
        let draft = try XCTUnwrap(editor.id)
        XCTAssertEqual(try model.store.sources(of: draft).map(\.text), ["Change the date"])
    }

    func testClosingWithNothingInItLeavesNoDraft() async throws {
        let model = try makeModel(projects: ["Orders Portal"])
        let editor = DraftEditor(model: model)
        editor.close()
        XCTAssertNil(editor.id)
        editor.text = "Something"
        editor.save()
        editor.text = ""
        editor.close()
        for _ in 0..<60 where try !model.store.requests().isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(try model.store.requests().isEmpty)
    }

    func testStartingEmptiesTheWindowAndRemembersTheSender() async throws {
        let model = try makeModel(projects: ["Orders Portal"])
        let editor = DraftEditor(model: model)
        editor.text = "Change the date"
        editor.sender = "Client, purchasing team"
        editor.projectID = model.projects[0].id
        let started = await editor.start()
        XCTAssertTrue(started, editor.problem ?? "")
        XCTAssertEqual(try model.store.requests().map(\.state), [.preparing])
        XCTAssertEqual(editor.text, "")
        XCTAssertNil(editor.id)
        XCTAssertEqual(model.settings.senders, ["Client, purchasing team"])
    }

    func testSplittingMakesOneRequestFromEachPartWithTheSameFacts() async throws {
        let model = try makeModel(projects: ["Orders Portal"])
        let editor = DraftEditor(model: model)
        editor.text = "1. Show the phone number\n2. Fix the filter"
        editor.sender = "Client"
        editor.projectID = model.projects[0].id
        editor.cut = MessageCut(editor.text)
        let isSplit = await editor.split(start: false)
        XCTAssertTrue(isSplit, editor.problem ?? "")
        let made = try model.store.requests()
        XCTAssertEqual(made.count, 2)
        XCTAssertEqual(Set(made.map(\.sender)), ["Client"])
        XCTAssertEqual(Set(try made.flatMap { try model.store.sources(of: $0.id).compactMap(\.text) }), ["1. Show the phone number", "2. Fix the filter"])
    }

    func testAFileCanBeAddedBeforeAnyWords() async throws {
        let model = try makeModel(projects: ["Orders Portal"])
        let editor = DraftEditor(model: model)
        let sheet = folder.appendingPathComponent("orders.csv")
        try Data("order,date\n1,5 Jan\n".utf8).write(to: sheet)
        editor.add([sheet])
        for _ in 0..<60 where editor.files.isEmpty { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertEqual(editor.files.map(\.originalName), ["orders.csv"])
        XCTAssertTrue(editor.hasContent)
    }

    func testAnOldExcelFileIsTurnedAwayWithAReason() async throws {
        let model = try makeModel(projects: ["Orders Portal"])
        let editor = DraftEditor(model: model)
        let sheet = folder.appendingPathComponent("orders.xls")
        try Data([0xD0, 0xCF]).write(to: sheet)
        editor.add([sheet])
        for _ in 0..<60 where editor.problem == nil { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(editor.problem?.contains(".xlsx") ?? false)
        XCTAssertTrue(editor.files.isEmpty)
    }
}
