import AssistantCore
import SwiftUI

/// The project's database in its settings.
struct DatabaseSection: View {
    let project: Project
    @Environment(AppModel.self) private var model
    @State private var link: DatabaseLink?
    @State private var isDeclined = false
    @State private var isTesting = false
    /// Of the last test, when it isn't saved with the connection.
    @State private var problem: String?
    @State private var isDisconnecting = false

    var body: some View {
        SettingsSection(title: "Database", note: "The app looks things up in it by itself, and only reads.") {
            if let link {
                ConnectedDatabase(link: link, script: DatabaseWords.needsWarning(link) ? model.assistant.readOnlyUserScript(for: link) : "", isTesting: isTesting,
                                  problem: problem, test: test, change: { model.askingDatabase = DatabaseAsk(project: project.id, isChange: true) },
                                  disconnect: { isDisconnecting = true }, hide: { model.hideColumns($0, of: project.id) })
            } else {
                NoDatabase(project: project.name, guesses: model.databaseGuesses[project.id], isDeclined: isDeclined) {
                    model.askingDatabase = DatabaseAsk(project: project.id)
                }
            }
        }
        .onChange(of: model.revision, initial: true) {
            let now = model.databaseLink(of: project.id)
            // What was said about an earlier connection isn't about this one.
            if now != link { problem = nil }
            link = now
            isDeclined = model.isDatabaseDeclined(project.id)
        }
        .task(id: project.id) { await model.findDatabase(of: project.id) }
        .confirmationDialog("Disconnect the database?", isPresented: $isDisconnecting) {
            Button("Disconnect", role: .destructive) { model.disconnectDatabase(of: project.id) }
        } message: {
            Text("The connection string is deleted from the Keychain of this Mac. Look-ups already made stay in their requests and chats. Nothing changes in the database.")
        }
    }

    private func test() {
        isTesting = true
        problem = nil
        Task {
            problem = await model.testDatabase(of: project.id)
            isTesting = false
        }
    }
}

struct NoDatabase: View {
    let project: String
    let guesses: [DatabaseGuess]?
    let isDeclined: Bool
    let connect: () -> Void

    var body: some View {
        Text(verbatim: isDeclined ? "You said that \(project) needs no database. Reports say what the code shows, and not what the data holds now."
             : guesses.map { DatabaseWords.found($0, in: project) } ?? "Looking in the project's files…")
            .font(.reading).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        if !isDeclined {
            Text("Once it's connected, a report can also say what's in the database now: the record, its status and what belongs to it.")
                .font(.control).lineSpacing(2).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
        }
        Button(isDeclined ? "Connect one after all" : "Connect…", action: connect).buttonStyle(.normal)
    }
}

struct ConnectedDatabase: View {
    let link: DatabaseLink
    let script: String
    var isTesting = false
    var problem: String?
    let test: () -> Void
    let change: () -> Void
    let disconnect: () -> Void
    let hide: ([String]) -> Void
    @State private var showsScript = false

    var body: some View {
        if let trouble = problem ?? link.problem {
            NoticeRow(text: "The last try didn't work", detail: trouble, symbol: "exclamationmark.triangle", isRisk: true)
        }
        VStack(spacing: 0) {
            ForEach(Array(facts.enumerated()), id: \.offset) { index, fact in
                if index > 0 { Rule() }
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text(fact.0).foregroundStyle(Theme.second).frame(width: 100, alignment: .leading)
                    Text(verbatim: fact.1).textSelection(.enabled).fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
                }.font(.control).padding(.horizontal, 14).padding(.vertical, 7).accessibilityElement(children: .combine)
            }
        }.ledgerPanel()
        WrappingRow {
            Button(isTesting ? "Testing…" : "Test", action: test).buttonStyle(.normal).disabled(isTesting)
            Button("Change…", action: change).buttonStyle(.normal)
            Button("Disconnect…", action: disconnect).buttonStyle(.risk)
        }
        if link.isExposed {
            NoticeRow(text: DatabaseWords.exposed, detail: DatabaseWords.exposedDetail, symbol: "lock.open", isRisk: true)
        }
        if DatabaseWords.needsWarning(link) { writeNote }
        columns.padding(.top, 6)
    }

    private var facts: [(String, String)] {
        var list = [("Kind", link.kind.label)]
        if link.kind != .sqlite { list.append(("Server", DatabaseWords.server(of: link))) }
        list.append((link.kind == .sqlite ? "File" : "Database", link.database))
        if !link.user.isEmpty { list.append(("User", link.user + (link.canWrite == false ? ", who can only read" : link.canWrite == true ? ", who can also write" : ""))) }
        if let host = link.sshHost { list.append(("Through SSH", host)) }
        if let way = DatabaseWords.way(of: link) { list.append(("Connection", way)) }
        list.append(("Last tested", link.testedAt.map { When.words($0) } ?? "Never"))
        return list
    }

    private var writeNote: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(DatabaseWords.writeWarning(for: link), systemImage: "exclamationmark.triangle").font(.controlStrong).fixedSize(horizontal: false, vertical: true)
            Text(DatabaseWords.writeDetail).font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            if !script.isEmpty {
                FoldButton(title: "A script that makes a read-only user", isOpen: $showsScript)
                if showsScript { ReadOnlyScript(text: script) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading).padding(14).ledgerPanel()
    }

    private var columns: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Hidden columns").font(.controlStrong)
            Text(verbatim: DatabaseWords.alwaysHidden)
                .font(.control).lineSpacing(2).foregroundStyle(Theme.second).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            LinesEditor(lines: link.hiddenColumns, addTitle: "Hide", prompt: "For example: salary", emptyNote: "Add the names of other columns that nobody should see.", save: hide)
                .frame(maxWidth: 560, alignment: .leading)
        }
    }
}
