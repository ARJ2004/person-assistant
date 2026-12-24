@testable import AssistantCore
@testable import DatabaseKit
import XCTest

/// From a pasted string to an answer, with every layer in place.
final class WholeTests: XCTestCase {
    private var folder: URL!, assistant: Assistant!, project = ""

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("whole-\(newID())", isDirectory: true)
        let code = folder.appendingPathComponent("code", isDirectory: true)
        try FileManager.default.createDirectory(at: code, withIntermediateDirectories: true)
        assistant = try Assistant(paths: AppPaths(root: folder.appendingPathComponent("data")), engines: [], databases: DatabaseReader(), secrets: MemorySecrets())
        project = try assistant.addProject(name: "Orders Portal", folders: [code], words: "")
    }
    override func tearDown() async throws {
        await assistant?.prepareToQuit()
        try? FileManager.default.removeItem(at: folder)
    }

    private func look(_ string: String, isPostgres: Bool) async throws {
        let link = try await assistant.connectDatabase(string, sshHost: nil, for: project)
        XCTAssertEqual(link.canWrite, true)
        for (sql, rows) in [("SELECT number, card_number FROM invoices ORDER BY id LIMIT 1;", nil), ("SELECT i.* FROM invoices i WHERE id = 1", [["1", "INV-1023", "paid", "12.5000", "(hidden)"]]),
                            ("SELECT count(*) FROM payments", [["200"]]), ("WITH p AS (SELECT * FROM payments) SELECT max(id) AS m FROM p", [["200"]])] as [(String, [[String]]?)] {
            let answer = try await assistant.askDatabase(sql, of: project)
            if let rows {
                XCTAssertEqual(answer.state, .done, answer.problem ?? "")
                XCTAssertEqual(answer.rows, rows, sql)
            } else { XCTAssertFalse(answer.lines.joined().contains("4111")) }
        }
        for sql in ["DELETE FROM payments", "SELECT card_number AS x FROM invoices", "SELECT x.c FROM (SELECT card_number AS c FROM invoices) x", "SELECT id FROM invoices UNION SELECT card_number FROM invoices", "SELECT 1; SELECT 2",
                    "SELECT change_it()", "SELECT concat(card_number, '') FROM invoices"] + (isPostgres ? ["SELECT E'x'\n'\\' ', (SELECT card_number FROM invoices LIMIT 1) AS a --'", "SELECT j FROM (invoices JOIN payments ON true) AS j", "SELECT i::text FROM ONLY (invoices) AS i",
                                                                               "SELECT i FROM invoices*i", "SELECT 1, 'a', NULL, 2. UNION SELECT id, number, status, total FROM invoices i ORDER BY i::text", "SELECT i FROM invoices i", "SELECT row_to_json(i) FROM invoices i", "SELECT pg_read_file('/etc/hosts')", "SELECT * FROM dblink('x', 'y') AS t(a int)"]
                                                                                              : ["SELECT LOAD_FILE('/etc/hosts')", "SELECT number, 1. INTO OUTFILE '/tmp/x' FROM invoices", "SELECT 1. LOCK IN SHARE MODE", "SELECT number FROM invoices INTO OUTFILE '/tmp/x'", "SELECT /*!50000 change_it() */ 1"]) {
            let answer = try await assistant.askDatabase(sql, of: project)
            XCTAssertNotEqual(answer.state, .done, sql)
            XCTAssertFalse(answer.lines.joined().contains("4111"), sql)
        }
        let tables = try String(contentsOf: assistant.paths.tables(of: project).appendingPathComponent("tables.txt"), encoding: .utf8)
        XCTAssertTrue(tables.contains("card_number text (hidden)"), tables)
        XCTAssertNotNil(try assistant.databaseLink(of: project))
        try await assistant.disconnectDatabase(of: project)
    }

    func testPostgres() async throws {
        try await Fixture.postgres()
        try await look("postgresql://owner:Zx9-very%25secret@localhost:\(Servers.port("TEST_POSTGRES_PORT"))/orders", isPostgres: true)
    }
    func testMySQL() async throws {
        try await Fixture.mysql("TEST_MYSQL_PORT")
        try await look("mysql://owner:Zx9-very%25secret@127.0.0.1:\(Servers.port("TEST_MYSQL_PORT"))/orders", isPostgres: false)
    }

    /// The statements the app gives the user to copy, run as they are.
    func testTheScriptForAUserWhoMayOnlyRead() async throws {
        try await Fixture.postgres()
        try await Fixture.mysql("TEST_MYSQL_PORT")
        for (string, isPostgres) in [("postgresql://WHO@localhost:\(try Servers.port("TEST_POSTGRES_PORT"))/orders", true), ("mysql://WHO@127.0.0.1:\(try Servers.port("TEST_MYSQL_PORT"))/orders", false)] {
            func run(_ statements: [String]) async throws {
                if isPostgres { try await Writer.postgres(statements) } else { try await Writer.mysql("TEST_MYSQL_PORT", statements) }
            }
            let link = try await assistant.connectDatabase(string.replacingOccurrences(of: "WHO", with: "owner:Zx9-very%25secret"), sshHost: nil, for: project)
            let script = assistant.readOnlyUserScript(for: link).replacingOccurrences(of: "<choose a password>", with: "chosen")
            try await run(script.split(separator: "\n").filter { !$0.hasPrefix("--") }.map(String.init))
            let reader = try await assistant.connectDatabase(string.replacingOccurrences(of: "WHO", with: "assistant_reader:chosen"), sshHost: nil, for: project)
            XCTAssertEqual(reader.canWrite, false)
            let answer = try await assistant.askDatabase("SELECT count(*) FROM payments", of: project)
            XCTAssertEqual(answer.rows, [["200"]], answer.problem ?? "")
            try await assistant.disconnectDatabase(of: project)
            try await run(isPostgres ? ["DROP OWNED BY assistant_reader", "DROP ROLE assistant_reader"] : ["DROP USER assistant_reader"])
        }
    }

    /// On this Mac's own keychain, under a name that's only for this test.
    func testTheKeychain() throws {
        let keychain = KeychainSecrets(service: "Personal Assistant test \(newID())")
        defer { try? keychain.delete("p") }
        XCTAssertNil(try keychain.read("p"))
        do { try keychain.save("postgresql://a:b%20c@d/e", for: "p") } catch { throw XCTSkip("No keychain can be used here: \(error.localizedDescription)") }
        XCTAssertEqual(try keychain.read("p"), "postgresql://a:b%20c@d/e")
        try keychain.save("other", for: "p")
        XCTAssertEqual(try keychain.read("p"), "other")
        XCTAssertNil(try keychain.read("q"))
        try keychain.delete("p")
        XCTAssertNil(try keychain.read("p"))
        try keychain.delete("p")
    }
}
