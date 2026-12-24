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

/// What the screens read about databases. All of it goes through here, so made-up data for pictures has one way in.
extension AppModel {
    func databaseLink(of project: RowID?) -> DatabaseLink? {
        guard let project else { return nil }
        return databasePreview.map { $0.links[project] } ?? (try? assistant.databaseLink(of: project))
    }

    /// The user said that this project needs none.
    func isDatabaseDeclined(_ project: RowID) -> Bool { databasePreview?.declined.contains(project) ?? assistant.isDatabaseDeclined(project) }

    func lookups(ofRequest request: RowID) -> [Lookup] {
        databasePreview.map { $0.lookups[request] ?? [] } ?? (try? assistant.lookups(of: request)) ?? []
    }
    func lookups(ofChat chat: RowID) -> [Lookup] {
        databasePreview.map { $0.lookups[chat] ?? [] } ?? (try? assistant.lookups(ofChat: chat)) ?? []
    }

    /// Looks through the project's files, once for each time the app is open unless asked again.
    func findDatabase(of project: RowID, again: Bool = false) async {
        guard again || databaseGuesses[project] == nil else { return }
        if let databasePreview { databaseGuesses[project] = databasePreview.guesses[project] ?? [] } else {
            databaseGuesses[project] = await assistant.guessDatabase(of: project)
        }
    }

    /// Asks a report's look-ups again. What's saved stays as it was.
    func lookAgain(_ request: RowID) async throws -> [LookupDifference] {
        if let databasePreview { return databasePreview.differences(of: request) }
        return try await assistant.lookAgain(request)
    }

    func declineDatabase(of project: RowID) { perform { try self.assistant.declineDatabase(of: project) } }
}

extension Evidence {
    /// The label of the look-up a quote was found in. Nil for a quote from a file.
    var lookupLabel: String? { file.hasPrefix(Self.lookupMark) ? String(file.dropFirst(Self.lookupMark.count)) : nil }
    static let lookupMark = "lookup:"
}
