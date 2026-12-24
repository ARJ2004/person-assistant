import AssistantCore
import Foundation

/// One open connection to a database.
protocol DatabaseSession: Sendable {
    func check() async throws -> DatabaseCheck
    func outline() async throws -> DatabaseOutline
    func read(_ sql: String, _ limits: ReadLimits, hides: @escaping @Sendable (String) -> Bool) async throws -> ReadResult
    /// A quick question, to see that the server is still there.
    func ping() async throws
    var isOpen: Bool { get }
    /// Lets go at once, whatever is still going on.
    func close()
}

/// Reads PostgreSQL, MySQL, MariaDB and SQLite databases, and only reads. Each project has one connection at a time, which is
/// closed after two idle minutes.
public actor DatabaseReader: DatabaseReading {
    private var lines: [RowID: Line] = [:]
    private let idleSeconds: Double
    private let ssh: String

    public init() { self.init(idleSeconds: 120) }
    /// Tests change the wait, and the program that stands for ssh.
    init(idleSeconds: Double, ssh: String = "/usr/bin/ssh") { self.idleSeconds = idleSeconds; self.ssh = ssh }

    private func line(_ key: RowID) -> Line {
        if let line = lines[key] { return line }
        let line = Line(idleSeconds: idleSeconds, ssh: ssh)
        lines[key] = line
        return line
    }

    public func check(_ target: DatabaseTarget, key: RowID) async throws -> DatabaseCheck {
        try await line(key).run(target, seconds: 30) { try await $0.check() }
    }
    public func outline(_ target: DatabaseTarget, key: RowID) async throws -> DatabaseOutline {
        try await line(key).run(target, seconds: 45) { try await $0.outline() }
    }
    public func read(_ sql: String, in target: DatabaseTarget, key: RowID, limits: ReadLimits,
                     hides: @escaping @Sendable (String) -> Bool) async throws -> ReadResult {
        // The server ends it at the limit. This is for a server that doesn't answer any more.
        try await line(key).run(target, seconds: limits.seconds + 5) { try await $0.read(sql, limits, hides: hides) }
    }
    public func close(_ key: RowID) async { await lines.removeValue(forKey: key)?.close() }
    public func closeAll() async {
        let all = lines.values
        lines = [:]
        for line in all { await line.close() }
    }
    /// How many connections are open now, for tests.
    var openCount: Int {
        get async {
            var count = 0
            for line in lines.values { count += await line.isOpen ? 1 : 0 }
            return count
        }
    }
}

/// One project's connection. What's asked of it waits its turn.
private actor Line {
    private let idleSeconds: Double
    private let ssh: String
    private var target: DatabaseTarget?
    private var session: (any DatabaseSession)?
    private var tunnel: Tunnel?
    private var last: Task<Void, Never>?
    private var usedAt = Date()
    private var turn = 0
    private var isClosed = false
    /// Statements that are being stopped on the server.
    private var leaving: [Int: Task<Void, Never>] = [:]

    init(idleSeconds: Double, ssh: String) { self.idleSeconds = idleSeconds; self.ssh = ssh }

    var isOpen: Bool { session?.isOpen == true }

    func run<T: Sendable>(_ target: DatabaseTarget, seconds: Double, _ work: @escaping @Sendable (any DatabaseSession) async throws -> T) async throws -> T {
        let before = last
        let task = Task { () async throws -> T in
            await before?.value
            try Task.checkCancellation()
            let session = try await self.ready(target)
            let inner = Task.detached { try await work(session) }
            do {
                let result = try await Deadline.run(seconds) {
                    try await withTaskCancellationHandler { try await inner.value } onCancel: { inner.cancel() }
                }
                self.finished()
                return result
            } catch {
                // After a stop or a silence nobody knows what the connection is still busy with.
                if error is Deadline.Passed || Task.isCancelled { self.letGo(session) { _ = await inner.result } } else if !session.isOpen { self.drop() }
                self.finished()
                if error is Deadline.Passed {
                    throw DatabaseProblem(.connection, "The database stopped answering. If it's behind a VPN, check that the VPN is on.")
                }
                throw error
            }
        }
        last = Task { _ = await task.result }
        return try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
    }

    private func ready(_ wanted: DatabaseTarget) async throws -> any DatabaseSession {
        if let session, target == wanted, session.isOpen {
            // A connection that sat for a while may be gone without a word, after a change of network for example.
            if Date().timeIntervalSince(usedAt) < 15 { return session }
            if (try? await Deadline.run(4) { try await session.ping() }) != nil { return session }
        }
        drop()
        var place = (host: wanted.host, port: wanted.port)
        if let host = wanted.sshHost {
            let opened = try await Tunnel.open(through: host, to: place, program: ssh)
            tunnel = opened
            place = ("127.0.0.1", opened.port)
        }
        do {
            let opened: any DatabaseSession = switch wanted.kind {
            case .postgres: try await PostgresSession.open(wanted, at: place)
            case .mysql: try await MySQLSession.open(wanted, at: place)
            case .sqlite: try SQLiteSession.open(wanted.database)
            }
            if isClosed || Task.isCancelled { opened.close(); throw CancellationError() }
            session = opened
            target = wanted
            return opened
        } catch {
            let words: any Error = tunnel?.isOpen == false ? DatabaseProblem(.connection, "The SSH connection through \(wanted.sshHost ?? "the host") ended.") : error
            drop()
            throw words
        }
    }

    private func finished() {
        usedAt = Date()
        turn += 1
        let turn = turn, wait = idleSeconds
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            await self?.closeIfIdle(turn)
        }
    }
    private func closeIfIdle(_ turn: Int) { if turn == self.turn { drop() } }

    private func drop() {
        session?.close()
        tunnel?.close()
        session = nil; tunnel = nil; target = nil
    }
    /// The next question gets a new connection. This one has a few seconds to stop its statement on the server.
    private func letGo(_ old: any DatabaseSession, until isDone: @escaping @Sendable () async -> Void) {
        let tunnel = tunnel, number = turn
        session = nil; self.tunnel = nil; target = nil
        leaving[number] = Task.detached {
            _ = try? await Deadline.run(3) { await isDone() }
            old.close()
            tunnel?.close()
            await self.left(number)
        }
    }
    private func left(_ number: Int) { leaving[number] = nil }

    /// Comes back when nothing of it is left on the server, or after a few seconds.
    func close() async {
        isClosed = true
        for task in leaving.values { await task.value }
        drop()
    }
}
