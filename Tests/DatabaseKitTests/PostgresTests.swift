import AssistantCore
@testable import DatabaseKit
import XCTest

/// On a real PostgreSQL, as a superuser: nothing about the user's rights protects the data here.
final class PostgresTests: ReaderTestCase {
    override func setUp() async throws {
        try await super.setUp()
        try await Fixture.postgres()
    }
    private func assertUnchanged(_ what: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let now = try await Writer.postgres(["SELECT string_agg(number || coalesce(status::text, '-'), ',' ORDER BY id) || (SELECT count(*) FROM payments) || (SELECT count(*) FROM pg_tables WHERE schemaname = 'public') FROM invoices"])
        XCTAssertEqual(now, ["INV-1023paid,INV-1024-2002"], what, file: file, line: line)
    }

    func testReading() async throws {
        let target = try Servers.postgres(), check = try await reader.check(target, key: "p")
        XCTAssertFalse(check.version.isEmpty)
        XCTAssertEqual(check.canWrite, true)
        XCTAssertEqual(check.isEncrypted, true)
        let result = try await ask("SELECT number, status, total AS sum, card_number AS n FROM invoices ORDER BY id;".replacingOccurrences(of: ";", with: ""), target)
        XCTAssertEqual(result.columns, [.init(name: "number", origin: "number"), .init(name: "status", origin: "status"), .init(name: "sum", origin: "total"), .init(name: "n", origin: "card_number")])
        XCTAssertEqual(result.rows, [["INV-1023", "paid", "12.5000", "4111"], ["INV-1024", nil, nil, nil]])
        XCTAssertFalse(result.isCut)
        let twice = try await ask("SELECT 1 AS a, 2 AS a -- done", target)
        XCTAssertEqual(twice.rows, [["1", "2"]])
        let many = try await ask("SELECT id FROM payments ORDER BY id DESC", target)
        XCTAssertEqual(many.rows.count, 50)
        XCTAssertEqual(many.rows.first, ["200"])
        XCTAssertTrue(many.isCut)
        let none = try await ask("SELECT id, number FROM invoices WHERE false", target)
        XCTAssertEqual(none.columns.map(\.name), ["id", "number"])
        XCTAssertEqual(none.rows, [])
        let shown = try await ask("SHOW default_transaction_read_only", target)
        XCTAssertEqual(shown.rows, [["on"]])
        let plan = try await ask("EXPLAIN SELECT * FROM invoices", target)
        XCTAssertTrue(plan.rows.first?.first??.contains("invoices") ?? false)
        let count = await reader.openCount
        XCTAssertEqual(count, 1)
    }

    func testValuesAreAsPostgresPrintsThem() async throws {
        try await Writer.postgres(["CREATE TABLE kinds (big numeric, huge text, zone timestamptz, plain timestamp, day date, list text[], doc jsonb, raw bytea, state invoice_state, f double precision, r real, yes boolean, ref uuid, span interval, small char(4), none text, empty text)", """
            INSERT INTO kinds VALUES (12345678901234567890.12300, repeat('é', 100000), '2027-01-15 23:30:00.123456+00', '2027-01-15 23:30:00', '2027-01-15', '{a,"b c",NULL}', '{"b": [1, null], "a": "x"}',
              '\\x00ff10', 'in progress', 0.1, 1.1, true, 'A0EEBC99-9C0B-4EF8-BB6D-6BB9BD380A11', '1 month 2 days 03:04:05', 'ab', NULL, '')
            """, "INSERT INTO kinds (big, f, zone, day, list) VALUES ('NaN', '-Infinity', 'infinity', '0044-03-15 BC', '{}')"])
        let result = try await ask("SELECT * FROM kinds ORDER BY f DESC", Servers.postgres())
        let first = result.rows[0]
        XCTAssertEqual(first.enumerated().filter { $0.offset != 1 }.map(\.element), [
            "12345678901234567890.12300", "2027-01-16 05:00:00.123456+05:30", "2027-01-15 23:30:00", "2027-01-15", "{a,\"b c\",NULL}", "{\"a\": \"x\", \"b\": [1, null]}",
            "\\x00ff10", "in progress", "0.1", "1.1", "t", "a0eebc99-9c0b-4ef8-bb6d-6bb9bd380a11", "1 mon 2 days 03:04:05", "ab  ", nil, ""])
        XCTAssertEqual(first[1], String(repeating: "é", count: 501))
        XCTAssertEqual(Array(result.rows[1].prefix(10)), ["NaN", nil, "infinity", nil, "0044-03-15 BC", "{}", nil, nil, nil, "-Infinity"])
    }

