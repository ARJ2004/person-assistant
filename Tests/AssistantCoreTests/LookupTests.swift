@testable import AssistantCore
import XCTest

/// Look-ups in every step, with fake-claude asking and a made-up database answering.
final class LookupTests: AppTestCase {
    private let results = "What the app looked up for you"

    private func ask(_ why: String, _ sql: String) -> LookupDraft { LookupDraft(id: "L1", sql: sql, why: why) }
    private func gather(asking drafts: [LookupDraft]) -> String {
        Answers.json(GatherOutput(places: [], similar: [], guesses: [], questions: [], lookups: drafts))
    }
    private func investigate(asking drafts: [LookupDraft]) -> String { Answers.json(InvestigateOutput(outcome: .lookups, lookups: drafts)) }
    private func check(asking drafts: [LookupDraft]) -> String { Answers.json(CheckOutput(verdicts: [], lookups: drafts)) }

    /// A report whose second claim rests on a look-up.
    private func report(_ lookup: String = "L2", quote: String = "INV-1023 | paid") -> String {
        var body = Answers.reportBody(claims: [
            .init(id: "c1", text: "One function moves the delivery date.", status: .found, evidence: [Answers.quote]),
            .init(id: "c2", text: "The invoice is paid now.", status: .found, evidence: [.init(file: "", line: 0, quote: quote, lookup: lookup)])])
        body.data = [.init(text: "Invoice INV-1023 is paid.", lookup: lookup)]
        return Answers.report(body)
    }
    private func verdicts(_ lookup: String = "L2", quote: String = "paid") -> String {
        Answers.json(CheckOutput(verdicts: [
            .init(claimID: "c1", verdict: .confirmed, note: "Read again.", evidence: [Answers.quote]),
            .init(claimID: "c2", verdict: .confirmed, note: "The row says so.", evidence: [.init(file: "", line: 0, quote: quote, lookup: lookup)])]))
    }

    private func connected(_ name: String = "Orders Portal") async throws -> Project {
        let project = try await app.addProject(name)
        _ = try await app.assistant.connectDatabase(FakeDatabase.string, sshHost: nil, for: project.id)
        return project
    }
    private func reachReport(in project: Project) async throws -> RowID {
        try await app.reachReport("Move invoice INV-1023 back to in progress", in: project)
    }
    private var everyStep: [TestApp.Step] {
        [.init(when: "CHECKED", answer: verdicts()), .init(when: Answers.checkTask, answer: check(asking: [ask("CHECKED", "SELECT count(*) FROM payments WHERE invoice_id = 1023")]), once: true),
         .init(when: Answers.investigateTask, answer: investigate(asking: [ask("INVESTIGATED", "SELECT number, status FROM invoices WHERE number = 'INV-1023'")]), once: true),
         .init(when: "INVESTIGATED", answer: report()),
         .init(when: Answers.gatherTask, answer: gather(asking: [ask("GATHERED", "SELECT id, number FROM invoices WHERE number ILIKE '%1023%'")]), once: true)]
            + [.init(when: "GATHERED", answer: Answers.gather())]
    }
    private func playEveryStep() throws {
        // The steps of a later stage come first, because their prompts hold the earlier look-ups too.
        try app.play([.init(when: Answers.sortTask, answer: Answers.sort()), .init(when: Answers.briefTask, answer: Answers.brief())] + everyStep)
        app.database.answer("ILIKE", ["id", "number"], [["1023", "INV-1023"]])
        app.database.answer("number, status", ["number", "status"], [["INV-1023", "paid"]])
        app.database.answer("payments", ["count"], [["2"]])
    }

    func testEachStepAsksAndGoesOn() async throws {
        let project = try await connected()
        try playEveryStep()
        let id = try await reachReport(in: project)

        let lookups = try app.assistant.lookups(of: id)
        XCTAssertEqual(lookups.map(\.label), ["L1", "L2", "L3"])
        XCTAssertEqual(lookups.map(\.stage), [.gather, .investigate, .check])
        XCTAssertEqual(lookups.map(\.state), [.done, .done, .done])
        XCTAssertEqual(lookups.map(\.why), ["GATHERED", "INVESTIGATED", "CHECKED"])
        XCTAssertEqual(lookups[1].rows, [["INV-1023", "paid"]])
        XCTAssertNotNil(lookups[1].ranAt)
        XCTAssertEqual(Set(lookups.map(\.source)), ["orders on db.internal.example.com, port 5432"])

        // Evidence from rows is compared by the app, and the second check needs its own.
        let claims = try app.store.claims(of: app.report(of: id).id)
        XCTAssertEqual(claims.map(\.verdict), [.confirmed, .confirmed], "\(claims)")
        XCTAssertEqual(claims[1].evidence.map(\.file), ["lookup:L2", "lookup:L2"])
        XCTAssertEqual(claims[1].evidence.map(\.matches), [true, true])
        XCTAssertEqual(try app.report(of: id).body.data, [.init(text: "Invoice INV-1023 is paid.", lookup: "L2")])

        // Each conversation went on, with the rows between markers of their own.
        for (task, why) in [(Answers.gatherTask, "GATHERED"), (Answers.checkTask, "CHECKED")] {
            let first = try XCTUnwrap(app.sent(with: task).first), next = try XCTUnwrap(app.sent.first { $0.prompt.hasPrefix("# \(results)") && $0.prompt.contains(why) })
            XCTAssertEqual(first.session, next.session)
            XCTAssertTrue(next.arguments.contains("--resume"))
            XCTAssertTrue(next.prompt.contains("You can look things up 3 more times"))
        }
        let marks = app.sent.flatMap { $0.prompt.matches(of: /<database id="([0-9a-f]{8})">/).map { String($0.1) } }
        XCTAssertEqual(Set(marks).count, marks.count)
        XCTAssertTrue(try XCTUnwrap(app.sent.first { $0.prompt.hasPrefix("# \(results)") }).prompt.contains(/\nRead at \d{4}-\d\d-\d\dT\d\d:\d\d:\d\d\S+\n\n/), "The rows say how old they are")
        XCTAssertTrue(app.sent.contains { $0.prompt.contains("number | status\nINV-1023 | paid\n(1 row)\n</database id=") })
        XCTAssertTrue(app.sent(with: Answers.checkTask)[0].prompt.contains("  look-up L2"), "The check knows where the statement comes from")
        XCTAssertTrue(app.sent(with: Answers.briefTask)[0].session == app.sent(with: Answers.gatherTask)[0].session)

        // Every run may read the list of tables, and is told how to ask.
        let run = try XCTUnwrap(try app.store.runs(of: id).first { $0.stage == .investigate })
        let tables = try XCTUnwrap(run.spec.extraFolders.last)
        XCTAssertTrue(try String(contentsOfFile: tables + "/tables.txt", encoding: .utf8).contains("public.payments.invoice_id integer -> public.invoices.id"))
        XCTAssertTrue(run.spec.rules.contains("\(tables)/tables.txt"))
        XCTAssertTrue(run.spec.rules.contains("PostgreSQL"))

        let text = try app.assistant.markdown(for: id)
        for part in ["### In the database now", "- Invoice INV-1023 is paid. (L2, read ", "**L2. INVESTIGATED**", "```sql\nSELECT number, status FROM invoices", "| number | status |\n| --- | --- |\n| INV-1023 | paid |", "`look-up L2` **Confirmed**"] {
            XCTAssertTrue(text.contains(part), "\(part) isn't in \(text)")
        }
        XCTAssertTrue(try app.store.questions(of: id).isEmpty, "They don't count as questions")
        XCTAssertTrue(try app.store.attention().allSatisfy { $0.kind == .report })
    }

