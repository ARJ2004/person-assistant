import AssistantCore
import Darwin
import Foundation
import Logging
import MySQLNIO

/// MySQL and MariaDB. The whole session only reads, and each look-up runs in a read-only transaction that's always rolled back.
/// The app never asks the server to take several statements at once, so it doesn't.
final class MySQLSession: DatabaseSession {
    private let connection: MySQLConnection
    private let target: DatabaseTarget
    private let place: (host: String, port: Int)
    private let isEncrypted: Bool
    private let mark = StatementMark()
    private static let quiet = Logger(label: "database") { _ in SwiftLogNoOpLogHandler() }

    private init(_ connection: MySQLConnection, _ target: DatabaseTarget, _ place: (host: String, port: Int)) {
        self.connection = connection; self.target = target; self.place = place; isEncrypted = target.tls != .off
    }

    var isOpen: Bool { !connection.isClosed }
    func close() { let connection = connection; connection.close().whenComplete { _ in _ = connection } }
    func ping() async throws { _ = try await rows("SELECT 1") }

    // MARK: Connecting

    static func open(_ target: DatabaseTarget, at place: (host: String, port: Int)) async throws -> MySQLSession {
        var wanted = target
        // Encrypted when the server can. Asked for in two steps, so that the app knows what it got.
        if target.tls == .prefer { wanted.tls = .require }
        do {
            let connection: MySQLConnection
            do { connection = try await connect(wanted, place) } catch MySQLError.secureConnectionRequired where target.tls == .prefer {
                wanted.tls = .off
                connection = try await connect(wanted, place)
            }
            let session = MySQLSession(connection, wanted, place)
            do { try await session.prepare() } catch { session.close(); throw error }
            return session
        } catch { throw problem(error, target) }
    }

    private static func connect(_ target: DatabaseTarget, _ place: (host: String, port: Int)) async throws -> MySQLConnection {
        var last: any Error = DatabaseProblem(.connection, "This Mac can't find a server named \(target.host). If it's behind a VPN, check that the VPN is on.")
        for address in try await addresses(place) {
            do {
                let future = MySQLConnection.connect(
                    to: address, username: target.user, database: target.database, password: target.password ?? "",
                    tlsConfiguration: target.tls == .off ? nil : Certificates.settings(target), enforceTLS: target.tls != .off && target.tls != .prefer,
                    serverHostname: PostgresSession.isAddress(target.host) ? nil : target.host, logger: quiet,
                    on: MultiThreadedEventLoopGroup.singleton.any())
                do { return try await Deadline.run(12) { try await future.get() } } catch {
                    // One that comes through after all isn't kept.
                    future.whenSuccess { $0.close().whenComplete { _ in } }
                    let reason: any Error = error is Deadline.Passed ? ChannelError.connectTimeout(.seconds(12)) : error
                    throw reason
                }
            } catch {
                last = error
                // Another address of the same server helps only when this one didn't answer.
                guard !(error is MySQLError), !(error is CancellationError) else { throw error }
            }
        }
        throw last
    }

    /// Looking a name up can take long, so it's done away from the threads that others need.
    private static func addresses(_ place: (host: String, port: Int)) async throws -> [SocketAddress] {
        try await Deadline.run(10) {
            await withCheckedContinuation { (continuation: CheckedContinuation<[SocketAddress], Never>) in
                DispatchQueue.global().async {
                    var hints = addrinfo(), found: UnsafeMutablePointer<addrinfo>?
                    hints.ai_family = AF_UNSPEC
                    hints.ai_socktype = SOCK_STREAM
                    defer { freeaddrinfo(found) }
                    guard getaddrinfo(place.host, String(place.port), &hints, &found) == 0 else { return continuation.resume(returning: []) }
                    var result: [SocketAddress] = [], next = found
                    while let entry = next?.pointee {
                        switch entry.ai_family {
                        case AF_INET: entry.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { result.append(SocketAddress($0.pointee, host: place.host)) }
                        case AF_INET6: entry.ai_addr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { result.append(SocketAddress($0.pointee, host: place.host)) }
                        default: break
                        }
                        next = entry.ai_next
                    }
                    continuation.resume(returning: result)
                }
            }
        }
    }

    /// Settings of this connection alone.
    private func prepare() async throws {
        let isMaria = try await rows("SELECT VERSION()").first?.first.flatMap { $0 }?.contains("MariaDB") == true
        try await rows("SET SESSION TRANSACTION READ ONLY")
        // One way of reading quotes, whatever the server is set to.
        try await rows("SET SESSION sql_mode = 'ONLY_FULL_GROUP_BY,NO_ENGINE_SUBSTITUTION'")
        try await rows("SET SESSION lock_wait_timeout = 5")
        // Older servers don't know a limit. There the app's own clock stops the statement.
        _ = try? await rows(isMaria ? "SET SESSION max_statement_time = 15" : "SET SESSION max_execution_time = 15000")
    }