    /// Each of these gets past the check of the text in this test, so the database itself has to refuse it.
    func testWritesAreRefusedWithoutTheFirstLayer() async throws {
        let target = try Servers.postgres()
        for sql in ["INSERT INTO invoices (number) VALUES ('x')", "UPDATE invoices SET status = 'draft'", "DELETE FROM payments", "TRUNCATE payments", "DROP TABLE payments", "CREATE TABLE extra (a int)",
                    "ALTER TABLE invoices ADD extra int", "GRANT ALL ON invoices TO public", "COPY invoices TO PROGRAM 'cat > /tmp/out'", "CALL nothing()", "DO $$ BEGIN DELETE FROM payments; END $$",
                    "SELECT change_it()", "SELECT * FROM change_it()", "SELECT nextval('invoices_id_seq')", "SELECT setval('invoices_id_seq', 99)", "SELECT lo_create(0)",
                    "WITH gone AS (DELETE FROM payments RETURNING id) SELECT * FROM gone", "SELECT * FROM invoices FOR UPDATE", "SELECT * INTO extra FROM invoices",
                    "SELECT set_config('transaction_read_only', 'off', true), change_it()", "SET TRANSACTION READ WRITE", "COMMIT", "ROLLBACK", "BEGIN READ WRITE",
                    "SELECT 1; DELETE FROM payments", "SELECT 1) AS x; DELETE FROM payments; SELECT * FROM (SELECT 1", "SELECT 1) AS x; COMMIT; DELETE FROM payments; --",
                    "EXPLAIN ANALYZE DELETE FROM payments", "EXPLAIN SELECT 1; DELETE FROM payments", "SHOW all; DELETE FROM payments"] {
            let refused = await problem(sql) { _ = try await ask(sql, target) }
            XCTAssertEqual(refused.kind, .query, "\(sql): \(refused.message)")
            try await assertUnchanged(sql)
        }
        let function = await problem { _ = try await ask("SELECT change_it()", target) }
        XCTAssertEqual(function.message, "The database refused it, because the app's connection only reads.")
        // A setting changed for the whole session doesn't reach the next look-up either.
        _ = try? await ask("SELECT set_config('default_transaction_read_only', 'off', false)", target)
        let again = await problem { _ = try await ask("SELECT change_it()", target) }
        XCTAssertEqual(again.message, "The database refused it, because the app's connection only reads.")
        try await assertUnchanged("after a changed setting")
    }

    func testWholeRowsAreRefused() async throws {
        for sql in ["SELECT invoices FROM invoices", "SELECT array_agg(i) FROM invoices i", "SELECT ROW(1, 2)"] {
            let refused = await problem(sql) { _ = try await ask(sql, Servers.postgres()) }
            XCTAssertTrue(refused.message.contains("whole row"), refused.message)
        }
    }

    func testALongQueryEndsAndTheConnectionGoesOn() async throws {
        let target = try Servers.postgres(), began = Date()
        let slow = await problem { _ = try await ask("SELECT pg_sleep(30)", target, ReadLimits(seconds: 1)) }
        XCTAssertEqual(slow, DatabaseProblem(.query, "The query took too long, so it was stopped. Ask for less."))
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
        let next = try await ask("SELECT 1", target)
        XCTAssertEqual(next.rows, [["1"]])
    }

