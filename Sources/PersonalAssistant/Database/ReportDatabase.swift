import AssistantCore
import SwiftUI

/// Goes to a look-up in the report. Nil where there's nothing to go to.
private struct ShowLookupKey: EnvironmentKey { static let defaultValue: (@MainActor (String) -> Void)? = nil }
extension EnvironmentValues {
    var showLookup: (@MainActor (String) -> Void)? {
        get { self[ShowLookupKey.self] }
        set { self[ShowLookupKey.self] = newValue }
    }
}

/// The look-up a claim rests on.
struct LookupButton: View {
    let label: String
    @Environment(\.showLookup) private var show
    var body: some View {
        Button { show?(label) } label: {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "cylinder.split.1x2").font(.system(size: 10)).accessibilityHidden(true)
                Text(verbatim: "Database, \(label)").font(.small)
            }.foregroundStyle(show == nil ? Theme.second : Theme.link).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(show == nil).help("Go to what the database showed").accessibilityLabel("Go to look-up \(label) in the database")
    }
}

/// The report's look-ups asked once more, and what came of it.
struct LookedAgain: Equatable {
    var isLooking = false
    var at: Date?
    var differences: [LookupDifference] = []
    var problem: String?

    func difference(for lookup: Lookup) -> LookupDifference? { differences.first { $0.before.id == lookup.id } }

    var words: String? {
        guard let at, !isLooking, problem == nil else { return nil }
        let changed = differences.filter(\.hasChanged).count, when = When.words(at).inSentence
        if changed == 0 { return "Looked again \(when). Nothing has changed." }
        return "Looked again \(when). \(changed) of \(Counted.of(differences.count, "look-up")) \(changed == 1 ? "shows" : "show") something else now."
    }
}

/// "In the database now": what the look-ups showed when the report was written.
struct DatabaseNow: View {
    let findings: DatabaseFindings
    /// Nil when the database isn't connected any more.
    let link: DatabaseLink?
    var again = LookedAgain()
    /// The look-up a claim's button went to, so the list it's in is open.
    var wanted: String?
    var lookAgain: () -> Void = {}
    @State private var showsOthers = false

    static func place(_ label: String) -> String { "lookup:\(label)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            if !findings.isEmpty { head }
            ForEach(findings.groups) { group in FindingView(group: group, difference: group.lookup.flatMap(again.difference)).id(Self.place(group.label)) }
            if findings.groups.isEmpty && !findings.others.isEmpty { Text("The database was looked at. The report draws nothing from it.").font(.reading).foregroundStyle(Theme.second) }
            FailedLookups(lookups: findings.failed)
            if !findings.others.isEmpty { others }
        }
        .environment(\.connectedDatabase, link)
        .onChange(of: wanted, initial: true) { if findings.others.contains(where: { $0.label == wanted }) { showsOthers = true } }
    }

    private var head: some View {
        VStack(alignment: .leading, spacing: 6) {
            MainAndActions {
                Text(verbatim: findings.words(connected: link))
                    .font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
                if link != nil {
                    Button(action: lookAgain) { Label(again.isLooking ? "Looking…" : "Look again", systemImage: "arrow.clockwise") }.buttonStyle(.small)
                        .disabled(again.isLooking).help("Runs the same queries again and shows what has changed. The report stays as it is.")
                } else { Text("Not connected any more").font(.control).foregroundStyle(Theme.second) }
            }
            if let words = again.words {
                Label(words, systemImage: again.differences.contains(where: \.hasChanged) ? "arrow.triangle.2.circlepath" : "checkmark").font(.controlStrong)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let problem = again.problem { ProblemNote(text: problem) }
        }
    }

    private var others: some View {
        VStack(alignment: .leading, spacing: 8) {
            FoldButton(title: "\(Counted.of(findings.others.count, "other look-up")) for this report", isOpen: $showsOthers)
            if showsOthers {
                ForEach(findings.others) { lookup in
                    LookupRow(lookup: lookup, isOpen: lookup.label == wanted).id(Self.place(lookup.label))
                }
            }
        }
    }
}

