import Foundation

/// Everything the app does with the databases of projects: connecting, the list of tables, asking once for a connection,
/// and running look-ups. The connection string stays between here, the Keychain and the reader.
struct DatabaseFlow: Sendable {
    /// In one round, and rounds in one step.
    static let mostInARound = 5, mostRounds = 4
    /// Characters of one result.
    static let longestResult = 20_000
    /// Stands at the end of a value that goes on.
    static let cutMark = "… (cut)"
    /// The list of tables is made again when it's older than this.
    static let outlineAge = 86_400.0
    /// The steps that may look something up. Never sorting, meetings, setup, scores or changes.
    static let stages: Set<Stage> = [.gather, .investigate, .check, .chat]

    let store: Store
    let paths: AppPaths
    let reader: (any DatabaseReading)?
    let secrets: any SecretStore
    private let known = KnownTargets()

    init(store: Store, paths: AppPaths, reader: (any DatabaseReading)?, secrets: any SecretStore) {
        self.store = store; self.paths = paths; self.reader = reader; self.secrets = secrets
        reader?.keepNotes(in: Self.notes(paths))
    }
    private static func notes(_ paths: AppPaths) -> URL { paths.root.appendingPathComponent("tunnels", isDirectory: true) }
    /// Ends an ssh that's left from an app that crashed or was forced to quit. Only at launch, before anything is connected.
    func endLeftovers() { KeptProcess.endLeftovers(in: Self.notes(paths)) }

    // MARK: Connecting

    func link(of project: RowID) throws -> DatabaseLink? { try store.databaseState(of: project).link }
    /// A run in this project may ask for look-ups.
    func isConnected(_ project: RowID) -> Bool { reader != nil && ((try? link(of: project)) ?? nil) != nil }

    private func needReader() throws -> any DatabaseReading {
        guard let reader else { throw AssistantError("This copy of the app can't read databases.") }
        return reader
    }

    func connect(_ text: String, sshHost: String?, for project: RowID) async throws -> DatabaseLink {
        let reader = try needReader()
        guard let found = try store.project(project) else { throw AssistantError("That project no longer exists.") }
        var target = try ConnectionText.read(text, folders: store.folders(of: project).map(\.url))
        target.sshHost = target.kind == .sqlite ? nil : try ConnectionText.sshHost(sshHost)
        if target.kind == .sqlite, target.database.hasPrefix(paths.root.resolvingSymlinksInPath().path + "/") {
            throw AssistantError("That file belongs to Personal Assistant itself.")
        }
        let wanted = target, key = newID()
        let check: DatabaseCheck, outline: DatabaseOutline
        do {
            (check, outline) = try await Deadline.run(90) {
                (try await reader.check(wanted, key: key), try await reader.outline(wanted, key: key))
            }
        } catch {
            Task { await reader.close(key) }
            throw Self.asError(error)
        }
        await reader.close(key)
        // A stop that came while the last answer did still means no.
        if Task.isCancelled { throw Self.asError(CancellationError()) }
        let link = DatabaseLink(
            projectID: project, kind: target.kind, host: target.host, port: target.kind == .sqlite ? nil : target.port, database: target.database,
            user: target.user, sshHost: target.sshHost, hiddenColumns: try store.hiddenColumns(of: project), canWrite: check.canWrite,
            isEncrypted: check.isEncrypted, testedAt: Date())
        // The secret first: a link without one would only fail later. A file's path is kept whole, because it may have been a relative one.
        let before = (try? secrets.read(project)) ?? nil
        try secrets.save(target.kind == .sqlite ? target.database : text.trimmingCharacters(in: .whitespacesAndNewlines), for: project)
        do {
            try store.write {
                // It may have been removed while the server was being tried.
                guard try store.project(project) != nil else { throw AssistantError("That project no longer exists.") }
                try store.save(link)
                try store.setDatabase(project, [("declined_at", .null)])
                try store.close(dedupeKey: Self.itemKey(project))
            }
        } catch {
            // The link that's still saved, if there is one, keeps its own secret. A project that's gone keeps none.
            if let before, (try? self.link(of: project)) ?? nil != nil { try? secrets.save(before, for: project) } else { try? secrets.delete(project) }
            throw error
        }
        known.set(target, for: project)
        await reader.close(project)
        try? save(outline, of: found.id)
        return link
    }