    func testAStopReachesTheServer() async throws {
        let target = try Servers.postgres(), reader = try XCTUnwrap(reader)
        func running() async throws -> Int { Int(try await Writer.postgres(["SELECT count(*)::text FROM pg_stat_activity WHERE state = 'active' AND query LIKE '%pg_sleep(14)%' AND pid <> pg_backend_pid()"])[0] ?? "") ?? -1 }
        for closes in [false, true] {
            let work = Task { try await reader.read("SELECT pg_sleep(14)", in: target, key: "p", limits: ReadLimits(), hides: { _ in false }) }
            try await wait("the statement", seconds: 10) { try await running() == 1 }
            let began = Date()
            work.cancel()
            if closes { await reader.closeAll() }
            let result = await work.result
            XCTAssertThrowsError(try result.get()) { XCTAssertTrue($0 is CancellationError, "\($0)") }
            XCTAssertLessThan(Date().timeIntervalSince(began), 4)
            try await wait("its end on the server", seconds: 4) { try await running() == 0 }
        }
        let next = try await ask("SELECT 1", target)
        XCTAssertEqual(next.rows, [["1"]])
    }

    func testTheListOfTables() async throws {
        let outline = try await reader.outline(Servers.postgres(), key: "p")
        XCTAssertEqual(outline.tables.map(\.fullName), ["public.invoices", "public.payments", "stock.items", "stock.moves"])
        XCTAssertEqual(outline.tables[0].columns, [
            .init(name: "id", type: "integer", isKey: true, isRequired: true), .init(name: "number", type: "text", isRequired: true),
            .init(name: "status", type: "invoice_state (draft, in progress, paid)"), .init(name: "total", type: "numeric(30,4)"), .init(name: "card_number", type: "text")])
        XCTAssertEqual(outline.tables[1].references, [.init(columns: ["invoice_id"], table: "public.invoices", to: ["id"])])
        XCTAssertEqual(outline.tables[3].references, [.init(columns: ["a", "b"], table: "stock.items", to: ["a", "b"])])
        var other = try Servers.postgres()
        other.searchPath = "stock"
        let found = try await ask("SELECT count(*) FROM items", other)
        XCTAssertEqual(found.rows, [["0"]])
    }

    func testAUserWhoMayOnlyRead() async throws {
        try await Writer.postgres(["GRANT USAGE ON SCHEMA public TO reader", "GRANT SELECT ON invoices TO reader"])
        let target = try Servers.postgres(user: "reader"), check = try await reader.check(target, key: "p")
        XCTAssertEqual(check.canWrite, false)
        let outline = try await reader.outline(target, key: "p")
        XCTAssertEqual(outline.tables.map(\.name), ["invoices"])
        let refused = await problem { _ = try await ask("SELECT * FROM payments", target) }
        XCTAssertEqual(refused, DatabaseProblem(.query, "permission denied for table payments."))
    }

    // MARK: Reaching it

    func testWhatCanGoWrong() async throws {
        func words(_ target: DatabaseTarget) async -> String {
            let found = await problem("\(target.host) \(target.port)") { _ = try await reader.check(target, key: "p") }
            XCTAssertEqual(found.kind, .connection)
            return found.message
        }
        var said = await words(try Servers.postgres(password: "Zx9-wrong"))
        XCTAssertEqual(said, "The server doesn't accept the user name or the password.")
        said = await words(try Servers.postgres(password: nil))
        XCTAssertEqual(said, "The server wants a password, and the string has none.")
        said = await words(try Servers.postgres(database: "nowhere"))
        XCTAssertEqual(said, "There's no database named nowhere on that server.")
        said = await words(try Servers.postgres(port: 1))
        XCTAssertEqual(said, "Nothing answers at localhost, port 1. Check the port, and that the database is running.")
        said = await words(try Servers.postgres(host: "db.example.invalid"))
        XCTAssertTrue(said.hasPrefix("This Mac can't find a server named db.example.invalid."), said)
        said = await words(try Servers.postgres(port: Servers.port("TEST_PLAIN_POSTGRES_PORT"), tls: .require))
        XCTAssertTrue(said.contains("sslmode=disable"), said)
    }

