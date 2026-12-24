import AssistantCore
@testable import DatabaseKit
import Foundation
import Logging
import MySQLNIO
import PostgresNIO
import XCTest

/// The servers that Scripts/test-databases.sh starts. Without them these tests are left out, except where they have to run.
enum Servers {
    static func value(_ name: String) throws -> String {
        if let value = ProcessInfo.processInfo.environment[name], !value.isEmpty { return value }
        if ProcessInfo.processInfo.environment["TEST_DATABASES"] != nil { XCTFail("\(name) isn't set") }
        throw XCTSkip("Needs the servers of Scripts/test-databases.sh")
    }
    static func port(_ name: String) throws -> Int {
        // Outside of XCTUnwrap, which takes a skipped test for a failed one.
        let text = try value(name)
        return try XCTUnwrap(Int(text))
    }

    static let password = "Zx9-very%secret"
    static func postgres(user: String = "owner", password: String? = password, database: String = "orders", port: Int? = nil, tls: DatabaseTarget.TLS = .prefer,
                         host: String = "localhost", certificate: String? = nil, ssh: String? = nil) throws -> DatabaseTarget {
        DatabaseTarget(kind: .postgres, host: host, port: try port ?? Self.port("TEST_POSTGRES_PORT"), database: database, user: user, password: password,
                       tls: tls, rootCertificate: certificate, sshHost: ssh)
    }
    static func mysql(_ port: String = "TEST_MYSQL_PORT", user: String = "owner", password: String? = password, database: String = "orders", tls: DatabaseTarget.TLS = .prefer,
                      host: String = "127.0.0.1", certificate: String? = nil) throws -> DatabaseTarget {
        DatabaseTarget(kind: .mysql, host: host, port: try Self.port(port), database: database, user: user, password: password, tls: tls, rootCertificate: certificate)
    }
}

/// Runs statements that change things, past everything under test.
enum Writer {
    private static let quiet = Logger(label: "writer") { _ in SwiftLogNoOpLogHandler() }

    @discardableResult
    static func postgres(_ statements: [String]) async throws -> [String?] {
        let target = try Servers.postgres()
        let connection = try await PostgresConnection.connect(
            on: MultiThreadedEventLoopGroup.singleton.any(),
            configuration: .init(host: target.host, port: target.port, username: target.user, password: target.password, database: target.database, tls: .disable), id: 9, logger: quiet)
        var last: [String?] = []
        do {
            for statement in statements {
                last = []
                for try await row in try await connection.query(PostgresQuery(unsafeSQL: statement), logger: quiet) {
                    last.append(row.first { _ in true }?.bytes.map { String(decoding: $0.readableBytesView, as: UTF8.self) })
                }
            }
        } catch { try? await connection.close(); throw AssistantError(String(reflecting: error)) }
        try await connection.close()
        return last
    }

    @discardableResult
    static func mysql(_ port: String, _ statements: [String]) async throws -> [String?] {
        let target = try Servers.mysql(port)
        let connection = try await MySQLConnection.connect(
            to: SocketAddress(ipAddress: "127.0.0.1", port: target.port), username: target.user, database: target.database, password: target.password,
            tlsConfiguration: Certificates.settings(target), logger: quiet, on: MultiThreadedEventLoopGroup.singleton.any()).get()
        var last: [String?] = []
        do {
            for statement in statements {
                last = try await connection.simpleQuery(statement).get().map { row in
                    row.values.first?.map { String(decoding: $0.readableBytesView, as: UTF8.self) }
                }
            }
        } catch { try? await connection.close().get(); throw error }
        try await connection.close().get()
        return last
    }
}