    // MARK: Asking

    /// Runs one of the app's own statements.
    @discardableResult
    private func rows(_ sql: String) async throws -> [[String?]] {
        let query = TextQuery(mark.on(sql), rows: 100_000, characters: 20_000) {}
        try await connection.send(query, logger: Self.quiet).get()
        return query.found.rows
    }

    /// Everything in `work` is one read-only transaction. When the task is cancelled, or the time is up, the statement is
    /// stopped on the server too.
    private func reading<T: Sendable>(seconds: Double, _ work: @escaping @Sendable (_ number: Int64, _ mark: String) async throws -> T) async throws -> T {
        let mark = mark.renew()
        do {
            guard let number = try await rows("SELECT CONNECTION_ID()").first?.first.flatMap({ $0 }).flatMap({ Int64($0) }) else {
                throw DatabaseProblem(.connection, "The server gave an answer the app doesn't know.")
            }
            try await rows("START TRANSACTION READ ONLY")
            let timer = Task {
                try await Task.sleep(for: .seconds(seconds + 1))
                await Self.stop(number, mark, self.target, self.place)
            }
            defer { timer.cancel() }
            let result = try await withTaskCancellationHandler { try await work(number, mark) } onCancel: {
                Task.detached { await Self.stop(number, mark, self.target, self.place) }
            }
            if isOpen { try await rows("ROLLBACK") }
            return result
        } catch {
            if isOpen { _ = try? await rows("ROLLBACK") }
            throw Self.problem(error, target)
        }
    }

