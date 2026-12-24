import AssistantCore
import Foundation
import Logging
import PostgresNIO

/// PostgreSQL. A look-up runs inside a read-only transaction that's always rolled back, as a query inside another query, so it
/// can't be anything but a SELECT there, and with a time limit that the server keeps.
final class PostgresSession: DatabaseSession {
    private let connection: PostgresConnection
    private let target: DatabaseTarget
    private let place: (host: String, port: Int)
    private let isEncrypted: Bool
    private let mark = StatementMark()
    private static let quiet = Logger(label: "database") { _ in SwiftLogNoOpLogHandler() }

    private init(_ connection: PostgresConnection, _ target: DatabaseTarget, _ place: (host: String, port: Int)) {
        self.connection = connection; self.target = target; self.place = place; isEncrypted = target.tls != .off
    }

    var isOpen: Bool { !connection.isClosed }
    func close() { let connection = connection; connection.close().whenComplete { _ in _ = connection } }
    func ping() async throws { _ = try await rows("SELECT '1'") }

    // MARK: Connecting

    static func open(_ target: DatabaseTarget, at place: (host: String, port: Int)) async throws -> PostgresSession {
        var wanted = target
        // Encrypted when the server can. Asked for in two steps, so that the app knows what it got.
        if target.tls == .prefer { wanted.tls = .require }
        do {
            do { return try await opened(wanted, place) } catch let error as PSQLError where target.tls == .prefer && error.code == .sslUnsupported {
                wanted.tls = .off
                return try await opened(wanted, place)
            }
        } catch { throw problem(error, target) }
    }

    private static func opened(_ target: DatabaseTarget, _ place: (host: String, port: Int)) async throws -> PostgresSession {
        do {
            // Read-only from the first moment. A pooler such as PgBouncer refuses settings here, because it shares its connections.
            // There the transaction alone keeps to reading, and nothing is set that another user of the pool could get.
            return PostgresSession(try await connect(target, place, settings: [("default_transaction_read_only", "on"), ("statement_timeout", "30000")]), target, place)
        } catch let error as PSQLError where refusesSettings(error) {
            return PostgresSession(try await connect(target, place, settings: []), target, place)
        }
    }

    private static func refusesSettings(_ error: PSQLError) -> Bool {
        guard let info = error.serverInfo else { return false }
        let state = info[.sqlState] ?? "", words = (info[.message] ?? "").lowercased()
        return words.contains("startup parameter") || words.contains("startup option") || ["08P01", "0A000", "42704", "22023"].contains(state)
    }

    private static func connect(_ target: DatabaseTarget, _ place: (host: String, port: Int), settings: [(String, String)]) async throws -> PostgresConnection {
        var configuration = PostgresConnection.Configuration(
            host: place.host, port: place.port, username: target.user, password: target.password, database: target.database, tls: try tls(target))
        configuration.options.connectTimeout = .seconds(10)
        configuration.options.requireBackendKeyData = false
        // Through SSH the address is this Mac, but the certificate is for the server.
        if place.host != target.host, !isAddress(target.host) { configuration.options.tlsServerName = target.host }
        configuration.options.additionalStartupParameters = [("client_encoding", "UTF8"), ("application_name", "Personal Assistant")] + settings
        let settled = configuration
        let opening = Task { try await PostgresConnection.connect(on: MultiThreadedEventLoopGroup.singleton.any(), configuration: settled, id: 1, logger: quiet) }
        // The library's own limit ends when the server takes the call. One that says nothing after that would be waited for without end.
        do { return try await Deadline.run(12) { try await opening.value } } catch {
            // One that comes through after all isn't kept.
            opening.cancel()
            Task { try? await opening.value.close() }
            let reason: any Error = error is Deadline.Passed ? ChannelError.connectTimeout(.seconds(12)) : error
            throw reason
        }
    }

    private static func tls(_ target: DatabaseTarget) throws -> PostgresConnection.Configuration.TLS {
        switch target.tls {
        case .off: .disable
        case .prefer: .prefer(try NIOSSLContext(configuration: Certificates.settings(target)))
        case .require, .checkAuthority, .checkAll: .require(try NIOSSLContext(configuration: Certificates.settings(target)))
        }
    }

    static func isAddress(_ host: String) -> Bool { host.contains(":") || host.allSatisfy { $0.isNumber || $0 == "." } }

    // MARK: Asking

    /// Runs one of the app's own statements. Every column has to be text.
    @discardableResult
    private func rows(_ sql: String) async throws -> [[String?]] {
        var result: [[String?]] = []
        for try await row in try await connection.query(PostgresQuery(unsafeSQL: mark.on(sql)), logger: Self.quiet) { result.append(Self.texts(row)) }
        return result
    }
    private static func texts(_ row: PostgresRow) -> [String?] {
        row.map { cell in cell.bytes.map { String(decoding: $0.readableBytesView, as: UTF8.self) } }
    }
    private static func quoted(_ text: String) -> String { "'" + text.replacingOccurrences(of: "'", with: "''") + "'" }