/// The same few rows on every server.
enum Fixture {
    static func postgres() async throws {
        try await Writer.postgres([
            "DROP SCHEMA public CASCADE", "CREATE SCHEMA public", "DROP SCHEMA IF EXISTS stock CASCADE", "CREATE SCHEMA stock",
            "CREATE TYPE invoice_state AS ENUM ('draft', 'in progress', 'paid')",
            "CREATE TABLE invoices (id serial PRIMARY KEY, number text NOT NULL, status invoice_state, total numeric(30,4), card_number text)",
            "CREATE TABLE payments (id serial PRIMARY KEY, invoice_id int REFERENCES invoices (id), amount numeric)",
            "CREATE TABLE stock.items (a int, b int, invoice_id int, PRIMARY KEY (a, b))",
            "CREATE TABLE stock.moves (a int, b int, FOREIGN KEY (a, b) REFERENCES stock.items (a, b))",
            "INSERT INTO invoices (number, status, total, card_number) VALUES ('INV-1023', 'paid', 12.5, '4111'), ('INV-1024', NULL, NULL, NULL)",
            "INSERT INTO payments (invoice_id, amount) SELECT 1, g FROM generate_series(1, 200) g",
            "CREATE FUNCTION change_it() RETURNS int LANGUAGE sql VOLATILE AS $$ UPDATE invoices SET status = 'draft' RETURNING id $$",
            "ALTER DATABASE orders SET timezone = 'Asia/Kolkata'"])
    }
    static func mysql(_ server: String) async throws {
        try await Writer.mysql(server, [
            "SET foreign_key_checks = 0", "DROP TABLE IF EXISTS payments, invoices, kinds, extra", "DROP FUNCTION IF EXISTS change_it", "DROP PROCEDURE IF EXISTS change_all",
            "CREATE TABLE invoices (id int AUTO_INCREMENT PRIMARY KEY, number varchar(40) NOT NULL, status enum('draft','in progress','paid'), total decimal(30,4), card_number text)",
            "CREATE TABLE payments (id int AUTO_INCREMENT PRIMARY KEY, invoice_id int, amount int, CONSTRAINT pays FOREIGN KEY (invoice_id) REFERENCES invoices (id))",
            "INSERT INTO invoices (number, status, total, card_number) VALUES ('INV-1023', 'paid', 12.5, '4111'), ('INV-1024', NULL, NULL, NULL)",
            "INSERT INTO payments (invoice_id, amount) WITH RECURSIVE g AS (SELECT 1 AS n UNION ALL SELECT n + 1 FROM g WHERE n < 200) SELECT 1, n FROM g",
            "CREATE FUNCTION change_it() RETURNS int DETERMINISTIC MODIFIES SQL DATA BEGIN UPDATE invoices SET status = 'draft'; RETURN 1; END",
            "CREATE PROCEDURE change_all() BEGIN UPDATE invoices SET status = 'draft'; END"])
    }
}

class ReaderTestCase: XCTestCase {
    var reader: DatabaseReader!

    override func setUp() async throws {
        try await super.setUp()
        reader = DatabaseReader()
    }
    override func tearDown() async throws {
        await reader?.closeAll()
        reader = nil
        try await super.tearDown()
    }

    /// Asks the driver itself. The check of the query, which is the first layer, isn't in the way.
    func ask(_ sql: String, _ target: DatabaseTarget, _ limits: ReadLimits = ReadLimits(), hides: @escaping @Sendable (String) -> Bool = { _ in false }) async throws -> ReadResult {
        try await reader.read(sql, in: target, key: "p", limits: limits, hides: hides)
    }
    func problem(_ what: String = "", file: StaticString = #filePath, line: UInt = #line, _ work: () async throws -> Void) async -> DatabaseProblem {
        do { try await work() } catch let error as DatabaseProblem {
            for word in [Servers.password, "Zx9"] { XCTAssertFalse(error.message.contains(word), error.message, file: file, line: line) }
            return error
        } catch { XCTFail("\(what) ended with \(error)", file: file, line: line); return DatabaseProblem(.query, "") }
        XCTFail("Nothing refused \(what)", file: file, line: line)
        return DatabaseProblem(.query, "")
    }
    func wait(_ what: String, seconds: Double, until isTrue: () async throws -> Bool) async throws {
        let end = Date().addingTimeInterval(seconds)
        while Date() < end {
            if try await isTrue() { return }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTFail("Waited too long for \(what)")
    }
}
