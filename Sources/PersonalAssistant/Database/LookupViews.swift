import AssistantCore
import SwiftUI

private struct ConnectedDatabaseKey: EnvironmentKey { static let defaultValue: DatabaseLink? = nil }
extension EnvironmentValues {
    var connectedDatabase: DatabaseLink? {
        get { self[ConnectedDatabaseKey.self] }
        set { self[ConnectedDatabaseKey.self] = newValue }
    }
}

/// What a look-up brought back: the rows, and what's left out of them.
struct LookupRows: View {
    let lookup: Lookup
    var marked: Set<CellPlace> = []
    /// The database that's connected now, to say so when the rows come from another one.
    @Environment(\.connectedDatabase) private var link

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            switch lookup.state {
            case .waiting: Text("Waiting for the database").font(.control).foregroundStyle(Theme.second)
            case .failed, .refused: ProblemNote(text: (lookup.problem ?? "It gave no reason.").closed)
            case .done:
                if lookup.rows.isEmpty { Text(verbatim: "No rows came back. \(lookup.readWords(connected: link))").font(.control).foregroundStyle(Theme.second) } else {
                    LookupTable(content: .init(lookup, marked: marked), label: lookup.why.isEmpty ? "Rows from the database" : lookup.why)
                    if !note.isEmpty { Text(verbatim: note).font(.small).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true) }
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private var note: String {
        [lookup.readWords(connected: link), lookup.isCut ? "The first \(Counted.of(lookup.rows.count, "row")). There are more." : "",
         lookup.hidden.isEmpty ? "" : "The app hides what's in \(lookup.hidden.joinedWithAnd)."].filter { !$0.isEmpty }.joined(separator: " ")
    }
}

/// The query, as it was sent. It wraps, because the AI often writes one long line.
struct QueryText: View {
    let sql: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: sql).font(.code).lineSpacing(3).foregroundStyle(Theme.ink).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true).padding(.horizontal, 12).padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading).background(Theme.code, in: RoundedRectangle(cornerRadius: 6))
            CopyButton("Copy query", text: sql)
        }
    }
}

/// Words that open and close what's below them.
struct FoldButton: View {
    let title: String
    @Binding var isOpen: Bool
    var body: some View {
        Button { isOpen.toggle() } label: {
            HStack(spacing: 5) {
                Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).rotationEffect(.degrees(isOpen ? 90 : 0)).accessibilityHidden(true)
                Text(verbatim: title).font(.control).multilineTextAlignment(.leading)
            }.foregroundStyle(Theme.link).contentShape(Rectangle())
        }
        .buttonStyle(.plain).accessibilityValue(isOpen ? "Open" : "Closed")
    }
}

/// One look-up on one line, which opens to its query and its rows. In a chat, and while a request is worked on.
struct LookupRow: View {
    let lookup: Lookup
    @State private var isOpen: Bool

    init(lookup: Lookup, isOpen: Bool = false) {
        self.lookup = lookup
        _isOpen = State(initialValue: isOpen)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button { isOpen.toggle() } label: { head }.buttonStyle(.plain).hoverShade()
                .accessibilityLabel(Text(verbatim: "\(lookup.headline). \(lookup.countWords)")).accessibilityValue(isOpen ? "Open" : "Closed")
                .help(isOpen ? "Close" : "Show the query and the rows")
            if isOpen {
                Rule()
                VStack(alignment: .leading, spacing: 10) {
                    // A problem already stands in the line above.
                    if lookup.state == .done || lookup.state == .waiting { LookupRows(lookup: lookup) }
                    QueryText(sql: lookup.sql)
                }.padding(12)
            }
        }.ledgerPanel()
    }

    private var head: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            if lookup.state == .waiting { ProgressView().controlSize(.small).scaleEffect(0.8).frame(width: 14, height: 14).accessibilityHidden(true) } else {
                Image(systemName: lookup.state == .done ? "cylinder.split.1x2" : "exclamationmark.triangle").font(.system(size: 12))
                    .foregroundStyle(lookup.state == .done ? Theme.second : Theme.risk).frame(width: 14).accessibilityHidden(true)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: lookup.headline).font(.control).foregroundStyle(Theme.ink)
                if lookup.state == .failed || lookup.state == .refused {
                    Text(verbatim: (lookup.problem ?? "It gave no reason.").closed).font(.control).foregroundStyle(Theme.second)
                }
            }.multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Text(verbatim: lookup.countWords).font(.control).foregroundStyle(Theme.second).lineLimit(1).fixedSize()
            Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold)).foregroundStyle(Theme.third)
                .rotationEffect(.degrees(isOpen ? 90 : 0)).accessibilityHidden(true)
        }.padding(.horizontal, 12).padding(.vertical, 8).contentShape(Rectangle())
    }
}

/// Look-ups in the history of a request, several in a row as one entry.
struct LookupHistory: View {
    let lookups: [Lookup]
    @State private var isOpen = false
    @State private var shown: RowID?

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            FoldButton(title: title, isOpen: $isOpen)
            if isOpen {
                ForEach(lookups) { lookup in
                    VStack(alignment: .leading, spacing: 5) {
                        FoldButton(title: (lookup.why.isEmpty ? lookup.label : lookup.why) + (lookup.countWords.isEmpty ? "" : ", \(lookup.countWords.lowercased())"),
                                   isOpen: Binding(get: { shown == lookup.id }, set: { shown = $0 ? lookup.id : nil }))
                        if shown == lookup.id {
                            if let problem = lookup.problem { Text(verbatim: problem.closed).font(.small).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true) }
                            QueryText(sql: lookup.sql)
                        }
                    }.padding(.leading, 14)
                }
            }
        }
    }

    private var title: String {
        if let now = lookups.last, now.state == .waiting { return now.headline }
        return lookups.count == 1 ? lookups[0].headline : "Looked in the database \(lookups.count) times"
    }
}
