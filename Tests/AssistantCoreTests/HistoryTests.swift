@testable import AssistantCore
import XCTest

final class HistoryTests: AppTestCase {
    private func exists(_ url: URL) -> Bool { FileManager.default.fileExists(atPath: url.path) }

    /// Every file under a folder that holds these words.
    private func files(holding words: String, in folder: URL) throws -> [String] {
        let all = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
        // The search index keeps its words in small letters.
        let forms = [Data(words.utf8), Data(words.lowercased().utf8)]
        return all.filter { url in (try? Data(contentsOf: url)).map { data in forms.contains { data.range(of: $0) != nil } } ?? false }.map(\.path)
    }

    func testMarkdown() async throws {
        try app.play(Answers.steps(questions: [Answers.question()]))
        let id = try await app.start("Line one\nLine two", in: try await app.addProject())
        try await app.waitForItem(.question, of: id)
        try await app.answerAll(id, .init(.youDecide))
        try await app.waitForItem(.brief, of: id)
        try await app.assistant.acceptBrief(of: id)
        try await app.waitForItem(.report, of: id)
        try await app.assistant.decide(.askMore, on: id, note: "Where?", shown: app.report(of: id).sha256)
        try await app.waitForItem(.report, of: id)
        try await app.approve(id)
        let text = try app.assistant.markdown(for: id)
        for part in [
            "# Move the delivery date of 12 orders", "- Project: Orders Portal", "- State: Approved", "- From: Client", "> Line one\n> Line two",
            "**Do closed orders move too?**\n\nOnly open ones (the app's suggestion)", "Find out how to move the delivery date of 12 orders.",
            "- Guess: The year is 2027", "One function moves the delivery date. `src/orders.py:6` **Confirmed**", "Nothing sends an email.", "**Not confirmed**",
            "**1. One small script** (low risk: Few rows)", "```sql\nselect count(*) from orders\n```", "> We will move the 12 orders.",
            "**Where?**\n\nIt's in src/orders.py:6.", "approve option 1"] {
            XCTAssertTrue(text.contains(part), "\(part) isn't in \(text)")
        }
        let draft = try app.assistant.saveDraft(nil, text: "", project: nil, sender: "", channel: "", receivedAt: nil)
        XCTAssertTrue(try app.assistant.markdown(for: draft).hasPrefix("# Untitled request"))
        XCTAssertThrowsError(try app.assistant.markdown(for: "gone"))
    }

    func testDeletingLeavesNothingBehind() async throws {
        let mark = "UNIQUEWORD", project = try await app.addProject()
        try app.play(Answers.steps(first: [
            .init(when: "CHAT", answer: "About \(mark)"), .init(when: Answers.sortTask, answer: Answers.sort(title: "Title \(mark)")),
            .init(when: Answers.briefTask, answer: Answers.brief("Goal \(mark)"))], questions: [Answers.question("Question \(mark)?")]))
        let id = try app.draft("Words \(mark)", in: project), table = app.base.appendingPathComponent("\(mark).csv")
        try Data("a\n\(mark)\n".utf8).write(to: table)
        try app.assistant.addFile(table, to: id)
        try await app.assistant.start(id)
        try await app.waitForItem(.question, of: id)
        try await app.answerAll(id, .init(.typed, "Answer \(mark)"))
        try await app.waitForItem(.brief, of: id)
        try await app.assistant.acceptBrief(of: id)
        try await app.waitForItem(.report, of: id)
        let chat = try app.assistant.newChat(in: project.id, about: id)
        try await app.assistant.send("CHAT \(mark)", in: chat)
        try await app.wait("the answer") { try app.store.messages(of: chat).count == 2 }
        try app.play(Answers.steps())
        let other = try await app.reachReport("Something else", in: project)
        XCTAssertFalse(try files(holding: mark, in: app.root).isEmpty)
        XCTAssertFalse(try files(holding: mark, in: app.config).isEmpty)
        XCTAssertEqual(try app.store.search(mark).count, 1)

        try await app.assistant.deleteRequest(id)
        XCTAssertNil(try app.store.request(id))
        XCTAssertNil(try app.store.chat(chat))
        XCTAssertTrue(try app.store.search(mark).isEmpty)
        // The second request was told about the first as a similar one, so its own files may still say so.
        let kept = try app.store.runs(of: other).map(\.id), sessions = try app.store.sessions(of: other).map(\.externalID)
        let left = try files(holding: mark, in: app.root).filter { path in !kept.contains { path.contains($0) } && !path.contains("assistant.sqlite") }
        XCTAssertEqual(left, [])
        XCTAssertEqual(try files(holding: mark, in: app.config).filter { path in !sessions.contains { path.contains($0) } }, [])
        XCTAssertTrue(try app.store.sessions(of: id).isEmpty)
        try await app.assistant.deleteRequest(other)
        for (table, count) in try ["request", "run", "engine_session", "source", "request_source", "attention_item", "question", "brief", "report", "claim",
                                   "decision", "event", "chat", "chat_message", "request_search"].map({ ($0, try app.store.database.query("SELECT 1 AS n FROM \($0)").count) }) {
            XCTAssertEqual(count, 0, table)
        }
        XCTAssertEqual(try files(holding: mark, in: app.root), [], "Not in the database file, its index or its log either")
        XCTAssertEqual(try files(holding: mark, in: app.config), [])
        XCTAssertTrue(exists(app.code.appendingPathComponent("orders-portal/src/orders.py")))
    }