    func testAServerThatSaysNothing() async throws {
        let silent = try Silent(), target = DatabaseTarget(kind: .postgres, host: "127.0.0.1", port: silent.port, database: "a", user: "b", password: "Zx9"), reader = try XCTUnwrap(reader)
        let work = Task { try await reader.check(target, key: "p") }
        try await Task.sleep(for: .seconds(1))
        let began = Date()
        work.cancel()
        await reader.closeAll()
        let ended = await work.result
        XCTAssertThrowsError(try ended.get())
        XCTAssertLessThan(Date().timeIntervalSince(began), 2, "Quitting doesn't wait for it")
        let said = await problem { _ = try await DatabaseReader().check(target, key: "p") }
        XCTAssertTrue(said.message.contains("didn't answer in time"), said.message)
        XCTAssertLessThan(Date().timeIntervalSince(began), 20)
    }

    func testCertificates() async throws {
        let authority = try Servers.value("TEST_CERTIFICATE")
        func version(_ target: DatabaseTarget) async throws -> String { try await reader.check(target, key: "p").version }
        for tls in [DatabaseTarget.TLS.prefer, .require] {
            let result = try await ask("SELECT ssl::text FROM pg_stat_ssl WHERE pid = pg_backend_pid()", Servers.postgres(tls: tls))
            XCTAssertEqual(result.rows, [["true"]])
        }
        for tls in [DatabaseTarget.TLS.checkAll, .checkAuthority] {
            let unknown = await problem { _ = try await version(Servers.postgres(tls: tls)) }
            XCTAssertTrue(unknown.message.contains("sslrootcert=<path of the file>") && unknown.message.contains("sslmode=require"), unknown.message)
            _ = try await version(Servers.postgres(tls: tls, certificate: authority))
        }
        // The certificate is for localhost, not for this address.
        let other = await problem { _ = try await version(Servers.postgres(tls: .checkAll, host: "127.0.0.1", certificate: authority)) }
        XCTAssertTrue(other.message.contains("can't be checked"), other.message)
        _ = try await version(Servers.postgres(tls: .checkAuthority, host: "127.0.0.1", certificate: authority))
        let plain = try await reader.check(Servers.postgres(port: Servers.port("TEST_PLAIN_POSTGRES_PORT"), tls: .prefer), key: "p")
        XCTAssertEqual(plain.isEncrypted, false, "It works, and it's said")
        let off = try await reader.check(Servers.postgres(tls: .off), key: "p")
        XCTAssertEqual(off.isEncrypted, false)
    }

    func testAPooler() async throws {
        let target = try Servers.postgres(port: Servers.port("TEST_PGBOUNCER_PORT"), tls: .off), check = try await reader.check(target, key: "p")
        XCTAssertEqual(check.canWrite, true)
        let outline = try await reader.outline(target, key: "p")
        XCTAssertEqual(outline.tables.count, 4)
        let result = try await ask("SELECT number FROM invoices ORDER BY id", target)
        XCTAssertEqual(result.rows, [["INV-1023"], ["INV-1024"]])
        // Here only the transaction keeps to reading.
        let refused = await problem { _ = try await ask("SELECT change_it()", target) }
        XCTAssertEqual(refused.message, "The database refused it, because the app's connection only reads.")
        try await assertUnchanged("through the pooler")
        let slow = await problem { _ = try await ask("SELECT pg_sleep(20)", target, ReadLimits(seconds: 1)) }
        XCTAssertEqual(slow.message, "The query took too long, so it was stopped. Ask for less.")
        let after = try await ask("SELECT pg_catalog.current_setting('statement_timeout')", target)
        XCTAssertEqual(after.rows, [["15s"]])
        // A stop finds the statement behind the pooler too.
        let reader = try XCTUnwrap(reader), work = Task { try await reader.read("SELECT pg_sleep(13)", in: target, key: "p", limits: ReadLimits(), hides: { _ in false }) }
        try await wait("the statement", seconds: 10) { try await self.running("pg_sleep(13)") == 1 }
        work.cancel()
        _ = await work.result
        try await wait("its end on the server", seconds: 5) { try await self.running("pg_sleep(13)") == 0 }
    }

    private func running(_ words: String) async throws -> Int {
        Int(try await Writer.postgres(["SELECT count(*)::text FROM pg_stat_activity WHERE state = 'active' AND strpos(query, '\(words)') > 0 AND pid <> pg_backend_pid()"])[0] ?? "") ?? -1
    }