    func test(_ project: RowID) async throws -> DatabaseLink {
        let reader = try needReader()
        guard try link(of: project) != nil else { throw AssistantError("No database is connected to this project.") }
        do {
            let target = try target(of: project)
            let (check, outline) = try await Deadline.run(90) {
                (try await reader.check(target, key: project), try await reader.outline(target, key: project))
            }
            try? save(outline, of: project)
            guard var link = try link(of: project) else { throw AssistantError("No database is connected to this project.") }
            link.canWrite = check.canWrite; link.isEncrypted = check.isEncrypted; link.testedAt = Date(); link.problem = nil
            try store.write {
                try store.save(link)
                try store.close(dedupeKey: Self.itemKey(project))
            }
            return link
        } catch {
            let problem = Self.asError(error)
            if !(error is CancellationError) { try store.setDatabase(project, [("problem", .text(problem.message))]) }
            throw problem
        }
    }

    func disconnect(_ project: RowID) async throws {
        try forget(project)
        try store.write {
            try store.removeLink(of: project)
            try store.close(dedupeKey: Self.itemKey(project), as: "withdrawn")
        }
        await reader?.close(project)
    }
    /// The secret, the list of tables and what's in memory.
    func forget(_ project: RowID) throws {
        known.set(nil, for: project)
        // Without a link there should be none. If the Keychain says no then, nothing is lost.
        if try link(of: project) != nil { try secrets.delete(project) } else { try? secrets.delete(project) }
        try? FileManager.default.removeItem(at: paths.tables(of: project))
        try? FileManager.default.removeItem(at: paths.outline(of: project))
    }

    private func target(of project: RowID) throws -> DatabaseTarget {
        if let target = known.target(of: project) { return target }
        guard let link = try link(of: project), let text = try secrets.read(project) else {
            throw AssistantError("The connection isn't in this Mac's Keychain any more. Connect the database again in the project's settings.")
        }
        var target = try ConnectionText.read(text, folders: store.folders(of: project).map(\.url))
        target.sshHost = link.sshHost
        known.set(target, for: project)
        return target
    }

    static func asError(_ error: any Error) -> AssistantError {
        switch error {
        case let error as AssistantError: error
        case let problem as DatabaseProblem: AssistantError(problem.message)
        case is CancellationError: AssistantError("Stopped.")
        case is Deadline.Passed: AssistantError("The database didn't answer in time. If it's behind a VPN, check that the VPN is on.")
        default: AssistantError("The database couldn't be read.")
        }
    }