/// What one look-up shows: the sentences, the rows, and the query on demand.
private struct FindingView: View {
    let group: DatabaseFindings.Group
    let difference: LookupDifference?
    @State private var showsQuery = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(group.texts.enumerated()), id: \.offset) { _, text in
                Text(verbatim: text).font(.readingStrong).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            if let lookup = group.lookup {
                LookupRows(lookup: lookup)
                if let difference, difference.hasChanged { ChangedSince(difference: difference) }
                FoldButton(title: "\(lookup.label), \(lookup.countWords.lowercased()): \(showsQuery ? "hide" : "show") the query", isOpen: $showsQuery)
                if showsQuery { QueryText(sql: lookup.sql) }
            } else { Text(verbatim: "Look-up \(group.label) isn't saved any more.").font(.control).foregroundStyle(Theme.second) }
        }
    }
}

/// The same look-up now, below what it showed for the report.
private struct ChangedSince: View {
    let difference: LookupDifference
    var body: some View {
        let changes = RowChanges(difference)
        VStack(alignment: .leading, spacing: 8) {
            Label("This has changed since", systemImage: "arrow.triangle.2.circlepath").font(.controlStrong)
            if difference.isElsewhere {
                Text("Another database is connected now, so these may be other rows and not later ones.").font(.control).fixedSize(horizontal: false, vertical: true)
            }
            PointList(points: changes.words)
            if difference.now.state == .done { LookupRows(lookup: difference.now, marked: changes.marked) }
        }
        .padding(.leading, 14).overlay(alignment: .leading) { Rectangle().fill(Theme.control).frame(width: 2).accessibilityHidden(true) }
    }
}

struct FailedLookups: View {
    let lookups: [Lookup]
    private static let most = 3
    var body: some View {
        if !lookups.isEmpty {
            VStack(alignment: .leading, spacing: 5) {
                ForEach(lookups.prefix(Self.most)) { lookup in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Image(systemName: "exclamationmark.triangle").font(.system(size: 11)).accessibilityHidden(true)
                        Text(verbatim: lookup.failureWords).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    }
                }
                if lookups.count > Self.most { Text("\(lookups.count - Self.most) more didn't work. They're in the history below.") }
            }.font(.control).foregroundStyle(Theme.second)
        }
    }
}

/// One quiet line for a report that had no database to look in.
struct DatabaseMissing: View {
    enum Reason: Equatable { case notConnected(String), notLookedAt }
    let reason: Reason
    let action: () -> Void
    var body: some View {
        MainAndActions {
            Text(verbatim: words).font(.reading).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            Button(button, action: action).buttonStyle(.small)
        }
    }
    private var words: String {
        switch reason {
        case .notConnected(let name): "The database wasn't looked at. This project uses \(name), which isn't connected."
        case .notLookedAt: "The database is connected, but this report was written without it."
        }
    }
    private var button: String { if case .notConnected = reason { "Connect…" } else { "Investigate again with it" } }
}

/// What the part about the database shows in a report. Nil leaves the part out.
enum DatabasePartState: Equatable {
    case findings(DatabaseFindings)
    case missing(DatabaseMissing.Reason)

    static func of(_ details: RequestDetails, guesses: [DatabaseGuess], isDeclined: Bool) -> DatabasePartState? {
        guard let report = details.report else { return nil }
        let findings = DatabaseFindings(report.body.data ?? [], lookups: details.lookups)
        if !findings.isEmpty || !findings.failed.isEmpty { return .findings(findings) }
        // Only while it can still make a difference.
        guard details.state == .reportReady else { return nil }
        if details.databaseLink != nil { return report.body.data == nil ? .missing(.notLookedAt) : nil }
        guard !isDeclined, let guess = guesses.first(where: \.isSupported) else { return nil }
        return .missing(.notConnected(guess.name))
    }
}
