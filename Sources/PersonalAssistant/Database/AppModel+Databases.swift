import AssistantCore
import Foundation

/// The sheet that asks for a connection string.
struct DatabaseAsk: Identifiable, Hashable {
    let project: RowID
    /// The report that had no database. It can be looked into again once one is connected.
    var request: RowID?
    /// Another one takes the place of the one that's connected.
    var isChange = false
    var id: RowID { project }
}

/// What the screens read about databases, and what their buttons do.
extension AppModel {
    func databaseLink(of project: RowID?) -> DatabaseLink? { project.flatMap { try? assistant.databaseLink(of: $0) } }

    /// The user said that this project needs none.
    func isDatabaseDeclined(_ project: RowID) -> Bool { assistant.isDatabaseDeclined(project) }

    func lookups(ofRequest request: RowID) -> [Lookup] { (try? assistant.lookups(of: request)) ?? [] }
    func lookups(ofChat chat: RowID) -> [Lookup] { (try? assistant.lookups(ofChat: chat)) ?? [] }

    /// Looks through the project's files, once for each time the app is open unless asked again.
    func findDatabase(of project: RowID, again: Bool = false) async {
        guard again || databaseGuesses[project] == nil else { return }
        databaseGuesses[project] = await assistant.guessDatabase(of: project)
    }

    /// Tries the connection again. Gives what went wrong only when it isn't saved with the connection.
    func testDatabase(of project: RowID) async -> String? {
        var problem: String?
        do { _ = try await assistant.testDatabase(of: project) } catch { problem = error.localizedDescription }
        refresh()
        return databaseLink(of: project)?.problem == nil ? problem : nil
    }

    /// Asks a report's look-ups again. What's saved stays as it was.
    func lookAgain(_ request: RowID) async -> LookedAgain {
        do {
            let differences = try await assistant.lookAgain(request)
            return LookedAgain(at: Date(), differences: differences)
        } catch { return LookedAgain(at: Date(), problem: error.localizedDescription) }
    }

    /// Takes up a report again that was written without the database.
    func investigateWithDatabase(_ request: RowID) { perform { try await self.assistant.investigateWithDatabase(request) } }

    func hideColumns(_ names: [String], of project: RowID) { perform { try self.assistant.setHiddenColumns(names, of: project) } }
    func disconnectDatabase(of project: RowID) { perform { try await self.assistant.disconnectDatabase(of: project) } }
    func declineDatabase(of project: RowID) { perform { try self.assistant.declineDatabase(of: project) } }
}

extension Evidence {
    /// The label of the look-up a quote was found in. Nil for a quote from a file.
    var lookupLabel: String? { file.hasPrefix(Self.lookupMark) ? String(file.dropFirst(Self.lookupMark.count)) : nil }
    static let lookupMark = "lookup:"
}