    /// Everything in `work` is one read-only transaction. When the task is cancelled, the statement is stopped on the server too.
    private func reading<T: Sendable>(seconds: Double, _ work: @escaping @Sendable () async throws -> T) async throws -> T {
        let mark = mark.renew()
        do {
            try await rows("BEGIN TRANSACTION READ ONLY")
            // For this transaction only, so nothing is left behind in a shared connection.
            var settings = [("statement_timeout", "\(Int(seconds * 1000))"), ("lock_timeout", "5000"), ("idle_in_transaction_session_timeout", "60000"),
                            ("standard_conforming_strings", "on"), ("extra_float_digits", "3"), ("bytea_output", "hex"), ("datestyle", "ISO"), ("client_encoding", "UTF8")]
            if let path = target.searchPath { settings.append(("search_path", path)) }
            let first = try await rows("SELECT pg_catalog.pg_backend_pid()::text, "
                                       + settings.map { "pg_catalog.set_config('\($0.0)', \(Self.quoted($0.1)), true)" }.joined(separator: ", "))
            guard let process = first.first?.first.flatMap({ $0 }).flatMap({ Int32($0) }) else { throw DatabaseProblem(.connection, "The server gave an answer the app doesn't know.") }
            let result = try await withTaskCancellationHandler { try await work() } onCancel: {
                Task.detached { await Self.stop(process, mark, self.target, self.place) }
            }
            try await rows("ROLLBACK")
            return result
        } catch {
            if isOpen { _ = try? await rows("ROLLBACK") }
            throw Self.problem(error, target)
        }
    }

    /// PostgreSQL takes the wish to stop a statement on another connection. That one may end up at another server, or the number
    /// may have gone to someone else, so only a statement with this look-up's own mark is stopped.
    static func stop(_ process: Int32, _ mark: String, _ target: DatabaseTarget, _ place: (host: String, port: Int)) async {
        _ = try? await Deadline.run(2.5) {
            let other = try await connect(target, place, settings: [])
            let words = """
                SELECT pg_catalog.pg_cancel_backend(pid)::text FROM pg_catalog.pg_stat_activity WHERE pid = \(process)
                  AND pid <> pg_catalog.pg_backend_pid() AND state = 'active' AND pg_catalog.strpos(query, \(quoted(mark))) > 0
                """
            do {
                // The wish can be there before the statement is.
                for _ in 0..<8 {
                    var count = 0
                    for try await _ in try await other.query(PostgresQuery(unsafeSQL: words), logger: quiet) { count += 1 }
                    if count > 0 { break }
                    try await Task.sleep(for: .milliseconds(200))
                }
            } catch {}
            try? await other.close()
        }
    }

    func read(_ sql: String, _ limits: ReadLimits, hides: @escaping @Sendable (String) -> Bool) async throws -> ReadResult {
        try await reading(seconds: limits.seconds) {
            let first = sql.split(whereSeparator: \.isWhitespace).first?.lowercased() ?? ""
            return first == "show" || first == "explain" ? try await self.plain(sql, limits) : try await self.wrapped(sql, limits)
        }
    }

    /// SHOW and EXPLAIN can't stand inside another query. They bring back text, and never a table's rows.
    private func plain(_ sql: String, _ limits: ReadLimits) async throws -> ReadResult {
        let answer = try await connection.query(PostgresQuery(unsafeSQL: mark.on(sql)), logger: Self.quiet)
        let columns = answer.columns.map { ReadResult.Column(name: $0.name) }
        var rows: [[String?]] = []
        for try await row in answer { if rows.count <= limits.rows { rows.append(Self.texts(row).map { $0.map { String($0.prefix(limits.cellCharacters + 1)) } }) } }
        return ReadResult(columns: columns, rows: Array(rows.prefix(limits.rows)), isCut: rows.count > limits.rows)
    }

    private func wrapped(_ sql: String, _ limits: ReadLimits) async throws -> ReadResult {
        // First only its shape, which runs nothing. Two statements can't be sent this way.
        let shape = try await connection.query(PostgresQuery(unsafeSQL: mark.on("SELECT * FROM (\n\(sql)\n) AS looked_up LIMIT 0")), logger: Self.quiet)
        let found = Array(shape.columns)
        for try await _ in shape {}
        guard !found.isEmpty else { throw DatabaseProblem(.query, "The query brings back no columns.") }
        let origins = try await origins(of: found)
        try await refuseWholeRows(found)
        // Each value as PostgreSQL itself prints it, cut on the server so that a huge one never travels.
        let names = found.indices.map { "c\($0 + 1)" }
        let values = names.map { "CASE WHEN pg_catalog.num_nulls(\($0)) = 0 THEN pg_catalog.\"left\"(pg_catalog.format('%s', \($0)), \(limits.cellCharacters + 1)) END" }
        let rows = try await rows("SELECT \(values.joined(separator: ", ")) FROM (\n\(sql)\n) AS looked_up (\(names.joined(separator: ", "))) LIMIT \(limits.rows + 1)")
        return ReadResult(columns: zip(found, origins).map { ReadResult.Column(name: $0.name, origin: $1) },
                          rows: Array(rows.prefix(limits.rows)), isCut: rows.count > limits.rows)
    }

