import AssistantCore
import Foundation

/// What the app says about a project's database.
enum DatabaseWords {
    /// "Orders Portal uses PostgreSQL, seen in package.json and docker-compose.yml."
    static func found(_ guesses: [DatabaseGuess], in project: String) -> String {
        guard let first = main(of: guesses) else {
            return "The files of \(project) don't say which database it uses. You can still connect one."
        }
        var text = "\(project) uses \(first.name)" + (first.seenIn.isEmpty ? "." : ", seen in \(places(first.seenIn)).")
        let others = guesses.filter { $0.name != first.name }.map(\.name)
        if !others.isEmpty { text += " Its files also name \(others.joinedWithAnd)." }
        if !first.isSupported { text += " The app can't read \(first.name). It reads PostgreSQL, MySQL, MariaDB and SQLite." }
        return text
    }

    /// The one to ask for: the first the app can read, or else the first one found.
    static func main(of guesses: [DatabaseGuess]) -> DatabaseGuess? { guesses.first(where: \.isSupported) ?? guesses.first }

    private static func places(_ files: [String]) -> String {
        files.count <= 3 ? files.joinedWithAnd : files.prefix(2).joined(separator: ", ") + " and \(files.count - 2) other files"
    }

    static func example(for kind: DatabaseKind?) -> String {
        switch kind {
        case .postgres, nil: "postgresql://user:password@db.example.com:5432/orders"
        case .mysql: "mysql://user:password@db.example.com:3306/orders"
        case .sqlite: "/Users/you/orders-portal/data/orders.sqlite"
        }
    }

    static func otherForms(for kind: DatabaseKind?) -> String {
        switch kind {
        case .postgres: "The forms jdbc:postgresql://… and host=… dbname=… work too."
        case .mysql: "The form jdbc:mysql://… works too."
        case .sqlite: "The path of the database file on this Mac."
        case nil: "For MySQL it starts with mysql://, and for SQLite it's the path of the file."
        }
    }

    /// "orders on db.example.com", or the file's name.
    static func name(of link: DatabaseLink) -> String {
        link.kind == .sqlite ? (link.database as NSString).lastPathComponent : link.host.isEmpty ? link.database : "\(link.database) on \(link.host)"
    }

    static func server(of link: DatabaseLink) -> String {
        guard !link.host.isEmpty else { return "This Mac" }
        return link.port.map { "\(link.host), port \($0)" } ?? link.host
    }

    /// How safe the way to the server is. Nil for a file, and until it has been tested.
    static func way(of link: DatabaseLink) -> String? {
        guard link.kind != .sqlite, let isEncrypted = link.isEncrypted else { return nil }
        if isEncrypted { return "Encrypted" }
        return link.isExposed ? "Not encrypted" : link.sshHost != nil ? "Encrypted by SSH" : "Not encrypted, and it stays on this Mac"
    }
    static let exposed = "This connection isn't encrypted"
    static let exposedDetail = "The password and every row could be read by others on the way. Ask for a server with encryption and add sslmode=require to the string, or connect through SSH."

    static func writeWarning(for link: DatabaseLink) -> String {
        let user = link.user.isEmpty ? "in the string" : link.user
        return link.canWrite == nil ? "The app can't tell whether the user \(user) could also change data" : "The user \(user) could also change data"
    }
    static let writeDetail = "The app only reads, but its own checks can have a fault. Only a user that can't write is a real wall, so connect with one, above all for a live database."
    /// Said only where there's a server with users, and the user isn't known to be one that can't write.
    static func needsWarning(_ link: DatabaseLink) -> Bool { link.kind != .sqlite && link.canWrite != false }

    /// Which columns are left out in every project. The words are the ones that the look-ups themselves go by.
    static let alwaysHidden = "What's in a column with one of these words in its name never leaves the database: \(HiddenColumns.names.joined(separator: ", "))."
}

extension Lookup {
    /// "Read today, 14:05." and, when it's so, that the rows are another database's than the one that's connected now.
    func readWords(connected link: DatabaseLink?) -> String {
        [ranAt.map { "Read \(When.words($0).inSentence)." },
         isElsewhere(than: link) ? "From another database than the one that's connected now: \(source ?? "")." : nil].compactMap { $0 }.joined(separator: " ")
    }

    /// How a look-up reads in a list.
    var headline: String {
        let what = why.isEmpty ? "one query" : why
        return switch state {
        case .waiting: "Looking in the database: \(what)"
        case .done: "Looked in the database: \(what)"
        case .failed: "Couldn't look in the database: \(what)"
        case .refused: "Didn't run a query: \(what)"
        }
    }

    /// "3 rows", "First 50 rows" or "No rows".
    var countWords: String {
        guard state == .done else { return state == .waiting ? "" : state == .failed ? "Failed" : "Refused" }
        if rows.isEmpty { return "No rows" }
        return isCut ? "First \(Counted.of(rows.count, "row"))" : Counted.of(rows.count, "row")
    }

    /// One line for a report: which look-up it was, and why it brought nothing back.
    var failureWords: String {
        let what = why.isEmpty ? label : why
        return "\(state == .refused ? "The app didn't run a look-up" : "A look-up failed"): \(what.closed) \((problem ?? "It gave no reason.").closed)"
    }
}

extension String {
    /// With a full stop, unless it already ends like a sentence.
    var closed: String {
        let text = trimmingCharacters(in: .whitespacesAndNewlines)
        guard let last = text.last, !".!?।".contains(last) else { return text }
        return text + "."
    }
}

/// The part "In the database now" of a report: which look-up shows what, and which ones are left over.
struct DatabaseFindings: Equatable {
    struct Group: Identifiable, Equatable {
        var label: String
        var texts: [String]
        /// Nil when the report names one that isn't there.
        var lookup: Lookup?
        var id: String { label }
    }
    var groups: [Group] = []
    var others: [Lookup] = []
    var failed: [Lookup] = []

    var isEmpty: Bool { groups.isEmpty && others.isEmpty }
    private var shown: [Lookup] { groups.compactMap(\.lookup) + others }

    /// Where the rows below come from. When each was read stands under it.
    func words(connected link: DatabaseLink?) -> String {
        let old = shown.filter { $0.isElsewhere(than: link) }.count
        if old > 0 { return old == shown.count ? "Read from another database than the one that's connected now." : "Some of this was read from another database than the one that's connected now." }
        return "Read\(link.map { " from \(DatabaseWords.name(of: $0))" } ?? "") while the report was written. It may have changed since."
    }

    init(_ findings: [ReportBody.DataFinding], lookups: [Lookup]) {
        // Two findings from one look-up share its table.
        for finding in findings {
            if let place = groups.firstIndex(where: { $0.label == finding.lookup }) { groups[place].texts.append(finding.text) } else {
                groups.append(Group(label: finding.lookup, texts: [finding.text], lookup: lookups.last { $0.label == finding.lookup }))
            }
        }
        let used = Set(groups.map(\.label))
        others = lookups.filter { $0.state == .done && !used.contains($0.label) }
        failed = lookups.filter { $0.state == .failed || $0.state == .refused }
    }
}
