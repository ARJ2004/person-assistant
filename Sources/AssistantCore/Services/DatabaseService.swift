import Foundation

/// The databases of projects: finding, connecting, reading. Nothing here can write to one.
extension Assistant {
    /// Looks through the project's files on this Mac. The most likely first.
    public func guessDatabase(of project: RowID) async -> [DatabaseGuess] { await databases.guess(project) }
    public func databaseLink(of project: RowID) throws -> DatabaseLink? { try databases.link(of: project) }
    /// Reads the connection string, tries it and saves it, the secret in the Keychain. Saves nothing when it fails.
    public func connectDatabase(_ text: String, sshHost: String?, for project: RowID) async throws -> DatabaseLink {
        try await databases.connect(text, sshHost: sshHost, for: project)
    }
    public func testDatabase(of project: RowID) async throws -> DatabaseLink { try await databases.test(project) }
    /// Columns to hide on top of the ones that are always hidden.
    public func setHiddenColumns(_ names: [String], of project: RowID) throws { try databases.hide(names, in: project) }
    public func disconnectDatabase(of project: RowID) async throws { try await databases.disconnect(project) }
    /// The user doesn't want a database for this project. Never asked again, and still possible in its settings.
    public func declineDatabase(of project: RowID) throws { try databases.decline(project) }
    public func isDatabaseDeclined(_ project: RowID) -> Bool { (try? store.databaseState(of: project))?.declinedAt != nil }
    public func readOnlyUserScript(for link: DatabaseLink) -> String { DatabaseFlow.readOnlyUserScript(for: link) }
    /// In the order they ran.
    public func lookups(of request: RowID) throws -> [Lookup] { try store.lookups(of: request) }
    public func lookups(ofChat chat: RowID) throws -> [Lookup] { try store.lookups(ofChat: chat) }

    /// Asks the request's look-ups again. What's saved stays as it was.
    public func lookAgain(_ request: RowID) async throws -> [LookupDifference] {
        var seen: Set<String> = []
        let before = try store.lookups(of: request).filter { lookup in
            // A plan isn't data, and it changes by itself.
            lookup.state == .done && !lookup.sql.lowercased().hasPrefix("explain") && seen.insert(lookup.sql).inserted
        }
        guard let project = before.first?.projectID else { throw AssistantError("This report has no look-ups to ask again.") }
        var result: [LookupDifference] = []
        for lookup in before {
            let now = await databases.asked(lookup, in: project)
            try Task.checkCancellation()
            if now.isUnreachable { throw AssistantError(try databases.link(of: project)?.problem ?? now.lookup.problem ?? "The database can't be reached.") }
            result.append(LookupDifference(before: lookup, now: now.lookup))
        }
        return result
    }
    /// Takes up a report again now that a database is connected, as a correction does.
    public func investigateWithDatabase(_ request: RowID) async throws {
        try flow.lookIntoDatabase(request)
        await center.kick()
    }

    /// One question through the same checks and limits as the AI's. Nothing is saved.
    public func askDatabase(_ sql: String, of project: RowID) async throws -> Lookup {
        guard try databases.link(of: project) != nil else { throw AssistantError("No database is connected to this project.") }
        let question = Lookup(id: newID(), label: "L1", projectID: project, stage: .chat, sql: sql, why: "", createdAt: Date())
        let now = await databases.asked(question, in: project)
        if now.isUnreachable { throw AssistantError(try databases.link(of: project)?.problem ?? now.lookup.problem ?? "The database can't be reached.") }
        return now.lookup
    }
}
