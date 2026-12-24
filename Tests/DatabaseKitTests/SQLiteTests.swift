import AssistantCore
@testable import DatabaseKit
import SQLite3
import XCTest

final class SQLiteTests: ReaderTestCase {
    private var file: URL!
    private var target: DatabaseTarget { DatabaseTarget(kind: .sqlite, database: file.path) }

    override func setUp() async throws {
        try await super.setUp()
        file = FileManager.default.temporaryDirectory.appendingPathComponent("look-\(newID()).sqlite")
        try write("""
            CREATE TABLE invoices (id INTEGER PRIMARY KEY, number TEXT NOT NULL, status TEXT, total REAL, card_number TEXT, raw BLOB);
            CREATE TABLE payments (id INTEGER PRIMARY KEY, invoice_id INTEGER REFERENCES invoices (id), amount REAL);
            CREATE INDEX by_number ON invoices (number);
            CREATE VIEW open_invoices AS SELECT id, card_number AS c FROM invoices;
            INSERT INTO invoices VALUES (1, 'INV-1023', 'paid', 0.1, '4111', X'00FF'), (2, 'INV-1024', NULL, 12345678901.123, NULL, NULL);
            WITH RECURSIVE g (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM g WHERE n < 200) INSERT INTO payments SELECT n, 1, n FROM g;
            """)
    }
    override func tearDown() async throws {
        try await super.tearDown()
        for end in ["", "-wal", "-shm"] { try? FileManager.default.removeItem(atPath: file.path + end) }
    }
    private func write(_ sql: String) throws {
        var handle: OpaquePointer?
        defer { sqlite3_close(handle) }
        guard sqlite3_open(file.path, &handle) == SQLITE_OK, sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw AssistantError(String(cString: sqlite3_errmsg(handle))) }
    }

    func testReading() async throws {
        let check = try await reader.check(target, key: "p")
        XCTAssertEqual(check.canWrite, false)
        let result = try await ask("SELECT number, status, total, raw FROM invoices ORDER BY id;", target)
        XCTAssertEqual(result.columns.map(\.name), ["number", "status", "total", "raw"])
        XCTAssertEqual(result.rows, [["INV-1023", "paid", "0.1", "X'00FF'"], ["INV-1024", nil, "12345678901.123", nil]])
        let many = try await ask("SELECT id FROM payments", target)
        XCTAssertEqual(many.rows.count, 50)
        XCTAssertTrue(many.isCut)
        let outline = try await reader.outline(target, key: "p")
        XCTAssertEqual(outline.tables.map(\.name), ["invoices", "open_invoices", "payments"])
        XCTAssertEqual(outline.tables[0].columns[0], .init(name: "id", type: "INTEGER", isKey: true))
        XCTAssertEqual(outline.tables[2].references, [.init(columns: ["invoice_id"], table: "invoices", to: ["id"])])
        let huge = try await ask("SELECT replace(hex(zeroblob(50000)), '0', 'é')", target)
        XCTAssertEqual(huge.rows[0][0], String(repeating: "é", count: 501))
    }

    private let writes = ["INSERT INTO invoices (number) VALUES ('x')", "UPDATE invoices SET status = 'draft'", "DELETE FROM payments", "DROP TABLE payments", "CREATE TABLE extra (a)", "ALTER TABLE invoices ADD extra",
                          "REPLACE INTO invoices (id, number) VALUES (1, 'x')", "WITH x AS (SELECT 1) DELETE FROM payments", "VACUUM", "REINDEX", "PRAGMA user_version = 7", "PRAGMA journal_mode = WAL"]

    func testWritesAreRefusedByEachLayerAlone() async throws {
        let before = try Data(contentsOf: file)
        for sql in writes + ["PRAGMA query_only = OFF", "ATTACH '/tmp/other.sqlite' AS other", "SELECT load_extension('x')", "SELECT 1; DELETE FROM payments", "BEGIN", "SAVEPOINT a", ""] {
            let refused = await problem(sql) { _ = try await ask(sql, target) }
            XCTAssertEqual(refused.kind, .query)
        }
        // Without the rules, the way the file is opened is enough.
        let bare = try SQLiteSession.open(file.path, withRules: false)
        _ = try await bare.read("PRAGMA query_only = OFF", ReadLimits()) { _ in false }
        for sql in writes { _ = try? await bare.read(sql, ReadLimits()) { _ in false } }
        let refused = await problem { _ = try await bare.read("DELETE FROM payments", ReadLimits()) { _ in false } }
        XCTAssertEqual(refused.message, "The database refused it, because the app's connection only reads.")
        XCTAssertEqual(try Data(contentsOf: file), before)
    }

    /// Only the driver is asked here. The check of the query, which refuses most of these by their names, isn't in the way.
    func testHiddenColumnsNeverLeave() async throws {
        let hides: @Sendable (String) -> Bool = { $0 == "card_number" }
        for sql in ["SELECT card_number FROM invoices WHERE id = 1", "SELECT * FROM invoices WHERE id = 1", "SELECT i.*, p.id FROM invoices i JOIN payments p ON p.id = i.id WHERE i.id = 1",
                    "SELECT *, row_number() OVER (ORDER BY id) FROM invoices WHERE id = 1"] {
            let result = try await ask(sql, target, hides: hides), place = try XCTUnwrap(result.columns.firstIndex { $0.name == "card_number" })
            XCTAssertEqual(result.rows.count, 1, sql)
            XCTAssertNil(result.rows[0][place], sql)
        }
    }

    /// Read as nothing, a hidden column would change which rows come back, and nobody would know. So these fail openly.
    func testAHiddenColumnThatDecidesSomethingIsRefused() async throws {
        let hides: @Sendable (String) -> Bool = { $0 == "card_number" }
        for sql in ["SELECT id FROM invoices WHERE card_number = '4111'", "SELECT count(*) FROM invoices WHERE card_number IS NULL", "SELECT card_number AS x FROM invoices", "SELECT upper(card_number) FROM invoices",
                    "SELECT id FROM invoices ORDER BY card_number", "SELECT group_concat(card_number) FROM invoices", "SELECT p.id FROM payments p JOIN invoices i ON i.card_number = p.amount",
                    "SELECT *, card_number || '' FROM invoices", "SELECT x FROM (SELECT card_number AS x FROM invoices)"] {
            let refused = await problem(sql) { _ = try await ask(sql, target, hides: hides) }
            XCTAssertTrue(refused.message.contains("which the app hides"), "\(sql): \(refused.message)")
        }
        // The view keeps only invoices with a card, so without the card there would be none.
        try write("CREATE VIEW paid_by_card AS SELECT id FROM invoices WHERE card_number IS NOT NULL")
        for (sql, view) in [("SELECT c FROM open_invoices", "open_invoices"), ("SELECT id FROM paid_by_card", "paid_by_card"), ("SELECT count(*) FROM paid_by_card", "paid_by_card")] {
            let refused = await problem(sql) { _ = try await ask(sql, target, hides: hides) }
            XCTAssertTrue(refused.message.hasPrefix("\(view) uses a column that the app hides"), refused.message)
        }
        let free = try await ask("SELECT id FROM paid_by_card", target)
        XCTAssertEqual(free.rows, [["1"]])
        // What was refused before doesn't stand in the way of the next one.
        let next = try await ask("SELECT number FROM invoices WHERE id = 1", target, hides: hides)
        XCTAssertEqual(next.rows, [["INV-1023"]])
    }

    func testLimitsAndStops() async throws {
        let endless = "WITH RECURSIVE g (n) AS (SELECT 1 UNION ALL SELECT n + 1 FROM g) SELECT max(n) FROM g", target = target, reader = try XCTUnwrap(reader)
        let slow = await problem { _ = try await ask(endless, target, ReadLimits(seconds: 1)) }
        XCTAssertEqual(slow.message, "The query took too long, so it was stopped. Ask for less.")
        let work = Task { try await reader.read(endless, in: target, key: "p", limits: ReadLimits(), hides: { _ in false }) }
        try await Task.sleep(for: .milliseconds(500))
        let began = Date()
        work.cancel()
        _ = await work.result
        await reader.closeAll()
        XCTAssertLessThan(Date().timeIntervalSince(began), 2)
    }

    func testFilesThatDontWork() async throws {
        let missing = await problem { _ = try await reader.check(DatabaseTarget(kind: .sqlite, database: file.path + ".gone"), key: "p") }
        XCTAssertTrue(missing.message.contains("can't be opened"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path + ".gone"), "It's never made")
        let text = file.path + "-shm"
        try Data(String(repeating: "Not a database. ", count: 200).utf8).write(to: URL(fileURLWithPath: text))
        let odd = await problem { _ = try await reader.check(DatabaseTarget(kind: .sqlite, database: text), key: "p") }
        XCTAssertTrue(odd.message.contains("isn't an SQLite database"), odd.message)
    }
}
