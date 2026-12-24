import Foundation

/// The databases of projects: finding, connecting, reading. Nothing here can write to one.
extension Assistant {
    public func guessDatabase(of project: RowID) async -> [DatabaseGuess] { [] }
    public func databaseLink(of project: RowID) throws -> DatabaseLink? { nil }
    /// Reads the connection string, tries it and saves it, the secret in the Keychain. Saves nothing when it fails.
    public func connectDatabase(_ text: String, sshHost: String?, for project: RowID) async throws -> DatabaseLink {
        throw AssistantError("Databases can't be connected yet.")
    }
    public func testDatabase(of project: RowID) async throws -> DatabaseLink { throw AssistantError("No database is connected.") }
    public func setHiddenColumns(_ names: [String], of project: RowID) throws {}
    public func disconnectDatabase(of project: RowID) async throws {}
    /// The user doesn't want a database for this project. Never asked again, and still possible in its settings.
    public func declineDatabase(of project: RowID) throws {}
    public func readOnlyUserScript(for link: DatabaseLink) -> String { "" }
    /// In the order they ran.
    public func lookups(of request: RowID) throws -> [Lookup] { [] }
    public func lookups(ofChat chat: RowID) throws -> [Lookup] { [] }
    /// Asks the request's look-ups again. What's saved stays as it was.
    public func lookAgain(_ request: RowID) async throws -> [LookupDifference] { [] }
    /// Takes up a report again now that a database is connected, as a correction does.
    public func investigateWithDatabase(_ request: RowID) async throws {}
}