    /// The number alone could be someone else's behind a pooler or on another server, so only a statement with this look-up's own
    /// mark is stopped.
    static func stop(_ number: Int64, _ mark: String, _ target: DatabaseTarget, _ place: (host: String, port: Int)) async {
        _ = try? await Deadline.run(2.5) {
            let other = MySQLSession(try await connect(target, place), target, place)
            // The wish can be there before the statement is.
            for _ in 0..<8 {
                // Id, User, Host, db, Command, Time, State, Info. A user always sees their own.
                let running = (try? await other.rows("SHOW FULL PROCESSLIST")) ?? []
                if running.contains(where: { $0.count > 7 && $0[0] == "\(number)" && $0[7]?.contains(mark) == true }) {
                    _ = try? await other.rows("KILL QUERY \(number)")
                    break
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
            other.close()
        }
    }

    func read(_ sql: String, _ limits: ReadLimits, hides: @escaping @Sendable (String) -> Bool) async throws -> ReadResult {
        let connection = connection
        // Holds for a query without a LIMIT of its own.
        do { try await rows("SET SESSION sql_select_limit = \(limits.rows + 1)") } catch { throw Self.problem(error, target) }
        return try await reading(seconds: limits.seconds) { number, mark in
            let query = TextQuery(self.mark.on(sql), rows: limits.rows, characters: limits.cellCharacters + 1) {
                // Far more rows than are shown. The server is asked to stop, because closing the connection while it still
                // sends has made a MariaDB crash.
                Task.detached { await Self.stop(number, mark, self.target, self.place) }
            }
            do { try await connection.send(query, logger: Self.quiet).get() } catch { if !query.found.isTooMuch { throw error } }
            // The wish to stop may arrive late, so nothing more is asked here.
            if query.found.isTooMuch { try? await connection.close().get() }
            let found = query.found
            return ReadResult(columns: found.columns.map { ReadResult.Column(name: $0.name, origin: $0.orgName.isEmpty ? nil : $0.orgName) },
                              rows: found.rows, isCut: found.isCut)
        }
    }

    // MARK: What the database is like

    func check() async throws -> DatabaseCheck {
        try await reading(seconds: 20) { _, _ in
            let version = try await self.rows("SELECT VERSION()").first?.first.flatMap { $0 } ?? ""
            let grants = try? await self.rows("SHOW GRANTS").compactMap { $0.first.flatMap { $0 } }
            return DatabaseCheck(version: version, canWrite: grants.flatMap(Self.canWrite), isEncrypted: self.isEncrypted)
        }
    }

    /// Nil when the rights come from a role, whose own rights the server doesn't list here.
    static func canWrite(_ grants: [String]) -> Bool? {
        let writing: Set<String> = ["ALL PRIVILEGES", "INSERT", "UPDATE", "DELETE", "DROP", "ALTER", "CREATE", "INDEX", "TRIGGER", "SUPER", "FILE", "CREATE ROUTINE", "ALTER ROUTINE"]
        var hasRole = false
        for grant in grants {
            let upper = grant.uppercased()
            guard upper.hasPrefix("GRANT "), let end = upper.range(of: " ON ") else { hasRole = hasRole || upper.hasPrefix("GRANT "); continue }
            // Rights for single columns are in brackets, as in UPDATE (status).
            let rights = upper[upper.index(upper.startIndex, offsetBy: 6)..<end.lowerBound].replacing(/\([^)]*\)/, with: "")
            if rights.split(separator: ",").contains(where: { writing.contains($0.trimmingCharacters(in: .whitespaces)) }) { return true }
        }
        return hasRole ? nil : false
    }

    func outline() async throws -> DatabaseOutline {
        // The limit of an earlier look-up.
        do { try await rows("SET SESSION sql_select_limit = DEFAULT") } catch { throw Self.problem(error, target) }
        return try await reading(seconds: 30) { _, _ in
            let version = try await self.rows("SELECT VERSION()").first?.first.flatMap { $0 } ?? ""
            var tables: [DatabaseOutline.Table] = [], places: [String: Int] = [:]
            for row in try await self.rows("SELECT TABLE_NAME, TABLE_TYPE, TABLE_ROWS FROM information_schema.TABLES WHERE TABLE_SCHEMA = DATABASE() ORDER BY TABLE_NAME") {
                places[row[0] ?? ""] = tables.count
                tables.append(.init(name: row[0] ?? "", isView: row[1]?.contains("VIEW") == true, rows: row[2].flatMap { Int($0) }))
            }
            for row in try await self.rows("""
                SELECT TABLE_NAME, COLUMN_NAME, COLUMN_TYPE, COLUMN_KEY, IS_NULLABLE FROM information_schema.COLUMNS
                WHERE TABLE_SCHEMA = DATABASE() ORDER BY TABLE_NAME, ORDINAL_POSITION LIMIT 60000
                """) {
                guard let index = places[row[0] ?? ""] else { continue }
                tables[index].columns.append(.init(name: row[1] ?? "", type: row[2] ?? "", isKey: row[3] == "PRI", isRequired: row[4] == "NO"))
            }
            var before = ""
            for row in try await self.rows("""
                SELECT TABLE_NAME, COLUMN_NAME, REFERENCED_TABLE_SCHEMA, REFERENCED_TABLE_NAME, REFERENCED_COLUMN_NAME, CONSTRAINT_NAME, DATABASE()
                FROM information_schema.KEY_COLUMN_USAGE WHERE TABLE_SCHEMA = DATABASE() AND REFERENCED_TABLE_NAME IS NOT NULL
                ORDER BY TABLE_NAME, CONSTRAINT_NAME, ORDINAL_POSITION LIMIT 60000
                """) {
                let values = row.map { $0 ?? "" }
                guard let index = places[values[0]] else { continue }
                let key = "\(index) \(values[5])"
                tables[index].add(column: values[1], to: values[2] == values[6] ? values[3] : "\(values[2]).\(values[3])", values[4], joins: key == before)
                before = key
            }
            return DatabaseOutline(kind: .mysql, version: version, tables: tables)
        }
    }

    // MARK: Problems

    static func problem(_ error: any Error, _ target: DatabaseTarget) -> any Error {
        if error is DatabaseProblem || error is CancellationError || error is Deadline.Passed { return error }
        guard let error = error as? MySQLError else {
            return Certificates.problem(error, target) ?? Network.problem(error, target)
        }
        switch error {
        case .server(let packet):
            let words = packet.errorMessage
            switch packet.errorCode.rawValue {
            case 1045, 1698, 1130: return DatabaseProblem(.connection, "The server doesn't accept this user from here, or the password is wrong.")
            case 1044: return DatabaseProblem(.connection, "This user may not use the database \(target.database).")
            case 1049: return DatabaseProblem(.connection, "There's no database named \(target.database) on that server.")
            case 1040, 1203, 1226, 1129: return DatabaseProblem(.connection, "The server has no free connection right now: \(words)")
            case 3024, 1969: return DatabaseProblem(.query, "The query took too long, so it was stopped. Ask for less.")
            case 1317: return DatabaseProblem(.query, "The query was stopped.")
            case 1792, 1290: return DatabaseProblem(.query, "The database refused it, because the app's connection only reads.")
            default: return DatabaseProblem(.query, words)
            }
        case .invalidSyntax(let words), .duplicateEntry(let words): return DatabaseProblem(.query, words)
        case .secureConnectionRequired:
            return DatabaseProblem(.connection, "The server has no encrypted connections, and the string asks for one. If that's fine on your network, use ssl-mode=DISABLED.")
        case .unsupportedAuthPlugin(let name): return DatabaseProblem(.connection, "The server signs users in with \(name), which the app doesn't know. Ask for a user with a password.")
        default: return DatabaseProblem(.connection, "The server closed the connection.")
        }
    }
}

/// One statement whose values come back as the text the server itself makes of them. MySQLNIO's own command for that doesn't say
/// which columns there are when there are no rows.
final class TextQuery: MySQLCommand, @unchecked Sendable {
    struct Found: Sendable {
        var columns: [MySQLProtocol.ColumnDefinition41] = []
        var rows: [[String?]] = []
        var isCut = false
        /// So many rows that the server was asked to stop.
        var isTooMuch = false
    }