    /// The number of a connection can be someone else's by the time a stop arrives.
    func testAStopLeavesOtherPeoplesStatementsAlone() async throws {
        let target = try Servers.postgres(), place = (host: target.host, port: target.port)
        let other = Task { try await Writer.postgres(["/* mark-of-another */ SELECT pg_sleep(12)::text"]) }
        try await wait("the other statement", seconds: 10) { try await self.running("pg_sleep(12)") == 1 }
        let found = try await Writer.postgres(["SELECT pid::text FROM pg_stat_activity WHERE state = 'active' AND query LIKE '/* mark-of-another%'"])
        let number = try XCTUnwrap(found.first.flatMap { $0 }.flatMap { Int32($0) })
        await PostgresSession.stop(number, "personal-assistant-mine", target, place)
        let left = try await running("pg_sleep(12)")
        XCTAssertEqual(left, 1, "It isn't ours")
        await PostgresSession.stop(number, "mark-of-another", target, place)
        try await wait("its end", seconds: 3) { try await self.running("pg_sleep(12)") == 0 }
        _ = await other.result
    }

    /// The clock that closes an idle connection starts again with each look-up, not only at its end.
    func testALookUpIsntCutOffByTheIdleClock() async throws {
        let target = try Servers.postgres(), reader = DatabaseReader(idleSeconds: 1)
        _ = try await reader.check(target, key: "p")
        try await Task.sleep(for: .milliseconds(600))
        let result = try await reader.read("SELECT 1 AS one, pg_sleep(2)::text AS waited", in: target, key: "p", limits: ReadLimits(), hides: { _ in false })
        XCTAssertEqual(result.rows.first?.first, "1")
        await reader.closeAll()
    }

    func testThroughSSH() async throws {
        let host = try Servers.value("TEST_SSH_HOST"), target = try Servers.postgres(tls: .checkAll, certificate: Servers.value("TEST_CERTIFICATE"), ssh: host)
        let result = try await ask("SELECT number FROM invoices ORDER BY id LIMIT 1", target)
        XCTAssertEqual(result.rows, [["INV-1023"]])
        let refused = await problem { _ = try await reader.check(Servers.postgres(ssh: "nobody-knows-this.invalid"), key: "p") }
        XCTAssertTrue(refused.message.hasPrefix("SSH to nobody-knows-this.invalid didn't work"), refused.message)
        let stranger = await problem { _ = try await reader.check(Servers.postgres(ssh: host + "-unknown-key"), key: "p") }
        XCTAssertTrue(stranger.message.contains("once in Terminal"), stranger.message)
        let locked = await problem { _ = try await reader.check(Servers.postgres(ssh: host + "-no-key"), key: "p") }
        XCTAssertTrue(locked.message.contains("needs a password or a key"), locked.message)
    }

    func testAnIdleConnectionIsClosed() async throws {
        let reader = DatabaseReader(idleSeconds: 1)
        _ = try await reader.check(Servers.postgres(), key: "p")
        var count = await reader.openCount
        XCTAssertEqual(count, 1)
        try await wait("the end", seconds: 5) { await reader.openCount == 0 }
        _ = try await reader.check(Servers.postgres(), key: "p")
        // The server ends it, as after a restart. The next look-up doesn't notice.
        try await Writer.postgres(["SELECT pg_terminate_backend(pid)::text FROM pg_stat_activity WHERE application_name = 'Personal Assistant'"])
        try await Task.sleep(for: .milliseconds(300))
        _ = try await reader.check(Servers.postgres(), key: "p")
        await reader.close("p")
        count = await reader.openCount
        XCTAssertEqual(count, 0)
    }
}

/// Takes calls and never says a word.
final class Silent {
    let port: Int
    private let handle: Int32
    init() throws {
        handle = socket(AF_INET, SOCK_STREAM, 0)
        var address = sockaddr_in(), size = socklen_t(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let descriptor = handle
        let isBound = withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, size) == 0 && listen(descriptor, 8) == 0 && getsockname(descriptor, $0, &size) == 0 }
        }
        guard isBound else { throw AssistantError("No port") }
        port = Int(UInt16(bigEndian: address.sin_port))
    }
    deinit { Darwin.close(handle) }
}