    /// The tables' own names of columns that were given another one.
    private func origins(of columns: [PostgresColumn]) async throws -> [String?] {
        let places = columns.map { (table: UInt32(bitPattern: $0.tableOID), number: $0.columnAttributeNumber) }
        let wanted = Set(places.filter { $0.table != 0 }.map { "(\($0.table),\($0.number))" }).sorted()
        guard !wanted.isEmpty else { return columns.map { _ in nil } }
        var names: [String: String] = [:]
        for row in try await rows("SELECT attrelid::text, attnum::text, attname::text FROM pg_catalog.pg_attribute WHERE (attrelid::int8, attnum::int4) IN (\(wanted.joined(separator: ",")))") {
            if let table = row[0], let number = row[1], let name = row[2] { names["\(table) \(number)"] = name }
        }
        return places.map { names["\($0.table) \($0.number)"] }
    }

    /// A whole row in one value would show its columns without their names.
    private func refuseWholeRows(_ columns: [PostgresColumn]) async throws {
        let types = Set(columns.map(\.dataType.rawValue)).sorted().map(String.init).joined(separator: ",")
        let whole = try await rows("""
            SELECT t.typname::text FROM pg_catalog.pg_type t LEFT JOIN pg_catalog.pg_type e ON e.oid = t.typelem LEFT JOIN pg_catalog.pg_type b ON b.oid = t.typbasetype
            WHERE t.oid::int8 IN (\(types)) AND (t.typtype = 'c' OR e.typtype = 'c' OR b.typtype = 'c' OR t.typname IN ('record', '_record')) LIMIT 1
            """)
        guard whole.isEmpty else { throw DatabaseProblem(.query, "The query brings back a whole row as one value. Name the columns you need.") }
    }

    // MARK: What the database is like

    private static let ownSchemas = "n.nspname NOT IN ('pg_catalog', 'information_schema') AND n.nspname NOT LIKE 'pg\\_toast%' AND n.nspname NOT LIKE 'pg\\_temp%'"

    func check() async throws -> DatabaseCheck {
        try await reading(seconds: 20) {
            let row = try await self.rows("""
                SELECT pg_catalog.current_setting('server_version'),
                  (NOT pg_catalog.pg_is_in_recovery() AND (
                    COALESCE((SELECT rolsuper FROM pg_catalog.pg_roles WHERE rolname = current_user), false)
                    OR EXISTS (SELECT 1 FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
                      WHERE c.relkind IN ('r', 'p') AND \(Self.ownSchemas) AND pg_catalog.has_table_privilege(c.oid, 'INSERT, UPDATE, DELETE, TRUNCATE'))))::text
                """).first ?? []
            return DatabaseCheck(version: row.first.flatMap { $0 } ?? "", canWrite: row.count > 1 ? row[1].map { $0 == "true" } : nil, isEncrypted: self.isEncrypted)
        }
    }

