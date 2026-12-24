import AssistantCore
@testable import DatabaseKit
import XCTest

/// On a real MySQL, as a user who may do everything.
class MySQLTests: ReaderTestCase {
    var server: String { "TEST_MYSQL_PORT" }
    var isMaria: Bool { false }

    override func setUp() async throws {
        try await super.setUp()
        try await Fixture.mysql(server)
    }
    private func assertUnchanged(_ what: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let now = try await Writer.mysql(server, ["SELECT CONCAT((SELECT GROUP_CONCAT(number, COALESCE(status, '-') ORDER BY id) FROM invoices), (SELECT count(*) FROM payments), (SELECT count(*) FROM information_schema.tables WHERE table_schema = 'orders'))"])
        XCTAssertEqual(now, ["INV-1023paid,INV-1024-2002"], what, file: file, line: line)
    }

    func testReading() async throws {
        let target = try Servers.mysql(server), check = try await reader.check(target, key: "p")
        XCTAssertEqual(check.version.contains("MariaDB"), isMaria)
        XCTAssertEqual(check.canWrite, true)
        XCTAssertEqual(check.isEncrypted, true)
        let result = try await ask("SELECT number, status, total AS sum, card_number AS n FROM invoices ORDER BY id", target)
        XCTAssertEqual(result.columns, [.init(name: "number", origin: "number"), .init(name: "status", origin: "status"), .init(name: "sum", origin: "total"), .init(name: "n", origin: "card_number")])
        XCTAssertEqual(result.rows, [["INV-1023", "paid", "12.5000", "4111"], ["INV-1024", nil, nil, nil]])
        for sql in ["SELECT id FROM payments ORDER BY id DESC", "SELECT id FROM payments ORDER BY id DESC LIMIT 150"] {
            let many = try await ask(sql, target)
            XCTAssertEqual(many.rows.count, 50)
            XCTAssertEqual(many.rows.first, ["200"])
            XCTAssertTrue(many.isCut)
        }
        // With a limit of its own, a query can bring far more than is shown. The rest isn't fetched.
        let huge = try await ask("SELECT a.id FROM payments a, payments b, payments c LIMIT 5000000", target)
        XCTAssertEqual(huge.rows.count, 50)
        XCTAssertTrue(huge.isCut)
        let none = try await ask("SELECT id, number FROM invoices WHERE false", target)
        XCTAssertEqual(none.columns.map(\.name), ["id", "number"])
        XCTAssertEqual(none.rows, [])
        let shown = try await ask("SHOW COLUMNS FROM invoices", target)
        XCTAssertEqual(shown.rows.first?.first, "id")
    }

    func testValuesAreAsTheServerPrintsThem() async throws {
        try await Writer.mysql(server, [
            "SET time_zone = '+05:30'", "SET SESSION sql_mode = ''",
            "CREATE TABLE kinds (big decimal(40,5), huge longtext, zone timestamp(6) NULL, plain datetime, day date, doc json, raw varbinary(20), ref binary(16), f double, yes tinyint(1), flags bit(4), t time, small char(4), none text, bare text, n bigint unsigned) DEFAULT CHARSET utf8mb4",
            """
            INSERT INTO kinds VALUES (12345678901234567890.123, REPEAT('é', 100000), '2027-01-15 23:30:00.123456', '2027-01-15 23:30:00', '2027-01-15', '{"b": [1, null]}', X'00FF10', X'A0EEBC999C0B4EF8BB6D6BB9BD380A11',
              0.1, 1, b'0101', '-12:30:05', 'ab', NULL, '', 18446744073709551615)
            """, "INSERT INTO kinds (day, raw) VALUES ('0000-00-00', 'plain')"])
        let result = try await ask("SELECT * FROM kinds ORDER BY f DESC", Servers.mysql(server)), first = result.rows[0]
        // The servers of the test keep UTC. A timestamp is shown in the server's own zone, as its own program shows it.
        XCTAssertEqual(first.enumerated().filter { $0.offset != 1 }.map(\.element), [
            "12345678901234567890.12300", "2027-01-15 18:00:00.123456", "2027-01-15 23:30:00", "2027-01-15", "{\"b\": [1, null]}", "0x00FF10", "0xA0EEBC999C0B4EF8BB6D6BB9BD380A11",
            "0.1", "1", "0x05", "-12:30:05", "ab", nil, "", "18446744073709551615"])
        XCTAssertEqual(first[1], String(repeating: "é", count: 501))
        XCTAssertEqual(result.rows[1][4], "0000-00-00")
        XCTAssertEqual(result.rows[1][6], "plain")
    }

