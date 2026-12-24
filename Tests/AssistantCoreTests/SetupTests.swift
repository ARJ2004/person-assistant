@testable import AssistantCore
import XCTest

final class SetupTests: AppTestCase {
    private func setup(_ guide: String, questions: [QuestionDraft] = []) -> String {
        Answers.json(SetupOutput(guide: guide, questions: questions, checkCommands: [.init(command: "npm test", why: "Runs the tests")], words: ["orders", "PO"]))
    }
    private func folder(_ project: Project) throws -> URL { try XCTUnwrap(try app.store.folders(of: project.id).first).url }

    func testScanning() async throws {
        let project = try await app.addProject(files: [
            "package.json": #"{"scripts":{"test":"jest","build":"tsc","lint":"eslint .","start":"node ."}}"#, "package-lock.json": "{}",
            "src/orders.ts": "export class OrderService {}\nexport async function moveDate() {}\nconst x = 1", "src/b.ts": "export interface Order {}",
            "db/schema.sql": "CREATE TABLE IF NOT EXISTS orders (id int);\ncreate or replace view open_orders as select 1;",
            "node_modules/lib/index.js": "function hidden() {}", ".env": "DB_PASSWORD=hunter2hunter2", ".env.example": "DB_PASSWORD=hunter2hunter2",
            "config/secrets.yml": "nothing: here"])
        let scan = try await app.assistant.scan(project.id)
        XCTAssertEqual(scan.languages, ["TypeScript", "SQL"])
        XCTAssertEqual(scan.fileCount, 8)
        XCTAssertEqual(scan.suggestedCommands, ["npm ci", "npm run lint", "npm run test", "npm run build"])
        XCTAssertEqual(scan.secretFiles, [".env"], "Only the name, and not the example")
        let map = try String(contentsOf: ProjectKnowledge(store: app.store, paths: app.assistant.paths).codeMap(of: project.id), encoding: .utf8)
        XCTAssertEqual(Set(map.split(separator: "\n")), ["src/orders.ts: OrderService, moveDate", "src/b.ts: Order", "db/schema.sql: orders, open_orders"])
        XCTAssertTrue(app.sent.isEmpty)
    }

    func testTheInterviewAndSavingInTheRepository() async throws {
        let project = try await app.addProject()
        try app.play([.init(when: "Finish this project guide", answer: setup("# Orders\n\nFinal guide.")),
                      .init(when: "Write a short guide", answer: setup("# Orders\n\nDraft.", questions: [Answers.question("Who approves?")]))])
        try await app.assistant.startSetup(project)
        try await app.wait("questions") { app.assistant.setupDraft(of: project.id) != nil }
        var draft = try XCTUnwrap(app.assistant.setupDraft(of: project.id))
        XCTAssertFalse(draft.isFinal)
        XCTAssertEqual(try app.store.attention().map(\.need), ["Answer a few questions about Orders Portal."])
        let few = await problem { try await app.assistant.answerSetup(project, answers: []) }
        XCTAssertEqual(few, "Answer every question first, or leave one as \"Skip\".")
        try await app.assistant.answerSetup(project, answers: ["The finance head"])
        XCTAssertTrue(try app.store.attention().isEmpty, "Nothing waits on the user while the app works")
        try await app.wait("the guide") { app.assistant.setupDraft(of: project.id)?.isFinal == true }
        draft = try XCTUnwrap(app.assistant.setupDraft(of: project.id))
        XCTAssertEqual(draft.commands.map(\.command), ["npm test"])
        XCTAssertTrue(app.sent[1].prompt.contains("Who approves? Answer: The finance head"))
        XCTAssertEqual(try app.store.attention().map(\.need), ["Check the guide for Orders Portal before it's saved."])

        // The project was renamed while the guide was on the screen.
        var renamed = project
        renamed.name = "Orders"
        try app.assistant.save(renamed)
        let secret = await problem { try app.assistant.saveGuide("password: hunter2hunter2", for: project, inRepository: true, commands: [], words: []) }
        XCTAssertTrue(secret.contains("a password or key"))
        try app.assistant.saveGuide(draft.guide, for: project, inRepository: true, commands: [" npm test ", ""], words: ["orders", " PO"])
        XCTAssertEqual(try String(contentsOf: folder(project).appendingPathComponent("AGENTS.md"), encoding: .utf8), "# Orders\n\nFinal guide.\n")
        let saved = try XCTUnwrap(try app.store.project(project.id))
        XCTAssertEqual(saved.name, "Orders")
        XCTAssertEqual(saved.checkCommands, ["npm test"])
        XCTAssertEqual(saved.words, "orders, PO")
        XCTAssertNil(app.assistant.setupDraft(of: project.id))
        XCTAssertTrue(try app.store.attention().isEmpty)
        XCTAssertEqual(app.assistant.guideText(of: saved), "# Orders\n\nFinal guide.\n")
    }