    func outline() async throws -> DatabaseOutline {
        try await reading(seconds: 30) {
            let version = try await self.rows("SELECT pg_catalog.current_setting('server_version')").first?.first.flatMap { $0 } ?? ""
            var tables: [DatabaseOutline.Table] = [], places: [String: Int] = [:]
            for row in try await self.rows("""
                SELECT n.nspname::text, c.relname::text, c.relkind::text, c.reltuples::int8::text, a.attname::text,
                  pg_catalog.format_type(a.atttypid, a.atttypmod) || COALESCE((SELECT ' (' || pg_catalog.string_agg(e.enumlabel::text, ', ' ORDER BY e.enumsortorder) || ')'
                    FROM pg_catalog.pg_enum e WHERE e.enumtypid = a.atttypid), ''),
                  a.attnotnull::text,
                  EXISTS (SELECT 1 FROM pg_catalog.pg_index i WHERE i.indrelid = c.oid AND i.indisprimary AND a.attnum = ANY (i.indkey))::text
                FROM pg_catalog.pg_class c JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
                  JOIN pg_catalog.pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
                WHERE c.relkind IN ('r', 'p', 'v', 'm', 'f') AND \(Self.ownSchemas) AND pg_catalog.has_any_column_privilege(c.oid, 'SELECT')
                ORDER BY n.nspname, c.relname, a.attnum LIMIT 60000
                """) {
                let values = row.map { $0 ?? "" }, key = "\(values[0])\u{0}\(values[1])"
                if places[key] == nil {
                    places[key] = tables.count
                    tables.append(.init(schema: values[0], name: values[1], isView: ["v", "m"].contains(values[2]), rows: Int(values[3]).flatMap { $0 < 0 ? nil : $0 }))
                }
                if let index = places[key] {
                    tables[index].columns.append(.init(name: values[4], type: values[5], isKey: values[7] == "true", isRequired: values[6] == "true"))
                }
            }
            var before = ""
            for row in try await self.rows("""
                SELECT n.nspname::text, c.relname::text, fn.nspname::text, f.relname::text, a.attname::text, fa.attname::text, k.conname::text
                FROM pg_catalog.pg_constraint k JOIN pg_catalog.pg_class c ON c.oid = k.conrelid JOIN pg_catalog.pg_namespace n ON n.oid = c.relnamespace
                  JOIN pg_catalog.pg_class f ON f.oid = k.confrelid JOIN pg_catalog.pg_namespace fn ON fn.oid = f.relnamespace
                  JOIN LATERAL unnest(k.conkey, k.confkey) WITH ORDINALITY AS u (own, other, place) ON true
                  JOIN pg_catalog.pg_attribute a ON a.attrelid = k.conrelid AND a.attnum = u.own
                  JOIN pg_catalog.pg_attribute fa ON fa.attrelid = k.confrelid AND fa.attnum = u.other
                WHERE k.contype = 'f' AND \(Self.ownSchemas) ORDER BY n.nspname, c.relname, k.conname, u.place LIMIT 60000
                """) {
                let values = row.map { $0 ?? "" }
                guard let index = places["\(values[0])\u{0}\(values[1])"] else { continue }
                let key = "\(index) \(values[6])"
                tables[index].add(column: values[4], to: "\(values[2]).\(values[3])", values[5], joins: key == before)
                before = key
            }
            return DatabaseOutline(kind: .postgres, version: version, tables: tables)
        }
    }

    // MARK: Problems

    static func problem(_ error: any Error, _ target: DatabaseTarget) -> any Error {
        if error is DatabaseProblem || error is CancellationError || error is Deadline.Passed { return error }
        if (error as? PSQLError)?.serverInfo == nil, let words = Certificates.problem(error, target) { return words }
        guard let error = error as? PSQLError else { return Network.problem(error, target) }
        if let info = error.serverInfo {
            let state = info[.sqlState] ?? "", words = info[.message] ?? "The server gave no reason."
            switch state {
            case "28P01": return DatabaseProblem(.connection, "The server doesn't accept the user name or the password.")
            case "28000": return DatabaseProblem(.connection, "The server doesn't let this user in from here: \(words)")
            case "3D000": return DatabaseProblem(.connection, "There's no database named \(target.database) on that server.")
            case "53300": return DatabaseProblem(.connection, "The server has no free connection right now.")
            case "57014": return DatabaseProblem(.query, words.contains("timeout") ? "The query took too long, so it was stopped. Ask for less." : "The query was stopped.")
            case "25006": return DatabaseProblem(.query, "The database refused it, because the app's connection only reads.")
            case let state where ["08", "28", "57", "58"].contains(String(state.prefix(2))): return DatabaseProblem(.connection, "The server ended the connection: \(words)")
            default:
                let hint = info[.hint].map { " \($0)" } ?? ""
                return DatabaseProblem(.query, "\(words)\(words.hasSuffix(".") ? "" : ".")\(hint)")
            }
        }
        switch error.code {
        case .sslUnsupported: return DatabaseProblem(.connection, "The server has no encrypted connections, and the string asks for one. If that's fine on your network, use sslmode=disable.")
        case .authMechanismRequiresPassword: return DatabaseProblem(.connection, "The server wants a password, and the string has none.")
        case .unsupportedAuthMechanism: return DatabaseProblem(.connection, "The server signs users in in a way the app doesn't know. Ask for a user with a password.")
        case .saslError: return DatabaseProblem(.connection, "The server doesn't accept the password.")
        default: return error.underlying.map { Network.problem($0, target) } ?? DatabaseProblem(.connection, "The server closed the connection.")
        }
    }
}

extension DatabaseOutline.Table {
    /// Foreign keys come one column at a time. The columns of one key belong together.
    mutating func add(column: String, to table: String, _ other: String, joins last: Bool) {
        if last, !references.isEmpty {
            references[references.count - 1].columns.append(column)
            references[references.count - 1].to.append(other)
        } else { references.append(.init(columns: [column], table: table, to: [other])) }
    }
}