    func testWritesAreRefusedWithoutTheFirstLayer() async throws {
        let target = try Servers.mysql(server)
        for sql in ["INSERT INTO invoices (number) VALUES ('x')", "UPDATE invoices SET status = 'draft'", "DELETE FROM payments", "REPLACE INTO invoices (id, number) VALUES (1, 'x')", "TRUNCATE payments", "DROP TABLE payments",
                    "CREATE TABLE extra (a int)", "ALTER TABLE invoices ADD extra int", "CALL change_all()", "SELECT change_it()", "SELECT 1; DELETE FROM payments", "SELECT 1; COMMIT; DELETE FROM payments",
                    "LOAD DATA LOCAL INFILE '/etc/hosts' INTO TABLE invoices", "RENAME TABLE payments TO gone", "CREATE USER someone IDENTIFIED BY 'x'"] {
            let refused = await problem(sql) { _ = try await ask(sql, target) }
            XCTAssertEqual(refused.kind, .query, "\(sql): \(refused.message)")
            try await assertUnchanged(sql)
        }
        let words = await problem { _ = try await ask("SELECT change_it()", target) }
        XCTAssertEqual(words.message, "The database refused it, because the app's connection only reads.")
        // The transaction ends, and the session itself still only reads.
        _ = try? await ask("COMMIT", target)
        let after = await problem { _ = try await ask("DELETE FROM payments", target) }
        XCTAssertEqual(after.message, "The database refused it, because the app's connection only reads.")
        // The session's own setting is gone, and the transaction still only reads.
        _ = try? await ask("SET SESSION TRANSACTION READ WRITE", target)
        let again = await problem { _ = try await ask("DELETE FROM payments", target) }
        XCTAssertEqual(again.message, "The database refused it, because the app's connection only reads.")
        try await assertUnchanged("in the end")
    }

    fileprivate static let slow = "SELECT SLEEP(3) FROM payments"

    func testALongQueryEnds() async throws {
        let target = try Servers.mysql(server), began = Date()
        let words = await problem { _ = try await ask(MySQLTests.slow, target, ReadLimits(seconds: 1)) }
        XCTAssertEqual(words.kind, .query)
        XCTAssertTrue(words.message.contains("stopped"), words.message)
        XCTAssertLessThan(Date().timeIntervalSince(began), 6)
        let next = try await ask("SELECT 1", target)
        XCTAssertEqual(next.rows, [["1"]])
        let whole = await problem { _ = try await ask(MySQLTests.slow, target) }
        XCTAssertEqual(whole.message, "The query took too long, so it was stopped. Ask for less.")
    }

    func testAStopReachesTheServer() async throws {
        let target = try Servers.mysql(server), server = server, reader = try XCTUnwrap(reader)
        func running() async throws -> Int { Int(try await Writer.mysql(server, ["SELECT count(*) FROM information_schema.processlist WHERE info LIKE '%SELECT SLEEP(3)%' AND id <> CONNECTION_ID()"])[0] ?? "") ?? -1 }
        let work = Task { try await reader.read(MySQLTests.slow, in: target, key: "p", limits: ReadLimits(), hides: { _ in false }) }
        try await wait("the statement", seconds: 10) { try await running() == 1 }
        work.cancel()
        let result = await work.result
        XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
        try await wait("its end on the server", seconds: 4) { try await running() == 0 }
    }

    /// The number of a connection can be someone else's by the time a stop arrives.
    func testAStopLeavesOtherPeoplesStatementsAlone() async throws {
        let target = try Servers.mysql(server), place = (host: target.host, port: target.port), server = server
        func number() async throws -> Int64? {
            try await Writer.mysql(server, ["SELECT id FROM information_schema.processlist WHERE info LIKE '%SELECT SLEEP(12)%' AND id <> CONNECTION_ID()"]).first.flatMap { $0 }.flatMap { Int64($0) }
        }
        let other = Task { try await Writer.mysql(server, ["/* mark-of-another */ SELECT SLEEP(12)"]) }
        try await wait("the other statement", seconds: 10) { try await number() != nil }
        let found = try await number(), process = try XCTUnwrap(found)
        await MySQLSession.stop(process, "personal-assistant-mine", target, place)
        let left = try await number()
        XCTAssertEqual(left, process, "It isn't ours")
        await MySQLSession.stop(process, "mark-of-another", target, place)
        try await wait("its end", seconds: 3) { try await number() == nil }
        _ = await other.result
    }