    func testSavingOnThisMacLeavesTheRepositoryAlone() async throws {
        let project = try await app.addProject(files: ["CLAUDE.md": "In the repository", "a.py": ""])
        XCTAssertEqual(app.assistant.guideText(of: project), "In the repository")
        try app.assistant.saveGuide("Only here", for: project, inRepository: false, commands: [], words: [])
        XCTAssertEqual(try String(contentsOf: folder(project).appendingPathComponent("CLAUDE.md"), encoding: .utf8), "In the repository")
        XCTAssertEqual(app.assistant.guideText(of: project), "Only here\n")
        XCTAssertEqual(app.assistant.guideFile(of: project)?.path.hasPrefix(app.root.path), true)
        try app.assistant.saveGuide("Shared", for: project, inRepository: true, commands: [], words: [])
        XCTAssertEqual(try String(contentsOf: folder(project).appendingPathComponent("AGENTS.md"), encoding: .utf8), "Shared\n")
        XCTAssertEqual(app.assistant.guideText(of: try XCTUnwrap(try app.store.project(project.id))), "Shared\n")
    }

    func testAGuideThatIsALinkStaysOne() async throws {
        let project = try await app.addProject(files: ["CLAUDE.md": "Real", "a.py": ""]), link = try folder(project).appendingPathComponent("AGENTS.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: folder(project).appendingPathComponent("CLAUDE.md"))
        try app.assistant.saveGuide("New", for: project, inRepository: true, commands: [], words: [])
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType, .typeSymbolicLink)
        XCTAssertEqual(try String(contentsOf: link, encoding: .utf8), "New\n")
        try app.assistant.setupFlow.addGuideLine("A line", to: project)
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: link.path)[.type] as? FileAttributeType, .typeSymbolicLink)
    }

    /// A repository from someone else could link its guide to a private file, and the guide goes into every prompt.
    func testAGuideThatLeadsOutOfTheProjectIsntRead() async throws {
        let secret = app.base.appendingPathComponent("private.txt")
        try Data("PRIVATE WORDS".utf8).write(to: secret)
        let project = try await app.addProject(files: ["a.py": ""]), link = try folder(project).appendingPathComponent("AGENTS.md")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: secret)
        XCTAssertEqual(app.assistant.guideText(of: project), "")
        try Data("The real one".utf8).write(to: try folder(project).appendingPathComponent("CLAUDE.md"))
        XCTAssertEqual(app.assistant.guideText(of: project), "The real one")
        try Data(String(repeating: "नमस्ते ", count: 20_000).utf8).write(to: try folder(project).appendingPathComponent("CLAUDE.md"))
        XCTAssertTrue(app.assistant.guideText(of: project).hasSuffix("(The rest was cut.)"))
    }

    func testGuideLines() async throws {
        XCTAssertEqual(SetupFlow.adding("One\ntwo", to: "# A\n\nText\n\n"), "# A\n\nText\n\n## Learned from requests\n\n- One two\n")
        XCTAssertEqual(SetupFlow.adding("Two", to: "# A\n\n## Learned from requests\n\n- One\n"), "# A\n\n## Learned from requests\n\n- One\n- Two\n")
        XCTAssertEqual(SetupFlow.adding("Two", to: "## Learned from requests\n- One\n\n## Tests\nRun them.\n"), "## Learned from requests\n- One\n- Two\n\n## Tests\nRun them.\n")
        let project = try await app.addProject(files: ["AGENTS.md": "x", "a.py": ""]), file = try folder(project).appendingPathComponent("AGENTS.md")
        try Data([0x47, 0xFF, 0xFE, 0x00]).write(to: file)
        let words = await problem { try app.assistant.setupFlow.addGuideLine("Line", to: project) }
        XCTAssertEqual(words, "AGENTS.md couldn't be read, so the line wasn't added.")
        XCTAssertEqual(try Data(contentsOf: file).count, 4, "A guide that can't be read isn't written over")
        try FileManager.default.removeItem(at: file)
        try app.assistant.setupFlow.addGuideLine("Line", to: project)
        XCTAssertTrue(app.assistant.guideText(of: project).hasPrefix("# Orders Portal\n"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path), "Without a guide in the repository, it's kept on this Mac")
    }

    func testAFailedSetupAndANewStart() async throws {
        let project = try await app.addProject()
        try app.play([.init(when: "Write a short guide", act: "crash")])
        try await app.assistant.startSetup(project)
        let twice = await problem { try await app.assistant.startSetup(project) }
        XCTAssertEqual(twice, "Setup is already running for Orders Portal.")
        try await app.wait("the item") { try app.store.attention().first?.kind == .stuck }
        try app.play([.init(when: "Write a short guide", answer: setup("Guide"))])
        try await app.assistant.startSetup(project)
        XCTAssertTrue(try app.store.attention().isEmpty)
        try await app.wait("the guide") { try app.store.attention().first?.kind == .guide }
        XCTAssertEqual(try app.store.attention().count, 1)
    }

    // MARK: Scoring

    func testScoring() async throws {
        let project = try await app.addProject(files: ["AGENTS.md": "THEGUIDE", "src/orders.py": TestApp.orders])
        let id = try await app.reachReport(in: project)
        let empty = await problem { try app.assistant.addScoreCase(from: id, expected: [" "]) }
        XCTAssertEqual(empty, "Name at least one part that was really affected.")
        try app.assistant.addScoreCase(from: id, expected: ["src/orders.py", "invoice_total", " Delivery  date "])
        let test = try XCTUnwrap(try app.store.scoreCases(of: project.id).first)
        XCTAssertEqual(test.message, Answers.words)
        let before = app.sent.count
        try app.play(Answers.steps(first: [.init(when: "THEGUIDE", answer: Answers.report(Answers.reportBody("It changes invoice_total")))]))
        try await app.assistant.runScores(project)
        try await app.wait("both scores") { try app.store.scoreResults(of: test.id).count == 2 }
        let results = Dictionary(uniqueKeysWithValues: try app.store.scoreResults(of: test.id).map { ($0.setup, $0) })
        XCTAssertEqual(results[.none]?.found, ["src/orders.py", "Delivery  date"])
        XCTAssertEqual(try XCTUnwrap(results[.none]?.score), 2 / 3, accuracy: 0.001)
        XCTAssertEqual(results[.full]?.score, 1)
        XCTAssertEqual(app.sent[before...].filter { $0.prompt.contains("THEGUIDE") }.count, 1)
        // A setup can start while tests are being scored.
        try app.assistant.deleteScoreCase(test.id)
        XCTAssertTrue(try app.store.scoreResults(of: test.id).isEmpty)
    }

    func testEveryScoreCarriesOnAfterAQuit() async throws {
        let project = try await app.addProject(), id = try await app.reachReport(in: project)
        try app.assistant.addScoreCase(from: id, expected: ["orders.py"])
        let test = try XCTUnwrap(try app.store.scoreCases(of: project.id).first)
        try app.play([.init(when: Answers.investigateTask, act: "hang")])
        let before = app.sent.count
        try await app.assistant.runScores(project)
        try await app.wait("both") { app.sent.count == before + 2 }
        await app.assistant.prepareToQuit()
        try app.play(Answers.steps())
        try await app.restart()
        try await app.wait("both scores") { try app.store.scoreResults(of: test.id).count == 2 }
    }
}