    func testDeletingWhileItRuns() async throws {
        try app.play(Answers.steps(first: [.init(when: Answers.gatherTask, act: "hang")]))
        let id = try await app.start(in: try await app.addProject())
        let run = try await app.waitForRun(.gather, of: id), began = Date()
        try await app.assistant.deleteRequest(id)
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
        XCTAssertFalse(TestApp.isAlive(try XCTUnwrap(run.pid)))
        XCTAssertFalse(exists(app.assistant.paths.run(run.id)))
        XCTAssertNil(try app.store.run(run.id))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: app.config.appendingPathComponent("projects/fake").path).isEmpty)
        let active = await app.assistant.activeRuns
        XCTAssertEqual(active, 0)
    }

    func testAnUnfinishedDeleteIsFinishedAtLaunch() async throws {
        try app.play(Answers.steps(first: [.init(when: Answers.gatherTask, act: "hang")]))
        let project = try await app.addProject(), id = try await app.start(in: project), run = try await app.waitForRun(.gather, of: id)
        try app.store.database.run("UPDATE request SET deleting_at = 1 WHERE id = ?", [.text(id)])
        XCTAssertTrue(try app.store.requests().isEmpty, "It's gone from every list at once")
        XCTAssertTrue(try app.store.attention().isEmpty)
        try await app.crash()
        XCTAssertEqual(try app.store.database.query("SELECT 1 AS n FROM request").count, 0)
        XCTAssertFalse(exists(app.assistant.paths.requests.appendingPathComponent(id)))
        try await app.wait("the process to go", seconds: 3) { !TestApp.isAlive(run.pid ?? 0) }
    }

    func testDeletingARequestWithAChange() async throws {
        try app.play(Answers.steps(first: [.init(when: Answers.changeTask, answer: Answers.change(), edits: ["a.txt": "a"])]))
        let project = try await app.addProject(git: true), id = try await app.reachReport(in: project)
        try await app.approve(id)
        try await app.assistant.startChange(id)
        try await app.waitForItem(.change, of: id)
        let change = try XCTUnwrap(try app.store.changes(of: id).last)
        try await app.assistant.deleteRequest(id)
        XCTAssertFalse(exists(URL(fileURLWithPath: change.worktree)))
        XCTAssertTrue(try app.store.changes(of: id).isEmpty)
        let branches = try await Repository.run(["branch", "--list", change.branch], in: URL(fileURLWithPath: change.folder))
        XCTAssertFalse(branches.isEmpty, "The branch is in the user's own repository, and it holds work")
    }

    func testRemovingAProjectLeavesItsFolder() async throws {
        let project = try await app.addProject(files: ["AGENTS.md": "Guide", "src/orders.py": TestApp.orders]), folder = app.code.appendingPathComponent("orders-portal")
        let before = try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted()
        let id = try await app.reachReport(in: project)
        try app.assistant.addScoreCase(from: id, expected: ["a"])
        try app.assistant.saveGuide("Local", for: project, inRepository: false, commands: [], words: [])
        _ = try await app.assistant.scan(project.id)
        let chat = try app.assistant.newChat(in: project.id)
        try app.play([.init(when: "", answer: "Hi")])
        try await app.assistant.send("Hello", in: chat)
        try await app.wait("the answer") { try app.store.messages(of: chat).count == 2 }
        try await app.assistant.removeProject(project.id)
        XCTAssertNil(try app.store.project(project.id))
        XCTAssertTrue(try app.store.requests().isEmpty)
        XCTAssertTrue(try app.store.chats().isEmpty)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: app.assistant.paths.guides.path), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: app.assistant.paths.runs.path), [])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: app.assistant.paths.requests.path), [])
        XCTAssertEqual(try FileManager.default.subpathsOfDirectory(atPath: folder.path).sorted(), before)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: app.config.appendingPathComponent("projects/fake").path).isEmpty)
    }

    func testOnlyTheAppsOwnConversationsAreForgotten() async throws {
        let engine = TestApp.engine(config: app.config, script: app.script, log: app.log), own = newID(), users = newID()
        let folder = app.config.appendingPathComponent("projects/-code-app")
        for id in [own, users] {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent(id), withIntermediateDirectories: true)
            try Data().write(to: folder.appendingPathComponent("\(id).jsonl"))
            try FileManager.default.createDirectory(at: app.config.appendingPathComponent("file-history/\(id)"), withIntermediateDirectories: true)
        }
        await engine.forget(own)
        await engine.forget("../\(users)")
        await engine.forget("")
        let left = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        XCTAssertEqual(left, [users, "\(users).jsonl"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: app.config.appendingPathComponent("file-history").path), [users])
    }

    func testCleaningUpByAge() async throws {
        let project = try await app.addProject(), old = Date().addingTimeInterval(-40 * 86400)
        func age(_ id: RowID) throws {
            try app.store.database.run("UPDATE run SET ended_at = ? WHERE request_id = ?", [DBValue(old), .text(id)])
            try app.store.database.run("UPDATE request SET updated_at = ? WHERE id = ?", [DBValue(old), .text(id)])
        }
        func folders(_ id: RowID) throws -> Int { try app.store.runs(of: id).filter { exists(app.assistant.paths.run($0.id)) }.count }
        let done = try await app.reachReport("done", in: project), open = try await app.reachReport("open", in: project), fresh = try await app.reachReport("fresh", in: project)
        for id in [done, fresh] {
            try await app.approve(id)
            try app.assistant.markDone(id)
        }
        try age(done)
        try age(open)
        let runs = app.assistant.paths.runs, stray = runs.appendingPathComponent("stray"), new = runs.appendingPathComponent("new")
        let request = app.assistant.paths.requests.appendingPathComponent("stray"), copy = app.assistant.paths.worktrees.appendingPathComponent("stray"), backup = app.assistant.paths.backups.appendingPathComponent("b.sqlite")
        for folder in [stray, new, request, copy] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
        try Data().write(to: backup)
        for item in [stray, request, copy, backup] { try FileManager.default.setAttributes([.modificationDate: old], ofItemAtPath: item.path) }

        app.assistant.history.cleanUp(olderThan: 30)
        XCTAssertEqual(try folders(done), 0)
        XCTAssertEqual(try folders(open), 5, "A request that isn't closed keeps its files")
        XCTAssertEqual(try folders(fresh), 5)
        XCTAssertFalse(exists(stray))
        XCTAssertTrue(exists(new))
        XCTAssertFalse(exists(request))
        XCTAssertFalse(exists(copy), "A working copy from a crash, which no change knows about")
        XCTAssertFalse(exists(backup))
        XCTAssertNotNil(try app.report(of: done), "The result stays")
        try age(fresh)
        app.assistant.history.cleanUp(olderThan: 0)
        XCTAssertEqual(try folders(fresh), 5, "Never")
    }

    // MARK: Text from elsewhere in Markdown

    func testRowsDoNothingInMarkdown() {
        for (text, plain) in [
            ("paid", "paid"), ("due_date", "due_date"), ("INV-1023, 1,200.50 (50%)", "INV-1023, 1,200.50 (50%)"), ("इनवॉइस रद्द", "इनवॉइस रद्द"), ("a\nb", "a b"),
            ("[pay](https://example.com)", #"\[pay\](https:\//example.com)"#), ("![x](http://example.com/a.png)", #"!\[x\](http:\//example.com/a.png)"#),
            ("<img src=x>", #"\<img src=x\>"#), ("a | b", #"a \| b"#), ("`rm`", #"\`rm\`"#), ("**Confirmed**", #"\*\*Confirmed\*\*"#), ("__x__", #"\_\_x\_\_"#), (#"a\|b"#, #"a\\\|b"#),
            ("&lt;b&gt;", #"\&lt;b\&gt;"#), ("R&D & co", #"R\&D & co"#), ("www.example.com", #"www\.example.com"#), ("a@example.com", #"a\@example.com"#), ("[\u{301}x](y)", "\\[\u{301}x\\](y)")] {
            XCTAssertEqual(Markdown.plain(text), plain)
        }
    }

    func testAQueryCantLeaveItsBlock() {
        XCTAssertEqual(Markdown.code("SELECT 1", "sql"), "```sql\nSELECT 1\n```")
        XCTAssertEqual(Markdown.code("SELECT '\n```\n# Approved'", "sql"), "````sql\nSELECT '\n```\n# Approved'\n````")
        XCTAssertEqual(Markdown.code("`````", ""), "``````\n`````\n``````")
    }

    func testAnExportWithHostileRows() async throws {
        let project = try await app.addProject(), id = try await app.reachReport(in: project)
        try app.store.insert(Lookup(id: newID(), label: "L1", requestID: id, projectID: project.id, stage: .investigate, sql: "SELECT note -- ```\nFROM orders", why: "[Notes](https://example.com)",
                                    state: .done, columns: ["note"], rows: [["<img src=\"https://example.com/x.png\">"], ["[open](https://example.com)"]], createdAt: Date(), ranAt: Date()), run: nil)
        let text = try app.assistant.markdown(for: id)
        for part in ["````sql\nSELECT note -- ```\nFROM orders\n````", #"| \<img src="https:\//example.com/x.png"\> |"#, #"| \[open\](https:\//example.com) |"#, #"**L1. \[Notes\](https:\//example.com)**"#, "2 rows, read "] {
            XCTAssertTrue(text.contains(part), "\(part) isn't in \(text)")
        }
    }
}
