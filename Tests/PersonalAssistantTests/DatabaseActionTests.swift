import AppKit
import SwiftUI
import XCTest
@testable import AssistantCore
@testable import PersonalAssistant

/// What the buttons for a project's database do, with the app's own engine, real SQLite files and a made-up server.
@MainActor
final class DatabaseActionTests: XCTestCase {
    private static let server = "postgresql://orders_app:PASS@db.example.com:5432/orders"
    private static let good = server.replacingOccurrences(of: "PASS", with: "right"), wrong = server.replacingOccurrences(of: "PASS", with: "Zx9-wrong")

    private var folder: URL!, file: URL!, assistant: Assistant!, model: AppModel!, project = ""
    private let databases = DatabaseStandIn(), secrets = MemorySecrets(), engine = ScriptedEngine()

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("database-actions-\(newID())", isDirectory: true)
        let code = folder.appendingPathComponent("code/src", isDirectory: true)
        try FileManager.default.createDirectory(at: code, withIntermediateDirectories: true)
        try Data("def move(invoice):\n    invoice.status = 'in progress'\n".utf8).write(to: code.appendingPathComponent("invoices.py"))
        file = folder.appendingPathComponent("orders.sqlite")
        try change(file, """
            CREATE TABLE invoices (id INTEGER PRIMARY KEY, number TEXT, status TEXT, margin TEXT);
            INSERT INTO invoices VALUES (1, 'INV-1023', 'paid', '12'), (2, 'INV-1024', 'open', '9');
            """)
        assistant = try Assistant(paths: AppPaths(root: folder.appendingPathComponent("data")), engines: [engine], databases: databases, secrets: secrets)
        project = try assistant.addProject(name: "Orders Portal", folders: [folder.appendingPathComponent("code")])
        await assistant.open()
        model = AppModel(assistant: assistant)
    }
    override func tearDown() async throws {
        databases.hold(false)
        await assistant?.prepareToQuit()
        model = nil
        assistant = nil
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: Helpers

    private func isAsking(_ sheet: ConnectModel) -> Bool { sheet.phase == .asking }
    private func isConnected(_ sheet: ConnectModel) -> Bool { if case .connected = sheet.phase { true } else { false } }

    /// Types into the sheet, presses Connect and waits for what comes of it.
    @discardableResult
    private func connect(_ text: String, isChange: Bool = false, request: RowID? = nil) async -> ConnectModel {
        let sheet = ConnectModel(DatabaseAsk(project: project, request: request, isChange: isChange))
        await sheet.begin(model)
        sheet.text = text
        sheet.connect(model)
        XCTAssertEqual(sheet.phase, .connecting)
        await eventually("It never came back") { sheet.phase != .connecting }
        return sheet
    }
    private func openItem() throws {
        try assistant.store.open(AttentionItem(id: newID(), projectID: project, kind: .database, need: "Connect the database?", why: "", blocksWork: false, payload: "{}",
                                               dedupeKey: DatabaseFlow.itemKey(project), createdAt: Date()))
        model.refresh()
    }
    private var items: [AttentionItem] { model.attention.filter { $0.kind == .database } }
    private var tables: URL { assistant.paths.tables(of: project).appendingPathComponent("tables.txt") }
    private func assertNothingSaved(_ what: String, line: UInt = #line) throws {
        model.refresh()
        XCTAssertNil(model.databaseLink(of: project), what, line: line)
        XCTAssertNil(secrets.read(project), what, line: line)
        XCTAssertFalse(FileManager.default.fileExists(atPath: tables.path), what, line: line)
        XCTAssertEqual(items.count, 1, "\(what): it's still waiting to be connected", line: line)
    }
    private func ask(_ sql: String) async throws -> Lookup { try await assistant.askDatabase(sql, of: project) }

    // MARK: Connecting

    func testConnectingAFile() async throws {
        try openItem()
        let sheet = await connect("  \(file.path)\n")
        guard case .connected(let link, let script) = sheet.phase else { return XCTFail(sheet.problem ?? "") }
        XCTAssertEqual(link.kind, .sqlite)
        XCTAssertEqual(DatabaseWords.name(of: link), "orders.sqlite")
        XCTAssertEqual(link.canWrite, false)
        XCTAssertEqual(script, "")
        XCTAssertEqual(sheet.text, "", "The string leaves the sheet once it's saved")
        XCTAssertEqual(model.databaseLink(of: project)?.database, link.database)
        XCTAssertTrue(items.isEmpty)
        XCTAssertTrue(try String(contentsOf: tables, encoding: .utf8).contains("table invoices"))
        let answer = try await ask("SELECT number, status FROM invoices ORDER BY id")
        XCTAssertEqual(answer.rows, [["INV-1023", "paid"], ["INV-1024", "open"]])
    }

    func testAUserWhoCanWriteGetsTheScript() async throws {
        let sheet = await connect(Self.good)
        guard case .connected(let link, let script) = sheet.phase else { return XCTFail(sheet.problem ?? "") }
        XCTAssertEqual(link.canWrite, true)
        XCTAssertTrue(script.contains("GRANT CONNECT ON DATABASE \"orders\""))
        XCTAssertEqual(secrets.read(project), Self.good)
    }

    func testWhatDoesntWorkSavesNothing() async throws {
        try openItem()
        let notes = folder.appendingPathComponent("notes.db")
        try Data(String(repeating: "Not a database. ", count: 100).utf8).write(to: notes)
        for (text, words) in [("orders", "doesn't recognise"), ("mongodb://u:Zx9-wrong@h/d", "can't read MongoDB"), ("/no/such/file.sqlite", "no file"), (notes.path, "isn't an SQLite database"),
                              (Self.wrong, DatabaseStandIn.refusal)] {
            let sheet = await connect(text)
            XCTAssertEqual(sheet.phase, .asking)
            let problem = try XCTUnwrap(sheet.problem, text)
            XCTAssertTrue(problem.contains(words), problem)
            XCTAssertFalse(problem.contains("Zx9"), "It repeats the password: \(problem)")
            XCTAssertEqual(sheet.text, text, "What was typed stays, to be corrected")
            try assertNothingSaved(text)
        }
        XCTAssertNil(model.problem, "The sheet says it, and no alert on top")
    }

    func testAKeychainThatSaysNoSavesNothing() async throws {
        struct Refusing: SecretStore {
            func read(_ account: String) throws -> String? { nil }
            func save(_ secret: String, for account: String) throws { throw AssistantError("The Mac's Keychain said no.") }
            func delete(_ account: String) throws {}
        }
        let other = try Assistant(paths: AppPaths(root: folder.appendingPathComponent("other")), engines: [], databases: databases, secrets: Refusing())
        project = try other.addProject(name: "Orders Portal", folders: [folder.appendingPathComponent("code")])
        model = AppModel(assistant: other)
        let sheet = await connect(file.path)
        XCTAssertEqual(sheet.problem, "The Mac's Keychain said no.")
        XCTAssertNil(model.databaseLink(of: project))
    }

    func testCancelInTheMiddleSavesNothing() async throws {
        try openItem()
        databases.hold(true)
        let sheet = ConnectModel(DatabaseAsk(project: project))
        sheet.stop()
        XCTAssertEqual(sheet.phase, .asking, "There's nothing to stop yet")
        sheet.text = Self.good
        sheet.connect(model)
        sheet.connect(model)
        await eventually("The server was never asked") { databases.targets.count == 1 }
        sheet.stop()
        XCTAssertEqual(sheet.phase, .stopping)
        await eventually("It never stopped") { isAsking(sheet) }
        XCTAssertNil(sheet.problem, "A cancel isn't a fault")
        XCTAssertEqual(sheet.text, Self.good)
        await eventually("The server is still being asked") { databases.stopped == 1 }
        databases.hold(false)
        try assertNothingSaved("Cancelled")
        XCTAssertEqual(databases.targets.count, 1, "Pressed twice, it connects once")

        sheet.connect(model)
        await eventually("The next try doesn't work") { isConnected(sheet) }
        XCTAssertTrue(items.isEmpty)
    }

    func testClosingTheWindowStopsIt() async throws {
        try openItem()
        databases.hold(true)
        let sheet = ConnectModel(DatabaseAsk(project: project))
        sheet.text = Self.good
        sheet.connect(model)
        await eventually("The server was never asked") { databases.targets.count == 1 }
        sheet.end()
        await eventually("It went on") { databases.stopped == 1 && isAsking(sheet) }
        XCTAssertEqual(sheet.text, "")
        try assertNothingSaved("Closed")
    }

    /// The sheet itself, with its field and the Return key.
    func testTheSheetConnects() async throws {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 560), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ConnectDatabaseSheet(ask: DatabaseAsk(project: project)).environment(model))
        window.orderFrontRegardless()
        defer { window.close() }
        func pair(in view: NSView?) -> SecretFieldPair? { (view as? SecretFieldPair) ?? view?.subviews.lazy.compactMap { pair(in: $0) }.first }
        var field: NSTextField?
        await eventually("There's no field") { field = pair(in: window.contentView)?.fields.first; return field?.currentEditor() != nil }
        let editor = try XCTUnwrap(field?.currentEditor() as? NSTextView)
        editor.insertText(file.path, replacementRange: NSRange(location: NSNotFound, length: 0))
        editor.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        await eventually("It didn't connect") { model.databaseLink(of: project) != nil }
        await eventually("The field is still there") { pair(in: window.contentView) == nil }
    }

    // MARK: Changing, testing and disconnecting

    func testChangeKeepsTheOldOneUntilTheNewOneWorks() async throws {
        await connect(file.path)
        let before = try XCTUnwrap(model.databaseLink(of: project)), secret = secrets.read(project)
        let sheet = await connect(Self.wrong, isChange: true)
        XCTAssertEqual(sheet.problem, DatabaseStandIn.refusal)
        // Not even when the new one can't be saved at the very end.
        try assistant.store.database.script("CREATE TRIGGER no BEFORE UPDATE ON project_database WHEN NEW.kind = 'postgres' BEGIN SELECT RAISE(ABORT, 'no'); END")
        let late = await connect(Self.good, isChange: true)
        XCTAssertNotNil(late.problem)
        try assistant.store.database.script("DROP TRIGGER no")
        XCTAssertEqual(model.databaseLink(of: project), before)
        XCTAssertEqual(secrets.read(project), secret)
        let answer = try await ask("SELECT count(*) FROM invoices")
        XCTAssertEqual(answer.rows, [["2"]])

        let other = folder.appendingPathComponent("other.sqlite")
        try change(other, "CREATE TABLE invoices (id INTEGER); INSERT INTO invoices VALUES (7)")
        await connect(other.path, isChange: true)
        XCTAssertEqual(DatabaseWords.name(of: try XCTUnwrap(model.databaseLink(of: project))), "other.sqlite")
        let next = try await ask("SELECT count(*) FROM invoices")
        XCTAssertEqual(next.rows, [["1"]], "Look-ups go to the new one")
        XCTAssertFalse(try String(contentsOf: tables, encoding: .utf8).contains("margin"))
    }

    func testChangeKeepsTheSSHHostInSight() async throws {
        _ = try await assistant.connectDatabase(Self.good, sshHost: "bastion", for: project)
        let sheet = ConnectModel(DatabaseAsk(project: project, isChange: true))
        await sheet.begin(model)
        XCTAssertTrue(sheet.usesSSH)
        XCTAssertEqual(sheet.sshHost, "bastion")
        sheet.text = Self.good
        sheet.connect(model)
        await eventually("It didn't connect") { isConnected(sheet) }
        XCTAssertEqual(model.databaseLink(of: project)?.sshHost, "bastion")
        sheet.end()
        // Folded away, it isn't used.
        let direct = ConnectModel(DatabaseAsk(project: project, isChange: true))
        await direct.begin(model)
        direct.usesSSH = false
        direct.text = Self.good
        direct.connect(model)
        await eventually("It didn't connect") { isConnected(direct) }
        XCTAssertNil(try XCTUnwrap(model.databaseLink(of: project)).sshHost)
    }

    func testTest() async throws {
        await connect(file.path)
        let first = try XCTUnwrap(model.databaseLink(of: project)?.testedAt), away = folder.appendingPathComponent("away.sqlite")
        try await Task.sleep(for: .milliseconds(20))
        var problem = await model.testDatabase(of: project)
        XCTAssertNil(problem)
        XCTAssertGreaterThan(try XCTUnwrap(model.databaseLink(of: project)?.testedAt), first)

        try await assistant.disconnectDatabase(of: project)
        problem = await model.testDatabase(of: project)
        XCTAssertEqual(problem, "No database is connected to this project.")
        await connect(file.path)
        await databases.close(project)
        try FileManager.default.moveItem(at: file, to: away)
        problem = await model.testDatabase(of: project)
        XCTAssertNil(problem, "It's saved with the connection, so it isn't said twice")
        XCTAssertNotNil(model.databaseLink(of: project)?.problem)
        try FileManager.default.moveItem(at: away, to: file)
        _ = await model.testDatabase(of: project)
        XCTAssertNil(try XCTUnwrap(model.databaseLink(of: project)).problem)
    }

    func testDisconnect() async throws {
        await connect(file.path)
        let ids = try DemoData.fill(assistant)
        model.disconnectDatabase(of: project)
        await eventually("It's still connected") { model.databaseLink(of: project) == nil }
        await eventually("The list of tables is still there") { !FileManager.default.fileExists(atPath: tables.path) }
        XCTAssertNil(secrets.read(project))
        XCTAssertNil(model.problem)
        let words = await words { _ = try await ask("SELECT 1") }
        XCTAssertEqual(words, "No database is connected to this project.")
        // What was looked up before stays.
        model.disconnectDatabase(of: ids.portal)
        await eventually("It's still connected") { model.databaseLink(of: ids.portal) == nil }
        XCTAssertEqual(model.lookups(ofRequest: ids.report).count, 3)
    }

    private func words(_ action: () async throws -> Void) async -> String {
        do { try await action() } catch { return error.localizedDescription }
        return ""
    }

    // MARK: Not for this project, and hidden columns

    func testNotForThisProject() async throws {
        try openItem()
        model.declineDatabase(of: project)
        await eventually("It wasn't kept") { model.isDatabaseDeclined(project) && items.isEmpty }
        // Still possible in the settings, and then it counts.
        await connect(file.path)
        XCTAssertFalse(model.isDatabaseDeclined(project))
        XCTAssertNotNil(model.databaseLink(of: project))
    }

    func testHiddenColumns() async throws {
        await connect(file.path)
        model.hideColumns(["margin"], of: project)
        await eventually("It wasn't kept") { model.databaseLink(of: project)?.hiddenColumns == ["margin"] }
        let refused = try await ask("SELECT margin FROM invoices")
        XCTAssertEqual(refused.state, .refused)
        let whole = try await ask("SELECT * FROM invoices WHERE id = 1")
        XCTAssertEqual(whole.rows, [["1", "INV-1023", "paid", "(hidden)"]])
        XCTAssertEqual(whole.hidden, ["margin"])
        XCTAssertTrue(try String(contentsOf: tables, encoding: .utf8).contains("invoices.margin TEXT (hidden)"))
        model.hideColumns([], of: project)
        await eventually("It's still hidden") { model.databaseLink(of: project)?.hiddenColumns == [] }
        let shown = try await ask("SELECT margin FROM invoices WHERE id = 1")
        XCTAssertEqual(shown.rows, [["12"]])
    }

    // MARK: Reports

    private func report(evidence: ReportBody.ClaimDraft.Quote, data: [ReportBody.DataFinding]? = nil) -> InvestigateOutput {
        var body = ReportBody(
            oneLine: "Move INV-1023 back to in progress", claims: [.init(id: "c1", text: "One function moves an invoice back.", status: .found, evidence: [evidence])], today: ["c1"],
            changes: [], options: [.init(title: "One small script", steps: ["Run it"], risk: .low, riskWhy: "One row")], test: ["Look at it"], undo: ["Put it back"], openQuestions: [],
            reply: .init(english: "We will move it.", hinglish: "Hum kar denge."), dataChange: nil)
        body.data = data
        return InvestigateOutput(outcome: .report, report: body)
    }
    private func play(investigation: [(words: String, answer: String)], quote: ReportBody.ClaimDraft.Quote) throws {
        engine.play(investigation + [
            ("Sort this client message", try JSON.encode(SortOutput(type: .dataChange, title: "Move an invoice back", reason: "It's about a record."))),
            ("Find what this request is about in the code", try JSON.encode(GatherOutput(places: [], similar: [], guesses: [], questions: []))),
            ("Write the brief for the investigation", try JSON.encode(BriefBody(goal: "Find out how.", background: [], limits: [], finishedWhen: []))),
            ("Someone else wrote these statements", try JSON.encode(CheckOutput(verdicts: [.init(claimID: "c1", verdict: .confirmed, note: "It holds.", evidence: [quote])]))),
            ("Investigate how this can be done in this project", try JSON.encode(report(evidence: quote)))])
    }

    /// From a report that had no database, over the sheet, to one that says what's in it.
    func testInvestigateWithTheDatabase() async throws {
        let inCode = ReportBody.ClaimDraft.Quote(file: "src/invoices.py", line: 2, quote: "invoice.status = 'in progress'")
        try play(investigation: [], quote: inCode)
        let id = try assistant.saveDraft(nil, text: "Move INV-1023 back to in progress", project: project, sender: "Client", channel: "Email", receivedAt: Date())
        try await assistant.start(id)
        await eventually("There's no brief", within: 20) { model.attention.contains { $0.requestID == id && $0.kind == .brief } }
        try await assistant.acceptBrief(of: id)
        await eventually("There's no report", within: 20) { model.attention.contains { $0.requestID == id && $0.kind == .report } }
        func details() throws -> RequestDetails {
            var details = try XCTUnwrap(RequestDetails.load(id, from: model.store, items: model.attention))
            details.lookups = model.lookups(ofRequest: id)
            details.databaseLink = model.databaseLink(of: project)
            return details
        }
        let guess = DatabaseGuess(kind: .sqlite, name: "SQLite", seenIn: ["settings.py"])
        XCTAssertEqual(DatabasePartState.of(try details(), guesses: [guess], isDeclined: false), .missing(.notConnected("SQLite")))

        // Too early, and the user is told.
        model.investigateWithDatabase(id)
        await eventually("Nothing was said") { model.problem == "Connect the project's database first." }
        model.problem = nil

        await connect(file.path, request: id)
        XCTAssertEqual(DatabasePartState.of(try details(), guesses: [], isDeclined: false), .missing(.notLookedAt))
        let inRows = ReportBody.ClaimDraft.Quote(file: "", line: 0, quote: "INV-1023 | paid", lookup: "L1")
        let looking = InvestigateOutput(outcome: .lookups, lookups: [.init(sql: "SELECT number, status FROM invoices WHERE number = 'INV-1023'", why: "The invoice and its status")])
        try play(investigation: [("What the app looked up for you", try JSON.encode(report(evidence: inRows, data: [.init(text: "INV-1023 is paid now.", lookup: "L1")]))),
                                 ("database is connected now", try JSON.encode(looking))], quote: inRows)
        model.investigateWithDatabase(id)
        try await eventually("There's no second report", within: 20) { try details().reports.count == 2 && model.attention.contains { $0.requestID == id && $0.kind == .report } }
        XCTAssertNil(model.problem)
        guard case .findings(let findings)? = DatabasePartState.of(try details(), guesses: [], isDeclined: false) else { return XCTFail("The part is missing") }
        XCTAssertEqual(findings.groups.map(\.texts), [["INV-1023 is paid now."]])
        XCTAssertEqual(findings.groups.first?.lookup?.rows, [["INV-1023", "paid"]])
        XCTAssertEqual(try details().claims.first?.verdict, .confirmed)
        XCTAssertEqual(try details().claims.first?.evidence.first?.lookupLabel, "L1")

        // Look again: first the same, then someone has changed the row, then the file is gone.
        var again = await model.lookAgain(id)
        XCTAssertNil(again.problem)
        XCTAssertTrue(again.words?.hasSuffix("Nothing has changed.") ?? false, again.words ?? "")
        try change(file, "UPDATE invoices SET status = 'in progress' WHERE id = 1")
        again = await model.lookAgain(id)
        let difference = try XCTUnwrap(again.differences.first)
        XCTAssertEqual(RowChanges(difference).words, ["INV-1023: status was paid, and is now in progress"])
        XCTAssertEqual(try details().lookups.first?.rows, [["INV-1023", "paid"]], "What the report rests on stays")
        await databases.close(project)
        try FileManager.default.removeItem(at: file)
        again = await model.lookAgain(id)
        XCTAssertNotNil(again.problem)
        XCTAssertNil(again.words)
        XCTAssertFalse(engine.prompts.contains { $0.contains(file.path) }, "The AI isn't told where the database is")
    }
}