    private let sql: String
    private let most: Int
    private let characters: Int
    private let giveUp: @Sendable () -> Void
    private let lock = NSLock()
    private var result = Found()
    /// Columns still to come. Nil before the server has said how many there are.
    private var missing: Int?
    private var seen = 0

    init(_ sql: String, rows: Int, characters: Int, giveUp: @escaping @Sendable () -> Void) {
        self.sql = sql; most = rows; self.characters = characters; self.giveUp = giveUp
    }

    var found: Found { lock.withLock { result } }

    func activate(capabilities: MySQLProtocol.CapabilityFlags) throws -> MySQLCommandState {
        MySQLCommandState(response: [try .encode(MySQLProtocol.COM_QUERY(query: sql), capabilities: capabilities)])
    }

    func handle(packet: inout MySQLPacket, capabilities: MySQLProtocol.CapabilityFlags) throws -> MySQLCommandState {
        if packet.isError {
            let error = try packet.decode(MySQLProtocol.ERR_Packet.self, capabilities: capabilities)
            return MySQLCommandState(done: true, error: error.errorCode == .PARSE_ERROR ? MySQLError.invalidSyntax(error.errorMessage) : MySQLError.server(error))
        }
        guard let left = missing else {
            if packet.isOK { return MySQLCommandState(done: true) }
            missing = Int(try packet.decode(MySQLProtocol.COM_QUERY_Response.self, capabilities: capabilities).columnCount)
            return MySQLCommandState()
        }
        if left > 0 {
            let column = try packet.decode(MySQLProtocol.ColumnDefinition41.self, capabilities: capabilities)
            lock.withLock { result.columns.append(column) }
            missing = left - 1
            return MySQLCommandState()
        }
        // A row can start with the same byte, but only when its first value is longer than a packet can be.
        if packet.isEOF { return MySQLCommandState(done: true) }
        seen += 1
        guard seen <= most else {
            lock.withLock { result.isCut = true }
            if seen == most + 500 {
                lock.withLock { result.isTooMuch = true }
                giveUp()
            }
            return MySQLCommandState()
        }
        let columns = lock.withLock { result.columns }
        let values = try MySQLProtocol.TextResultSetRow.decode(from: &packet, columnCount: columns.count).values
        let row = zip(columns, values).map { column, value in value.map { Self.text($0, column, characters) } }
        lock.withLock { result.rows.append(row) }
        return MySQLCommandState()
    }

    /// Bytes are shown as MySQL's own program shows them, unless they're readable.
    private static func text(_ value: ByteBuffer, _ column: MySQLProtocol.ColumnDefinition41, _ characters: Int) -> String {
        let bytes = value.readableBytesView.prefix(characters * 4)
        // 63 is the character set of bytes that aren't text. Numbers and dates have it too, and are text here all the same.
        let canBeBytes: Set<UInt8> = [0x0f, 0x10, 0xf9, 0xfa, 0xfb, 0xfc, 0xfd, 0xfe, 0xff]
        if column.columnType.rawValue == 0x10 || (column.characterSet.rawValue == 63 && canBeBytes.contains(column.columnType.rawValue)) {
            // A cut can fall inside a letter.
            let text = (0..<4).lazy.compactMap { String(bytes: bytes.dropLast(bytes.count < value.readableBytes ? $0 : 0), encoding: .utf8) }.first
            if column.columnType.rawValue == 0x10 || text == nil || text?.unicodeScalars.contains(where: { $0.value < 32 && ![9, 10, 13].contains($0.value) }) == true {
                return String(("0x" + bytes.prefix(characters / 2 + 1).map { String(format: "%02X", $0) }.joined()).prefix(characters))
            }
        }
        return String(String(decoding: bytes, as: UTF8.self).prefix(characters))
    }
}