    func testTheConnectionIsNowhereButInTheKeychain() async throws {
        let project = try await connected()
        try playEveryStep()
        app.database.answer("number, status", ["number", "status"], [["INV-1023", "paid"]])
        let id = try await reachReport(in: project)
        let chat = try app.assistant.newChat(in: project.id, about: id)
        try app.play([.init(when: "", answer: "Fine.")])
        try await app.assistant.send("Hello", in: chat)
        try await app.wait("the answer") { try app.store.messages(of: chat).count == 2 }
        app.database.fail(DatabaseProblem(.query, "permission denied for \"portal_reader\" with \(FakeDatabase.password) at db.internal.example.com"))
        let answer = try await app.assistant.askDatabase("SELECT id FROM invoices", of: project.id)
        XCTAssertEqual(answer.state, .failed)
        for word in ["portal_reader", FakeDatabase.password, "db.internal"] { XCTAssertFalse(answer.problem?.contains(word) ?? true, answer.problem ?? "") }
        await app.assistant.prepareToQuit()

        XCTAssertEqual(app.secrets.read(project.id), FakeDatabase.string)
        XCTAssertEqual(app.database.reachedWith.last?.password, FakeDatabase.password)
        let secrets = [FakeDatabase.password, "very%25secret", "very%secret"], places = ["db.internal.example.com", "portal_reader"]
        for sent in app.sent {
            for word in secrets + places { XCTAssertFalse(sent.prompt.contains(word) || sent.arguments.contains { $0.contains(word) }, word) }
        }
        for folder in [app.root, app.config, app.base] {
            let files = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: nil)?.compactMap { $0 as? URL } ?? []
            for file in files {
                guard let data = try? Data(contentsOf: file) else { continue }
                for word in secrets { XCTAssertNil(data.range(of: Data(word.utf8)), "\(word) is in \(file.lastPathComponent)") }
                // The host and the user are shown in the app, so they're in its database, and in no file an AI could read.
                if !file.path.contains("assistant.sqlite") { for word in places { XCTAssertNil(data.range(of: Data(word.utf8)), "\(word) is in \(file.path)") } }
            }
        }
    }

    // MARK: Limits and trouble

    func testARefusedQueryIsExplainedAndNeverRun() async throws {
        let project = try await connected()
        try app.play(Answers.steps(first: [
            .init(when: Answers.gatherTask, answer: gather(asking: [ask("One", "DELETE FROM invoices"), ask("Two", "SELECT card_number FROM payments"), ask("Three", "SELECT id FROM invoices")]), once: true),
            .init(when: results, answer: Answers.gather(), once: true)]))
        let id = try await app.start(in: project)
        try await app.waitForItem(.brief, of: id)
        let lookups = try app.assistant.lookups(of: id)
        XCTAssertEqual(lookups.map(\.state), [.refused, .refused, .done])
        XCTAssertEqual(app.database.asked, ["SELECT id FROM invoices"])
        let told = try XCTUnwrap(app.sent(with: results).first).prompt
        XCTAssertTrue(told.contains("The app didn't run this: Start with SELECT, WITH, SHOW or EXPLAIN."))
        XCTAssertTrue(told.contains("The app hides what's in card_number."))
        XCTAssertTrue(told.contains("(No rows)"))
        XCTAssertTrue(try app.store.attention().allSatisfy { $0.kind == .brief }, "A refused query isn't a problem of the connection")
    }

    func testADatabaseThatCantBeReachedIsOneItemAndTheWorkGoesOn() async throws {
        let project = try await connected()
        app.database.fail(DatabaseProblem(.connection, "db.internal.example.com, port 5432 didn't answer in time. If it's behind a VPN, check that the VPN is on."))
        try app.play(Answers.steps(first: [
            .init(when: Answers.gatherTask, answer: gather(asking: [ask("One", "SELECT id FROM invoices"), ask("Two", "SELECT id FROM payments")]), once: true),
            .init(when: results, answer: Answers.gather(), once: true),
            .init(when: Answers.investigateTask, answer: investigate(asking: [ask("AGAIN", "SELECT id FROM invoices")]), once: true),
            .init(when: Answers.checkTask, answer: Answers.check()), .init(when: "AGAIN", answer: Answers.report())]))
        let id = try await app.reachReport(in: project)
        XCTAssertEqual(try app.assistant.lookups(of: id).map(\.state), [.failed, .failed, .failed])
        XCTAssertEqual(app.database.asked.count, 2, "The second of a round doesn't wait for the same silence")
        let items = try app.store.attention().filter { $0.kind == .database }
        XCTAssertEqual(items.count, 1)
        XCTAssertEqual(items.first?.need, "The database of Orders Portal can't be reached.")
        XCTAssertTrue(items.first?.why.contains("VPN") ?? false)
        XCTAssertEqual(items.first?.blocksWork, false)
        XCTAssertTrue(try app.assistant.databaseLink(of: project.id)?.problem?.contains("VPN") ?? false)
        let told = try XCTUnwrap(app.sent.first { $0.prompt.hasPrefix("# \(results)") }).prompt
        XCTAssertTrue(told.contains("This look-up failed: The app couldn't reach the database."))
        XCTAssertTrue(told.contains("ask for no more look-ups"))
        XCTAssertFalse(told.contains("db.internal"))
        XCTAssertTrue(try app.assistant.markdown(for: id).contains("Failed. The app couldn't reach the database."))

        app.database.fail(nil)
        let link = try await app.assistant.testDatabase(of: project.id)
        XCTAssertNil(link.problem)
        XCTAssertTrue(try app.store.attention().allSatisfy { $0.kind != .database })
    }

    func testFourRoundsAndFiveInEach() async throws {
        let project = try await connected()
        let many = (1...7).map { ask("Number \($0)", "SELECT \($0) AS n") }
        try app.play(Answers.steps(first: [
            .init(when: "That was the last round", answer: gather(asking: [ask("One more", "SELECT 9")]), once: true),
            .init(when: "No look-ups are left", answer: Answers.gather()),
            .init(when: "# \(results)", answer: gather(asking: many)), .init(when: Answers.gatherTask, answer: gather(asking: many))]))
        let id = try await app.start(in: project)
        try await app.waitForItem(.brief, of: id)
        XCTAssertEqual(try app.assistant.lookups(of: id).count, 20)
        XCTAssertEqual(app.database.asked.count, 20)
        let runs = try app.store.runs(of: id).filter { $0.stage == .gather }
        XCTAssertEqual(runs.map { $0.spec.lookupRoundsLeft }, [4, 3, 2, 1, 0, 0])
        XCTAssertEqual(runs.map { ($0.spec.schema ?? "").contains("lookups") }, [true, true, true, true, false, false])
        XCTAssertTrue(app.sent.contains { $0.prompt.contains("You can look things up once more") })
    }

    func testAnswersThatDontFit() async throws {
        let project = try await connected(), id = try await app.reachReport(in: project), flow = app.assistant.flow
        var run = try XCTUnwrap(try app.store.runs(of: id).first { $0.stage == .investigate })
        XCTAssertNil(flow.problem(with: investigate(asking: [ask("a", "SELECT 1")]), of: run))
        XCTAssertEqual(flow.problem(with: investigate(asking: [ask("a", " ")]), of: run), "Each look-up needs its query in sql.")
        XCTAssertEqual(flow.problem(with: investigate(asking: []), of: run), "The outcome is lookups, but there are none.")
        XCTAssertEqual(flow.problem(with: report("L7"), of: run), "It names the look-up L7, which brought nothing back. There are none.")
        run.spec.lookupRoundsLeft = nil
        XCTAssertEqual(flow.problem(with: investigate(asking: [ask("a", "SELECT 1")]), of: run), "No look-ups are left. Finish with what you have.")
    }

    // MARK: Stopping, quitting and coming back

    private func hold(in project: Project) async throws -> RowID {
        app.database.hold(at: app.gate("database"))
        try app.play(Answers.steps(first: [
            .init(when: Answers.gatherTask, answer: gather(asking: [ask("One", "SELECT 1 AS one"), ask("Two", "SELECT 2 AS two")]), once: true), .init(when: results, answer: Answers.gather())]))
        let id = try await app.start(in: project)
        try await app.wait("the first query") { app.database.asked.count == 1 }
        XCTAssertEqual(try app.assistant.lookups(of: id).map(\.state), [.waiting, .waiting])
        XCTAssertEqual(app.assistant.live.snapshot().values.first?.activity, "Looking in the database: One")
        return id
    }

    func testAQuitInTheMiddleAsksAgain() async throws {
        let id = try await hold(in: try await connected()), began = Date()
        await app.assistant.prepareToQuit()
        XCTAssertLessThan(Date().timeIntervalSince(began), 5, "Quitting doesn't wait for a database that says nothing")
        XCTAssertEqual(app.database.stopped, 1)
        XCTAssertEqual(try app.assistant.lookups(of: id).map(\.state), [.waiting, .waiting])
        XCTAssertTrue(try app.store.attention().isEmpty)
        try await app.restart()
        app.open(gate: "database")
        try await app.waitForItem(.brief, of: id)
        XCTAssertEqual(try app.assistant.lookups(of: id).map(\.state), [.done, .done])
        XCTAssertEqual(app.sent(with: Answers.gatherTask).count, 1, "The step itself isn't done twice")
        XCTAssertEqual(app.sent(with: results).count, 1)
    }

    func testACrashInTheMiddleAsksAgain() async throws {
        let id = try await hold(in: try await connected())
        try await app.crash()
        app.open(gate: "database")
        try await app.waitForItem(.brief, of: id)
        XCTAssertEqual(try app.assistant.lookups(of: id).map(\.state), [.done, .done])
        XCTAssertEqual(app.sent(with: Answers.gatherTask).count, 1)
    }

    func testStoppingAndTryingAgain() async throws {
        let id = try await hold(in: try await connected())
        try await app.assistant.stop(id)
        try await app.wait("the query to stop") { app.database.stopped == 1 }
        try await app.waitUntilIdle()
        XCTAssertEqual(try app.state(of: id), .stuck)
        XCTAssertEqual(try app.assistant.lookups(of: id).map(\.state), [.failed, .failed], "Nothing is shown as still going on")
        app.open(gate: "database")
        try await app.assistant.retry(id)
        try await app.waitForItem(.brief, of: id)
        XCTAssertEqual(try app.assistant.lookups(of: id).map(\.state), [.done, .done])
        XCTAssertEqual(app.sent(with: Answers.gatherTask).count, 1, "It goes on where it was")
    }

    func testAConversationThatIsGoneIsBuiltAgainWithTheRows() async throws {
        let project = try await connected()
        try playEveryStep()
        app.database.hold(at: app.gate("database"))
        let id = try await app.start("Move invoice INV-1023 back", in: project)
        try await app.wait("the first query") { app.database.asked.count == 1 }
        try FileManager.default.removeItem(at: app.config.appendingPathComponent("projects"))
        app.open(gate: "database")
        try await app.waitForItem(.brief, of: id)
        let rebuilt = try XCTUnwrap(app.sent.last { $0.prompt.contains("GATHERED") && $0.prompt.contains(Answers.gatherTask) })
        XCTAssertTrue(rebuilt.arguments.contains("--session-id"))
        XCTAssertTrue(rebuilt.prompt.contains("1023 | INV-1023"))
        XCTAssertTrue(rebuilt.prompt.contains("Move invoice INV-1023 back"), "The whole task is there too")
    }

    // MARK: Where it never happens

    func testNoLookUpsInOtherSteps() async throws {
        let project = try await connected()
        for stage in [Stage.sort, .brief, .change, .findRequests, .setup, .score] { XCTAssertFalse(DatabaseFlow.stages.contains(stage)) }
        for schema in [Schemas.sort, Schemas.brief, Schemas.change, Schemas.findRequests, Schemas.setup, Schemas.gather(questionsLeft: 3), Schemas.check, Schemas.investigate(questionsLeft: 0, mayAnswer: true)] {
            XCTAssertFalse(schema.contains("lookup"), schema)
        }
        // Steps that ask all the same get nothing.
        let asks = #""lookups":[{"sql":"SELECT 1","why":"x"}]"#
        try app.play([.init(when: Answers.sortTask, answer: #"{"type":"bug","title":"A title","reason":"b",\#(asks)}"#),
                      .init(when: Answers.briefTask, answer: #"{"goal":"a","background":[],"limits":[],"finished_when":[],\#(asks)}"#)] + Answers.steps())
        let id = try await app.start(in: project)
        try await app.waitForItem(.brief, of: id)
        let runs = try app.store.runs(of: id)
        for run in runs where [.sort, .brief].contains(run.stage) {
            XCTAssertNil(run.spec.lookupRoundsLeft)
            XCTAssertFalse(run.spec.rules.contains("The project's database"))
            XCTAssertFalse(run.spec.extraFolders.contains { $0.contains("/databases/") })
        }
        XCTAssertEqual(app.database.asked, [])
        for stage in [Stage.change, .findRequests, .sort] {
            var run = try XCTUnwrap(runs.first)
            run.stage = stage
            let refused = await problem { _ = try await app.assistant.databases.lookUp(for: run) { _ in } }
            XCTAssertEqual(refused, "This step can't look anything up.")
        }
    }

    func testAProjectWithoutADatabaseIsAsBefore() async throws {
        let project = try await app.addProject(), id = try await app.reachReport(in: project)
        for run in try app.store.runs(of: id) {
            XCTAssertNil(run.spec.lookupRoundsLeft)
            XCTAssertFalse((run.spec.schema ?? "").contains("lookup"))
            XCTAssertFalse(run.spec.rules.contains("The project's database"))
            XCTAssertFalse(run.spec.prompt.contains("isn't connected to this project's database"))
        }
        XCTAssertFalse(try app.assistant.markdown(for: id).contains("In the database now"))
        XCTAssertTrue(try app.store.attention().allSatisfy { $0.kind == .report })
    }

    // MARK: Asking for the connection

    private let withPostgres = ["src/orders.py": TestApp.orders, "requirements.txt": "psycopg2==2.9"]

    func testTheConnectionIsAskedForOnceAndNothingWaits() async throws {
        let project = try await app.addProject(files: withPostgres)
        let id = try await app.reachReport(in: project)
        try await app.wait("the item") { try app.store.attention().contains { $0.kind == .database } }
        let item = try XCTUnwrap(try app.store.attention().first { $0.kind == .database })
        XCTAssertEqual(item.need, "Connect the PostgreSQL database of Orders Portal?")
        XCTAssertEqual(item.projectID, project.id)
        XCTAssertNil(item.requestID)
        XCTAssertFalse(item.blocksWork)
        XCTAssertTrue(app.sent(with: Answers.investigateTask)[0].prompt.contains("nobody has looked at its rows"))
        XCTAssertTrue(try app.assistant.markdown(for: id).contains("The project's database isn't connected"))
        // Put away without an answer, it doesn't come back by itself.
        try app.store.close(item.id)
        _ = try await app.reachReport("Another", in: project)
        XCTAssertFalse(try app.store.attention().contains { $0.kind == .database })
    }

    func testNotForThisProject() async throws {
        let project = try await app.addProject(files: withPostgres)
        _ = try await app.reachReport(in: project)
        try await app.wait("the item") { try app.store.attention().contains { $0.kind == .database } }
        XCTAssertFalse(app.assistant.isDatabaseDeclined(project.id))
        try app.assistant.declineDatabase(of: project.id)
        XCTAssertTrue(app.assistant.isDatabaseDeclined(project.id))
        let id = try await app.reachReport("Another", in: project)
        XCTAssertFalse(try app.store.attention().contains { $0.kind == .database })
        XCTAssertFalse(app.sent(with: Answers.investigateTask).last?.prompt.contains("nobody has looked at its rows") ?? true)
        XCTAssertFalse(try app.assistant.markdown(for: id).contains("In the database now"))
        _ = try await app.assistant.connectDatabase(FakeDatabase.string, sshHost: nil, for: project.id)
        XCTAssertFalse(app.assistant.isDatabaseDeclined(project.id), "Still possible, and then it counts")
    }

    func testConnecting() async throws {
        let project = try await app.addProject()
        XCTAssertNil(try app.assistant.databaseLink(of: project.id))
        app.database.fail(DatabaseProblem(.connection, "The server doesn't accept the user name or the password."))
        let refused = await problem { _ = try await app.assistant.connectDatabase(FakeDatabase.string, sshHost: nil, for: project.id) }
        XCTAssertEqual(refused, "The server doesn't accept the user name or the password.")
        XCTAssertNil(try app.assistant.databaseLink(of: project.id), "Nothing is saved when it fails")
        XCTAssertNil(app.secrets.read(project.id))
        app.database.fail(nil)
        let odd = await problem { _ = try await app.assistant.connectDatabase(FakeDatabase.string, sshHost: "-oProxyCommand=x", for: project.id) }
        XCTAssertTrue(odd.contains("SSH host"))

        let link = try await app.assistant.connectDatabase(FakeDatabase.string, sshHost: "bastion", for: project.id)
        XCTAssertEqual(link, try app.assistant.databaseLink(of: project.id).map { var saved = $0; saved.testedAt = link.testedAt; return saved })
        XCTAssertEqual([link.host, link.database, link.user, link.sshHost], ["db.internal.example.com", "orders", "portal_reader", "bastion"])
        XCTAssertEqual(link.port, 5432)
        XCTAssertEqual(link.canWrite, true)
        XCTAssertEqual(app.database.reachedWith.last?.sshHost, "bastion")
        XCTAssertTrue(app.assistant.readOnlyUserScript(for: link).contains("GRANT CONNECT ON DATABASE \"orders\""))

        try app.assistant.setHiddenColumns([" status ", "Status", ""], of: project.id)
        XCTAssertEqual(try app.assistant.databaseLink(of: project.id)?.hiddenColumns, ["status"])
        let answer = try await app.assistant.askDatabase("SELECT status FROM invoices", of: project.id)
        XCTAssertEqual(answer.state, .refused)
        let tables = app.assistant.paths.tables(of: project.id).appendingPathComponent("tables.txt")
        XCTAssertTrue(try String(contentsOf: tables, encoding: .utf8).contains("public.invoices.status text (hidden)"))

        // After a restart, the string comes from the Keychain.
        try await app.restart()
        _ = try await app.assistant.askDatabase("SELECT id FROM invoices", of: project.id)
        XCTAssertEqual(app.database.reachedWith.last?.password, FakeDatabase.password)

        try await app.assistant.disconnectDatabase(of: project.id)
        XCTAssertNil(try app.assistant.databaseLink(of: project.id))
        XCTAssertNil(app.secrets.read(project.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: tables.path))
        let gone = await problem { _ = try await app.assistant.askDatabase("SELECT 1", of: project.id) }
        XCTAssertEqual(gone, "No database is connected to this project.")
        _ = try await app.assistant.connectDatabase(FakeDatabase.string, sshHost: nil, for: project.id)
        XCTAssertEqual(try app.assistant.databaseLink(of: project.id)?.hiddenColumns, ["status"], "The list outlasts the connection")
    }

    /// Taken away while the server is still being tried, the project leaves no string behind.
    func testAProjectThatGoesWhileItsConnected() async throws {
        let project = try await app.addProject()
        app.database.holdChecks(at: app.gate("check"))
        let assistant = app.assistant, place = project.id
        let work = Task { try await assistant.connectDatabase(FakeDatabase.string, sshHost: nil, for: place) }
        try await app.wait("the server to be tried") { app.database.reachedWith.count == 1 }
        try await app.assistant.removeProject(project.id)
        app.open(gate: "check")
        let result = await work.result
        XCTAssertThrowsError(try result.get()) { XCTAssertEqual($0.localizedDescription, "That project no longer exists.") }
        XCTAssertNil(app.secrets.read(project.id))
        XCTAssertNil(try app.assistant.databaseLink(of: project.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.assistant.paths.tables(of: project.id).path))
    }

    /// The same when the connection was only being changed. The earlier string doesn't come back.
    func testAProjectThatGoesWhileItsConnectionChanges() async throws {
        let project = try await connected()
        app.database.holdChecks(at: app.gate("check"))
        let count = app.database.reachedWith.count
        let assistant = app.assistant, place = project.id
        let work = Task { try await assistant.connectDatabase(FakeDatabase.string, sshHost: nil, for: place) }
        try await app.wait("the server to be tried") { app.database.reachedWith.count > count }
        try await app.assistant.removeProject(project.id)
        app.open(gate: "check")
        _ = await work.result
        XCTAssertNil(app.secrets.read(project.id))
    }

    /// Rows of the database that was connected before aren't taken for the ones of today's.
    func testRowsFromAnotherDatabaseAreMarked() async throws {
        let project = try await connected()
        try playEveryStep()
        let id = try await reachReport(in: project), prompts = app.assistant.flow.prompts
        let words = "This is from another database than the one that's connected now"
        XCTAssertFalse(try XCTUnwrap(prompts.savedLookups(id)).contains(words))
        XCTAssertFalse(try app.assistant.markdown(for: id).contains("From another database"))
        let link = try await app.assistant.connectDatabase(FakeDatabase.string.replacingOccurrences(of: "/orders", with: "/staging"), sshHost: nil, for: project.id)
        let saved = try XCTUnwrap(prompts.savedLookups(id))
        XCTAssertEqual(saved.components(separatedBy: words).count, 4)
        XCTAssertFalse(saved.contains("db.internal"), "The AI isn't told which")
        XCTAssertTrue(try app.assistant.markdown(for: id).contains("From another database than the one that's connected now."))
        XCTAssertTrue(try app.assistant.lookups(of: id).allSatisfy { $0.isElsewhere(than: link) })
        let again = try await app.assistant.lookAgain(id)
        XCTAssertTrue(again.allSatisfy(\.isElsewhere))
        XCTAssertEqual(again[0].now.source, link.source)
    }

    func testWhetherTheWayIsEncryptedIsKept() async throws {
        let project = try await app.addProject()
        app.database.encrypts(false)
        var link = try await app.assistant.connectDatabase(FakeDatabase.string, sshHost: nil, for: project.id)
        XCTAssertEqual(try app.assistant.databaseLink(of: project.id)?.isEncrypted, false)
        XCTAssertTrue(link.isExposed)
        app.database.encrypts(true)
        link = try await app.assistant.testDatabase(of: project.id)
        XCTAssertEqual(link.isEncrypted, true)
        XCTAssertFalse(link.isExposed)
        app.database.encrypts(false)
        link = try await app.assistant.connectDatabase(FakeDatabase.string, sshHost: "bastion", for: project.id)
        XCTAssertFalse(link.isExposed, "SSH encrypts it")
        for host in ["localhost", "127.0.0.1", "::1"] { link.sshHost = nil; link.host = host; XCTAssertFalse(link.isExposed, host) }
    }

    func testLongResultsAreCut() async throws {
        let project = try await connected()
        app.database.answer("invoices", ["id", "note"], (1...50).map { ["\($0)", String(repeating: "x", count: 501)] }, isCut: false)
        let answer = try await app.assistant.askDatabase("SELECT id, note FROM invoices", of: project.id)
        XCTAssertTrue(answer.isCut)
        XCTAssertLessThan(answer.rows.count, 50)
        XCTAssertLessThanOrEqual(answer.lines.joined().count, DatabaseFlow.longestResult)
        XCTAssertEqual(answer.rows[0][1], String(repeating: "x", count: 500) + "… (cut)")
    }

    // MARK: Afterwards

    func testLookingAgain() async throws {
        let project = try await connected()
        try playEveryStep()
        let id = try await reachReport(in: project)
        app.database.answer("number, status", ["number", "status"], [["INV-1023", "in progress"]])
        let differences = try await app.assistant.lookAgain(id)
        XCTAssertEqual(differences.map(\.before.label), ["L1", "L2", "L3"])
        XCTAssertEqual(differences.map(\.hasChanged), [false, true, false])
        XCTAssertEqual(differences[1].now.rows, [["INV-1023", "in progress"]])
        XCTAssertEqual(try app.assistant.lookups(of: id)[1].rows, [["INV-1023", "paid"]], "What's saved stays")
        app.database.fail(DatabaseProblem(.connection, "Nothing answers."))
        let words = await problem { _ = try await app.assistant.lookAgain(id) }
        XCTAssertEqual(words, "Nothing answers.")
    }

    func testAReportFromBeforeIsTakenUpAgain() async throws {
        let project = try await app.addProject(files: withPostgres), id = try await app.reachReport(in: project)
        let early = await problem { try await app.assistant.investigateWithDatabase(id) }
        XCTAssertEqual(early, "Connect the project's database first.")
        _ = try await app.assistant.connectDatabase(FakeDatabase.string, sshHost: nil, for: project.id)
        app.database.answer("number, status", ["number", "status"], [["INV-1023", "paid"]])
        try app.play([.init(when: "database is connected now", answer: investigate(asking: [ask("NOW", "SELECT number, status FROM invoices")]), once: true),
                      .init(when: Answers.checkTask, answer: verdicts("L1")), .init(when: "NOW", answer: report("L1"))])
        try await app.assistant.investigateWithDatabase(id)
        try await app.waitForItem(.report, of: id)
        let last = try app.report(of: id)
        XCTAssertEqual(last.version, 2)
        XCTAssertEqual(last.body.data?.first?.lookup, "L1")
        XCTAssertEqual(try app.store.claims(of: last.id).map(\.verdict), [.confirmed, .confirmed])
        XCTAssertEqual(app.sent(with: "database is connected now").first?.session, app.sent(with: Answers.investigateTask).first?.session)
    }

    func testAskMoreMayLook() async throws {
        let project = try await connected(), id = try await app.reachReport(in: project)
        try app.play([.init(when: Answers.askTask, answer: investigate(asking: [ask("ASKED", "SELECT id FROM payments")]), once: true), .init(when: "ASKED", answer: Answers.reply("There are none."))])
        try await app.assistant.decide(.askMore, on: id, note: "Any payments?", shown: app.report(of: id).sha256)
        try await app.waitForItem(.report, of: id)
        XCTAssertEqual(try app.store.followUps(of: id).last?.answer, "There are none.")
        XCTAssertEqual(try app.assistant.lookups(of: id).map(\.why), ["ASKED"])
    }

    func testDeleting() async throws {
        let project = try await connected()
        try playEveryStep()
        let id = try await reachReport(in: project), other = try await connected("Other")
        let chat = try app.assistant.newChat(in: project.id)
        try app.play([.init(when: "", answer: "Fine.")])
        try await app.assistant.send("Hello", in: chat)
        try await app.wait("the answer") { try app.store.messages(of: chat).count == 2 }
        try app.store.insert(Lookup(id: newID(), label: "L1", chatID: chat, projectID: project.id, stage: .chat, sql: "SELECT 1", why: "", createdAt: Date()), run: nil)
        try await app.assistant.deleteRequest(id)
        XCTAssertEqual(try app.store.database.query("SELECT id FROM lookup").count, 1)
        try await app.assistant.deleteChat(chat)
        XCTAssertEqual(try app.store.database.query("SELECT id FROM lookup").count, 0)
        XCTAssertNotNil(app.secrets.read(project.id))
        try await app.assistant.removeProject(project.id)
        XCTAssertNil(app.secrets.read(project.id))
        XCTAssertNotNil(app.secrets.read(other.id))
        XCTAssertEqual(try app.store.database.query("SELECT project_id FROM project_database").compactMap { $0.string("project_id") }, [other.id])
        XCTAssertTrue(app.database.closed.contains(project.id))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: app.root.appendingPathComponent("databases").path).filter { $0.contains(project.id) }, [])
    }

    // MARK: Chat

    private func chat(_ steps: [TestApp.Step]) async throws -> RowID {
        let project = try await connected()
        try app.play(steps)
        return try app.assistant.newChat(in: project.id)
    }
    private func messages(_ chat: RowID) throws -> [String] { try app.store.messages(of: chat).map { "\($0.author.rawValue): \($0.text)" } }

    func testAChatLooksThingsUp() async throws {
        let asking = "I'll look.\n\n```lookup The invoice and its status\nSELECT number, status FROM invoices\n```\n```lookup\n-- Its payments\nSELECT id FROM payments\n```"
        let chat = try await chat([.init(when: "second", answer: "Two."), .init(when: "# \(results)", answer: "It's paid."), .init(when: "first", answer: asking)])
        app.database.answer("number, status", ["number", "status"], [["INV-1023", "paid"]])
        try await app.assistant.send("My first", in: chat)
        try await app.wait("the answer") { try app.store.messages(of: chat).count == 3 }
        XCTAssertEqual(try messages(chat), ["user: My first", "assistant: I'll look.", "assistant: It's paid."])
        let lookups = try app.assistant.lookups(ofChat: chat), said = try app.store.messages(of: chat)
        XCTAssertEqual(lookups.map(\.why), ["The invoice and its status", "Its payments"])
        XCTAssertEqual(lookups.map(\.sql), ["SELECT number, status FROM invoices", "SELECT id FROM payments"])
        XCTAssertEqual(lookups.map(\.state), [.done, .done])
        XCTAssertTrue(lookups.allSatisfy { $0.createdAt > said[1].createdAt && $0.createdAt < said[2].createdAt }, "They stand between the messages")
        XCTAssertEqual(app.sent[1].session, app.sent[0].session)
        XCTAssertTrue(app.sent[1].prompt.contains("INV-1023 | paid"))

        // The conversation is gone, so the next message brings along what was looked up.
        try FileManager.default.removeItem(at: app.config.appendingPathComponent("projects"))
        try await app.assistant.send("The second", in: chat)
        try await app.wait("the next answer") { try app.store.messages(of: chat).count == 5 }
        let rebuilt = try XCTUnwrap(app.sent.last)
        let order = ["Developer: My first", "You: I'll look.", "You looked this up.", "INV-1023 | paid", "You: It's paid.", "The second"].compactMap { rebuilt.prompt.range(of: $0)?.lowerBound }
        XCTAssertEqual(order.count, 6, rebuilt.prompt)
        XCTAssertEqual(order, order.sorted())
    }

    func testAChatStopsAfterFourRounds() async throws {
        let chat = try await chat([.init(when: "", answer: "```lookup More\nSELECT 1\n```")])
        try await app.assistant.send("Go on for ever", in: chat)
        try await app.wait("the end") { try app.store.messages(of: chat).last?.author == .problem }
        XCTAssertEqual(try messages(chat).count, 2, "A message that's only a query isn't shown")
        XCTAssertEqual(app.database.asked.count, 4)
        XCTAssertNil(try app.store.openRun(of: chat))
    }

    func testStoppingAndQuittingInAChat() async throws {
        let chat = try await chat([.init(when: "# \(results)", answer: "Done."), .init(when: "", answer: "```lookup One\nSELECT 1\n```")])
        app.database.hold(at: app.gate("database"))
        try await app.assistant.send("Hello", in: chat)
        try await app.wait("the query") { app.database.asked.count == 1 }
        let refused = await problem { try await app.assistant.send("More", in: chat) }
        XCTAssertEqual(refused, "Wait for the answer, or stop it first.")
        try await app.restart()
        try await app.wait("the query again") { app.database.asked.count == 2 }
        try await app.assistant.stopChat(chat)
        try await app.wait("the message") { try app.store.messages(of: chat).count == 2 }
        XCTAssertEqual(try messages(chat).last, "problem: You stopped this answer.")
        XCTAssertEqual(try app.assistant.lookups(ofChat: chat).map(\.state), [.failed])
        app.open(gate: "database")
        try await app.assistant.send("Again", in: chat)
        try await app.wait("the answer") { try messages(chat).last == "assistant: Done." }
    }

    func testBlocksInAChatAnswer() {
        XCTAssertEqual(LookupBlocks.read("Plain ```sql\nSELECT 1\n```").asked, [])
        XCTAssertEqual(LookupBlocks.read("```lookup open\nSELECT 1").asked, [], "Cut off in the middle")
        let odd = LookupBlocks.read("a\n\n  ````lookup: why?\nSELECT '```'\n```\n````\nb")
        XCTAssertEqual(odd.asked, [LookupDraft(sql: "SELECT '```'\n```", why: "why?")])
        XCTAssertEqual(odd.text, "a\n\nb")
        XCTAssertEqual(LookupBlocks.read("```lookup empty\n\n```").asked, [])
    }

    // MARK: Saved by earlier versions

    func testReportsFromBeforeStillFit() throws {
        let old = #"{"changes":[],"claims":[{"evidence":[{"file":"a.py","line":3,"quote":"x = 1"}],"id":"c1","status":"found","text":"t"}],"one_line":"o","open_questions":[],"options":[],"reply":{"english":"e","hinglish":"h"},"test":[],"today":[],"undo":[]}"#
        let body = try JSON.decode(ReportBody.self, from: old)
        XCTAssertNil(body.data)
        XCTAssertNil(body.claims[0].evidence[0].lookup)
        XCTAssertEqual(try JSON.encode(body), old, "Its hash, which an approval is tied to, stays the same")
        XCTAssertThrowsError(try JSON.decode(ReportBody.ClaimDraft.Quote.self, from: #"{"quote":"x"}"#), "A quote needs a place")
        XCTAssertEqual(try JSON.decode(ReportBody.ClaimDraft.Quote.self, from: #"{"quote":"x","lookup":"L1","file":null,"line":null}"#).place, "lookup:L1")
    }

    func testDataOfAnEarlierVersionIsKept() throws {
        let folder = app.base.appendingPathComponent("old", isDirectory: true), file = folder.appendingPathComponent("a.sqlite")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            let database = try Database(url: file)
            try Schema.migrate(database, backupFolder: nil, steps: [Schema.steps[0]])
            try database.script("""
                INSERT INTO project (id, name, created_at) VALUES ('p', 'Orders Portal', 1);
                INSERT INTO request (id, project_id, state, created_at, updated_at) VALUES ('r', 'p', 'report_ready', 1, 1);
                INSERT INTO chat (id, project_id, title, created_at, updated_at) VALUES ('c', 'p', 'A chat', 1, 1);
                INSERT INTO run (id, request_id, engine, stage, state, spec_json, queued_at)
                  VALUES ('u', 'r', 'claude_code', 'gather', 'succeeded', '{"access":"readProject","blockedFiles":[],"conversation":{"oneOff":{}},"extraFolders":[],"images":[],"maxTurns":1,"prompt":"p","quietTimeout":1,"rules":"r","timeout":1,"workingFolder":"/"}', 1);
                """)
        }
        let store = try Store(url: file, backupFolder: folder)
        XCTAssertEqual(try store.projects().map(\.name), ["Orders Portal"])
        XCTAssertEqual(try store.requests().map(\.id), ["r"])
        XCTAssertEqual(try store.chats().map(\.title), ["A chat"])
        XCTAssertNil(try store.runs(of: "r").first?.spec.lookupRoundsLeft)
        XCTAssertEqual(try store.databaseState(of: "p"), DatabaseState())
        XCTAssertEqual(try store.lookups(of: "r"), [])
        XCTAssertTrue(FileManager.default.fileExists(atPath: folder.appendingPathComponent("before-version-\(Schema.steps.count).sqlite").path))
        try store.insert(Lookup(id: "l", label: "L1", requestID: "r", projectID: "p", stage: .gather, sql: "SELECT 1", why: "", createdAt: Date()), run: "u")
        XCTAssertEqual(try store.lookups(forRun: "u").map(\.label), ["L1"])
    }

    func testEvidenceFromRows() {
        let lookup = Lookup(id: "l", label: "L2", requestID: "r", projectID: "p", stage: .investigate, sql: "", why: "", state: .done, columns: ["number", "status", "count"],
                            rows: [["INV-1023", "in progress", "9"], ["INV-1024", nil, "(hidden)"]], createdAt: Date())
        var failed = lookup
        failed.label = "L3"; failed.state = .failed
        let checker = EvidenceChecker(folders: [], lookups: [lookup, failed])
        for quote in ["9", "in progress", "INV-1023 | in progress", "INV-1023|in progress|9", "status: in progress", "status=in progress", "NULL", "INV-1023 | in progress | 9\nINV-1024 | NULL", "in progress | 9",
                      "| INV-1023 | in progress | 9 |", "number: INV-1023 | status: in progress", "INV-1024 | NULL | (hidden)"] {
            XCTAssertTrue(checker.matches(file: "lookup:L2", line: 0, quote: quote), quote)
        }
        for quote in ["1", "99", "paid", "", " ", "(hidden)", "INV-1024 | in progress", "status: 9", "1023", "INV", "progress", "INV-1023 | in", "1023 | in progress", "progress | 9", "in progress 9",
                      "INV-1023 | 9", "INV-1024 | NULL\nINV-1023 | in progress", "INV-1023 | in progress | 9 | INV-1024", "count: (hidden)", "INV-1023 |"] { XCTAssertFalse(checker.matches(file: "lookup:L2", line: 0, quote: quote), quote) }
        var odd = lookup
        odd.rows = [["unpaid", "a\nb", String(repeating: "x", count: 500) + DatabaseFlow.cutMark], ["100", "200", nil]]
        for quote in ["unpaid", "a\\nb", "unpaid | a\\nb", String(repeating: "x", count: 500), "100 | 200"] { XCTAssertTrue(EvidenceChecker.holds(odd, quote), quote) }
        for quote in ["paid", "a", "xxx", "00", "00 | 20", "200 | 100"] { XCTAssertFalse(EvidenceChecker.holds(odd, quote), quote) }
        odd.rows = [["INV-1", "", "paid"], ["", "", ""]]
        for quote in ["INV-1 |  | paid", "INV-1 | "] { XCTAssertTrue(EvidenceChecker.holds(odd, quote), quote) }
        for quote in ["INV-1 | paid", " | ", "x"] { XCTAssertFalse(EvidenceChecker.holds(odd, quote), quote) }
        XCTAssertFalse(checker.matches(file: "lookup:L3", line: 0, quote: "9"))
        XCTAssertFalse(checker.matches(file: "lookup:L9", line: 0, quote: "9"))
    }
}