    func hide(_ names: [String], in project: RowID) throws {
        var seen: Set<String> = []
        let clean = names.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty && seen.insert($0.lowercased()).inserted }
        try store.setDatabase(project, [("hidden_json", .text(try JSON.encode(clean)))])
        // The list of tables says which ones are hidden.
        if let outline = savedOutline(of: project) { try? save(outline, of: project) }
    }

    /// For the database's owner to run. A user that can't write is safer than any promise of this app.
    static func readOnlyUserScript(for link: DatabaseLink) -> String {
        switch link.kind {
        case .postgres:
            let name = "\"\(link.database.replacingOccurrences(of: "\"", with: "\"\""))\""
            return """
            -- Run this as an administrator of the database. Choose the password yourself.
            CREATE ROLE assistant_reader LOGIN PASSWORD '<choose a password>';
            ALTER ROLE assistant_reader SET default_transaction_read_only = on;
            GRANT CONNECT ON DATABASE \(name) TO assistant_reader;
            -- Repeat the next three lines for each schema the app should read.
            GRANT USAGE ON SCHEMA public TO assistant_reader;
            GRANT SELECT ON ALL TABLES IN SCHEMA public TO assistant_reader;
            ALTER DEFAULT PRIVILEGES IN SCHEMA public GRANT SELECT ON TABLES TO assistant_reader;
            """
        case .mysql:
            let name = "`\(link.database.replacingOccurrences(of: "`", with: "``"))`"
            return """
            -- Run this as an administrator of the database. Choose the password yourself.
            CREATE USER 'assistant_reader'@'%' IDENTIFIED BY '<choose a password>';
            GRANT SELECT, SHOW VIEW ON \(name).* TO 'assistant_reader'@'%';
            """
        case .sqlite: return ""
        }
    }

    // MARK: Asking once

    static func itemKey(_ project: RowID) -> String { "database:\(project)" }

    /// Looks in the project's files again. The result is kept, so a step can use it without waiting.
    func guess(_ project: RowID) async -> [DatabaseGuess] {
        let folders = ((try? store.folders(of: project)) ?? []).map(\.url)
        let guesses = await Task.detached(priority: .utility) { DatabaseFinder.find(in: folders) }.value
        if let text = try? JSON.encode(guesses) {
            try? store.setDatabase(project, [("guesses_json", .text(text)), ("guessed_at", DBValue(Date()))])
        }
        return guesses
    }

    /// Asks for the connection when work has begun in a project that has a database and none is connected. Once, and nothing
    /// waits for it.
    func askOnce(_ project: RowID) throws {
        guard reader != nil else { return }
        try store.write {
            let state = try store.databaseState(of: project)
            guard state.link == nil, state.askedAt == nil, state.declinedAt == nil, let guess = state.guesses?.first(where: \.isSupported),
                  let found = try store.project(project),
                  try store.requests(in: project).contains(where: { $0.context != nil && !$0.state.isClosed }) else { return }
            try store.setDatabase(project, [("asked_at", DBValue(Date()))])
            try store.open(AttentionItem(
                id: newID(), projectID: project, kind: .database, need: "Connect the \(guess.name) database of \(found.name)?",
                why: "Then reports also say what's in it now. The app only reads, and nothing waits for this.",
                blocksWork: false, payload: "{}", dedupeKey: Self.itemKey(project), createdAt: Date()))
        }
    }

    func decline(_ project: RowID) throws {
        try store.write {
            try store.setDatabase(project, [("declined_at", DBValue(Date()))])
            try store.close(dedupeKey: Self.itemKey(project))
        }
    }

    /// Keeps the guess and the list of tables fresh in the background, for work that has just begun.
    func freshen(_ project: RowID) {
        guard reader != nil else { return }
        Task.detached(priority: .utility) {
            let state = try? store.databaseState(of: project)
            if state?.link != nil { _ = try? await currentOutline(of: project) } else if (state?.guessedAt ?? .distantPast).timeIntervalSinceNow < -Self.outlineAge {
                _ = await guess(project)
                try? askOnce(project)
            }
        }
    }

    // MARK: The list of tables

    private func savedOutline(of project: RowID) -> DatabaseOutline? {
        guard let data = try? Data(contentsOf: paths.outline(of: project)) else { return nil }
        return try? JSONDecoder().decode(DatabaseOutline.self, from: data)
    }
    private func save(_ outline: DatabaseOutline, of project: RowID) throws {
        // A project that was removed in the meantime leaves nothing behind.
        guard try link(of: project) != nil else { return }
        let hidden = HiddenColumns(own: try store.hiddenColumns(of: project))
        try AppPaths.writePrivate(try JSONEncoder().encode(outline), to: paths.outline(of: project))
        try AppPaths.writePrivate(Data(Self.text(of: outline, hidden).utf8), to: Self.tableFile(in: paths.tables(of: project)))
    }
    static func tableFile(in folder: URL) -> URL { folder.appendingPathComponent("tables.txt") }

    private func currentOutline(of project: RowID) async throws -> DatabaseOutline {
        let saved = savedOutline(of: project)
        if let saved, saved.madeAt.timeIntervalSinceNow > -Self.outlineAge { return saved }
        let reader = try needReader(), target = try target(of: project)
        let fresh = try await Deadline.run(60) { try await reader.outline(target, key: project) }
        try? save(fresh, of: project)
        return fresh
    }

    /// One line for each column, with its table, so that a search for either finds it.
    static func text(of outline: DatabaseOutline, _ hidden: HiddenColumns) -> String {
        var lines = ["\(outline.kind.label) \(outline.version). Made by the app from the database itself."]
        for table in outline.tables {
            lines.append("")
            lines.append("\(table.isView ? "view" : "table") \(table.fullName)" + (table.rows.map { $0 > 0 ? " (about \($0) rows)" : "" } ?? ""))
            for column in table.columns {
                let target = table.references.first { $0.columns == [column.name] }
                lines.append("  \(table.fullName).\(column.name) \(column.type)" + (column.isKey ? ", primary key" : column.isRequired ? ", not null" : "")
                             + (target.map { " -> \($0.table).\($0.to.first ?? "")" } ?? "") + (hidden.hides(column.name) ? " (hidden)" : ""))
            }
            for reference in table.references where reference.columns.count > 1 {
                lines.append("  \(table.fullName) (\(reference.columns.joined(separator: ", "))) -> \(reference.table) (\(reference.to.joined(separator: ", ")))")
            }
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: Look-ups

    struct Answer: Sendable {
        var state = Lookup.State.done
        var problem: String?
        var columns: [String] = []
        var rows: [[String?]] = []
        var isCut = false
        var hidden: [String] = []
        var source: String?
        var seconds = 0.0
        /// Nothing else can be asked either, so the rest needn't try.
        var isUnreachable = false
    }

    /// Checks a query, runs it and takes out what's hidden. Never throws: what went wrong is part of the answer, in words that
    /// say nothing about how the app is connected.
    func ask(_ sql: String, in project: RowID) async -> Answer {
        let began = Date()
        var answer = Answer()
        do {
            let reader = try needReader(), target = try target(of: project)
            answer.source = DatabaseLink.source(target.kind, host: target.host, port: target.kind == .sqlite ? nil : target.port, database: target.database,
                                                sshHost: target.sshHost)
            let outline = try await currentOutline(of: project)
            let hidden = HiddenColumns(own: try store.hiddenColumns(of: project))
            let query = try QueryCheck(kind: target.kind, hidden: hidden, outline: outline).pass(sql)
            let limits = ReadLimits()
            let result = try await Deadline.run(limits.seconds + 45) {
                try await reader.read(query.sql, in: target, key: project, limits: limits, hides: { hidden.hides($0) })
            }
            (answer.rows, answer.hidden) = hidden.masked(result, values: query.values)
            answer.columns = result.columns.map(\.name)
            answer.isCut = result.isCut
            Self.shorten(&answer, limits)
            reached(project)
        } catch let refusal as QueryRefusal {
            answer.state = .refused
            answer.problem = refusal.reason
        } catch let problem as DatabaseProblem where problem.kind == .query {
            answer.state = .failed
            answer.problem = scrubbed(problem.message, project)
            reached(project)
        } catch is CancellationError {
            answer.state = .failed
            answer.problem = Lookup.stopped
        } catch {
            answer.state = .failed
            answer.problem = Self.outOfReach
            answer.isUnreachable = true
            unreachable(project, Self.asError(error).message)
        }
        answer.seconds = Date().timeIntervalSince(began)
        return answer
    }

    /// Does the look-ups that a queued run waits for, one after the other, and puts the answers into what the run is told.
    /// Nil when it was stopped: those not done yet are done when the run gets its turn again.
    func lookUp(for run: Run, saying: (String) -> Void) async throws -> Run? {
        guard let project = run.projectID, Self.stages.contains(run.stage) else { throw AssistantError("This step can't look anything up.") }
        var isUnreachable = false
        for lookup in try store.lookups(forRun: run.id) where lookup.state == .waiting {
            saying("Looking in the database" + (lookup.why.isEmpty ? "" : ": \(lookup.why)"))
            var done = lookup
            if isUnreachable {
                // The others would only wait for the same silence.
                done.state = .failed; done.problem = Self.outOfReach; done.ranAt = Date()
            } else { (done, isUnreachable) = await asked(lookup, in: project) }
            if Task.isCancelled { return nil }
            try store.update(done)
        }
        return try store.write {
            // It may have been stopped or deleted in the meantime.
            guard var ready = try store.run(run.id), ready.state == .queued else { return nil }
            let results = Prompts.lookupResults(try store.lookups(forRun: run.id), left: isUnreachable ? 0 : ready.spec.lookupRoundsLeft ?? 0, isChat: run.stage == .chat)
            ready.spec.prompt = results
            ready.spec.rebuildPrompt = Prompts.join([ready.spec.rebuildPrompt, results])
            ready.spec.waitsForLookups = nil
            try store.update(ready)
            return ready
        }
    }

    private static let outOfReach = "The app couldn't reach the database."

    /// The same look-up with what the database says now.
    func asked(_ lookup: Lookup, in project: RowID) async -> (lookup: Lookup, isUnreachable: Bool) {
        let answer = await ask(lookup.sql, in: project)
        var done = lookup
        done.state = answer.state; done.columns = answer.columns; done.rows = answer.rows; done.isCut = answer.isCut
        done.hidden = answer.hidden; done.source = answer.source; done.problem = answer.problem; done.seconds = answer.seconds; done.ranAt = Date()
        return (done, answer.isUnreachable)
    }

    private static func shorten(_ answer: inout Answer, _ limits: ReadLimits) {
        var room = longestResult, rows: [[String?]] = []
        for row in answer.rows.prefix(limits.rows) {
            let short = row.map { cell in cell.map { $0.count > limits.cellCharacters ? $0.prefix(limits.cellCharacters) + cutMark : $0 } }
            room -= short.reduce(0) { $0 + ($1?.count ?? 4) + 3 }
            guard room >= 0 || rows.isEmpty else { break }
            rows.append(short)
        }
        if rows.count < answer.rows.count { answer.isCut = true }
        answer.rows = rows
    }

    /// A server's own words can name the user, the host and even the password.
    private func scrubbed(_ text: String, _ project: RowID) -> String {
        guard let target = known.target(of: project) else { return "The database refused the query." }
        var result = String(text.prefix(400))
        if let password = target.password, !password.isEmpty { result = result.replacingOccurrences(of: password, with: HiddenColumns.mark) }
        for name in [target.host, target.user] where name.count > 1 {
            for form in ["\"\(name)\"", "'\(name)'", "`\(name)`"] { result = result.replacingOccurrences(of: form, with: HiddenColumns.mark) }
        }
        if target.host.contains(".") { result = result.replacingOccurrences(of: target.host, with: HiddenColumns.mark) }
        return result
    }

    private func reached(_ project: RowID) {
        guard let link = try? link(of: project), link.problem != nil else { return }
        try? store.write {
            try store.setDatabase(project, [("problem", .null)])
            try store.close(dedupeKey: Self.itemKey(project))
        }
    }
    /// One item for a database that can't be reached, however many look-ups failed.
    private func unreachable(_ project: RowID, _ problem: String) {
        try? store.write {
            guard try link(of: project) != nil, let found = try store.project(project) else { return }
            try store.setDatabase(project, [("problem", .text(problem))])
            try store.open(AttentionItem(
                id: newID(), projectID: project, kind: .database, need: "The database of \(found.name) can't be reached.", why: problem,
                blocksWork: false, payload: "{}", dedupeKey: Self.itemKey(project), createdAt: Date()))
        }
    }

    func close() async {
        guard let reader else { return }
        _ = try? await Deadline.run(3) { await reader.closeAll() }
    }

    /// Kept for as long as the app is open, so the Keychain is asked once.
    private final class KnownTargets: @unchecked Sendable {
        private let lock = NSLock()
        private var targets: [RowID: DatabaseTarget] = [:]
        func target(of project: RowID) -> DatabaseTarget? { lock.withLock { targets[project] } }
        func set(_ target: DatabaseTarget?, for project: RowID) { lock.withLock { targets[project] = target } }
    }
}