    func testTheListOfTables() async throws {
        let outline = try await reader.outline(Servers.mysql(server), key: "p")
        XCTAssertEqual(outline.tables.map(\.fullName), ["invoices", "payments"])
        XCTAssertEqual(outline.tables[0].columns.map(\.name), ["id", "number", "status", "total", "card_number"])
        XCTAssertEqual(outline.tables[0].columns[2].type, "enum('draft','in progress','paid')")
        XCTAssertEqual(outline.tables[0].columns.map(\.isKey), [true, false, false, false, false])
        XCTAssertEqual(outline.tables[1].references, [.init(columns: ["invoice_id"], table: "invoices", to: ["id"])])
    }

    func testAUserWhoMayOnlyRead() async throws {
        let check = try await reader.check(Servers.mysql(server, user: "reader"), key: "p")
        XCTAssertEqual(check.canWrite, false)
    }

    func testReachingIt() async throws {
        let authority = try Servers.value("TEST_CERTIFICATE")
        func words(_ target: DatabaseTarget) async -> String {
            let found = await problem("\(target.host) \(target.port)") { _ = try await reader.check(target, key: "p") }
            XCTAssertEqual(found.kind, .connection)
            return found.message
        }
        var said = await words(try Servers.mysql(server, password: "Zx9-wrong"))
        XCTAssertEqual(said, "The server doesn't accept this user from here, or the password is wrong.")
        said = await words(try Servers.mysql(server, database: "nowhere"))
        XCTAssertEqual(said, "There's no database named nowhere on that server.")
        var gone = try Servers.mysql(server)
        gone.port = 1
        said = await words(gone)
        XCTAssertEqual(said, "Nothing answers at 127.0.0.1, port 1. Check the port, and that the database is running.")
        gone.host = "db.example.invalid"
        said = await words(gone)
        XCTAssertTrue(said.hasPrefix("This Mac can't find a server named db.example.invalid."), said)
        said = await words(try Servers.mysql(server, tls: .checkAll, host: "localhost"))
        XCTAssertTrue(said.contains("ssl-ca=<path of the file>") && said.contains("ssl-mode=REQUIRED"), said)
        _ = try await reader.check(Servers.mysql(server, tls: .checkAll, host: "localhost", certificate: authority), key: "p")
        _ = try await reader.check(Servers.mysql(server, tls: .checkAuthority, certificate: authority), key: "p")
        let result = try await ask("SHOW STATUS LIKE 'Ssl_cipher'", Servers.mysql(server, tls: .require))
        XCTAssertFalse(result.rows.first?[1]?.isEmpty ?? true)
    }

    func testRights() {
        XCTAssertEqual(MySQLSession.canWrite(["GRANT USAGE ON *.* TO `a`@`%`", "GRANT SELECT, SHOW VIEW ON `orders`.* TO `a`@`%`"]), false)
        XCTAssertEqual(MySQLSession.canWrite(["GRANT SELECT, UPDATE (`status`, `total`) ON `orders`.`invoices` TO `a`@`%`"]), true)
        XCTAssertEqual(MySQLSession.canWrite(["GRANT ALL PRIVILEGES ON *.* TO `a`@`%` WITH GRANT OPTION"]), true)
        XCTAssertNil(MySQLSession.canWrite(["GRANT USAGE ON *.* TO `a`@`%`", "GRANT `readers`@`%` TO `a`@`%`"]))
    }
}

/// The same on MariaDB, which goes its own way in places.
final class MariaDBTests: MySQLTests {
    override var server: String { "TEST_MARIADB_PORT" }
    override var isMaria: Bool { true }

    /// Many MariaDB servers have no encryption at all. They can be read, and it's said.
    func testAServerWithoutEncryption() async throws {
        let check = try await reader.check(Servers.mysql("TEST_PLAIN_MARIADB_PORT"), key: "p")
        XCTAssertEqual(check.isEncrypted, false)
        let refused = await problem { _ = try await reader.check(Servers.mysql("TEST_PLAIN_MARIADB_PORT", tls: .require), key: "p") }
        XCTAssertTrue(refused.message.contains("ssl-mode=DISABLED"), refused.message)
    }
}
