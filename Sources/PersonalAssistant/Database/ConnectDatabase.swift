import AssistantCore
import SwiftUI

/// Asks for the connection string of a project's database. Always the same size, and what's inside scrolls.
struct ConnectDatabaseSheet: View {
    let ask: DatabaseAsk
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    /// Only here and in the field. Never in what's kept of unfinished typing.
    @State private var text = ""
    @State private var isShown = false
    @State private var sshHost = ""
    @State private var usesSSH = false
    @State private var phase = ConnectDatabaseForm.Phase.asking
    @State private var problem: String?
    @State private var work: Task<Void, Never>?

    var body: some View {
        ConnectDatabaseForm(
            project: model.project(ask.project)?.name ?? "this project", guesses: model.databaseGuesses[ask.project],
            subscription: model.engine(of: model.project(ask.project)).subscriptionName, isChange: ask.isChange, canLookAgain: ask.request != nil,
            phase: phase, problem: problem, text: $text, isShown: $isShown, sshHost: $sshHost, usesSSH: $usesSSH, actions: actions)
            .task { await model.findDatabase(of: ask.project, again: true) }
            .onDisappear {
                work?.cancel()
                text = ""
            }
            .interactiveDismissDisabled(phase == .connecting || phase == .stopping)
    }

    private var actions: ConnectDatabaseForm.Actions {
        .init(connect: connect, stop: { phase = .stopping; work?.cancel() }, close: { dismiss() },
              decline: { model.declineDatabase(of: ask.project); dismiss() },
              lookAgain: {
                  if let request = ask.request { model.perform { try await model.assistant.investigateWithDatabase(request) } }
                  dismiss()
              })
    }

    private func connect() {
        let string = text.trimmingCharacters(in: .whitespacesAndNewlines), host = sshHost.trimmingCharacters(in: .whitespaces)
        guard phase == .asking, !string.isEmpty else { return }
        phase = .connecting
        problem = nil
        work = Task {
            do {
                let link = try await model.assistant.connectDatabase(string, sshHost: usesSSH && !host.isEmpty ? host : nil, for: ask.project)
                text = ""
                isShown = false
                phase = .connected(link, script: link.canWrite == true ? model.assistant.readOnlyUserScript(for: link) : "")
                model.refresh()
            } catch {
                // Pressing Cancel isn't a fault.
                if !Task.isCancelled { problem = error.localizedDescription }
                phase = .asking
            }
        }
    }
}

/// The sheet's content, from plain values.
struct ConnectDatabaseForm: View {
    enum Phase: Equatable { case asking, connecting, stopping, connected(DatabaseLink, script: String) }
    struct Actions {
        var connect: () -> Void = {}, stop: () -> Void = {}, close: () -> Void = {}, decline: () -> Void = {}, lookAgain: () -> Void = {}
    }
    static let size = CGSize(width: 620, height: 560)

    let project: String
    /// Nil while the files are being looked through.
    let guesses: [DatabaseGuess]?
    let subscription: String
    var isChange = false
    var canLookAgain = false
    let phase: Phase
    var problem: String?
    @Binding var text: String
    @Binding var isShown: Bool
    @Binding var sshHost: String
    @Binding var usesSSH: Bool
    var actions = Actions()

    private var guess: DatabaseGuess? { guesses.flatMap(DatabaseWords.main) }
    private var isAsking: Bool { phase == .asking }
    private var isEmpty: Bool { text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 18) {
                    if case .connected(let link, let script) = phase {
                        DatabaseConnected(link: link, script: script, subscription: subscription)
                    } else { question }
                }.padding(.horizontal, 30).padding(.vertical, 26).frame(maxWidth: .infinity, alignment: .leading)
            }
            Rule()
            foot.padding(.horizontal, 24).padding(.vertical, 14)
        }
        .frame(width: Self.size.width, height: Self.size.height).background(Theme.window).foregroundStyle(Theme.ink)
    }

    // MARK: Asking

    @ViewBuilder private var question: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(isChange ? "Change the database" : "Connect the database").font(.screenTitle).accessibilityAddTraits(.isHeader)
            Text(verbatim: guesses.map { DatabaseWords.found($0, in: project) } ?? "Looking in the files of \(project) for its database…")
                .font(.reading).lineSpacing(2).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
        }
        stringField
        sshPart
        VStack(alignment: .leading, spacing: 9) {
            promise("eye", "The app only reads. It can't change anything in the database.")
            promise("arrow.up.right", "The rows a look-up returns go to \(subscription), like the code does. The connection string never does.")
            promise("key", "The string is kept in the Keychain of this Mac, and used only for this project.")
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).ledgerPanel()
    }

    private var stringField: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline) {
                Text("Connection string").font(.controlStrong)
                Spacer(minLength: 8)
                if guess?.kind == .sqlite {
                    Button("Choose the file…") {
                        guard let file = DatabaseFilePanel.choose() else { return }
                        text = file.path
                        isShown = true
                    }.buttonStyle(.textLink).font(.control)
                }
            }
            SecretField(label: "Connection string", prompt: "Paste it here", text: $text, isShown: $isShown,
                        onSubmit: { if isAsking && !isEmpty { actions.connect() } }, onCancel: { isAsking ? actions.close() : actions.stop() })
                .disabled(!isAsking)
            if let problem { ProblemNote(text: problem) }
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: "For example: \(DatabaseWords.example(for: guess?.kind))").textSelection(.enabled)
                Text(verbatim: DatabaseWords.otherForms(for: guess?.kind))
            }.font(.small).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            if let suggestion = guess?.suggestion, text.isEmpty, isAsking {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text("The project's files name this one, without its password:").font(.small).foregroundStyle(Theme.second)
                        Button("Start from it") { text = suggestion; isShown = true }.buttonStyle(.textLink).font(.small).fixedSize()
                    }
                    Text(verbatim: suggestion).font(.code).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }.padding(.top, 4)
            }
        }
    }

    private var sshPart: some View {
        VStack(alignment: .leading, spacing: 8) {
            FoldButton(title: "Through SSH", isOpen: $usesSSH)
            if usesSSH {
                Field(title: "SSH host", note: "A host from your own SSH set-up, by its name there. The app never asks for an SSH password, so it has to work with a key.") {
                    PromptField("SSH host", prompt: "For example: orders-server", text: $sshHost).fieldLook().onSubmit { if !isEmpty { actions.connect() } }
                }.frame(maxWidth: 420).padding(.leading, 14)
            }
        }.disabled(!isAsking)
    }

    private func promise(_ symbol: String, _ words: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Image(systemName: symbol).font(.system(size: 11)).foregroundStyle(Theme.second).frame(width: 16).accessibilityHidden(true)
            Text(verbatim: words).font(.control).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Buttons

    @ViewBuilder private var foot: some View {
        HStack(spacing: 8) {
            switch phase {
            case .asking:
                if !isChange { Button("Not for this project", action: actions.decline).buttonStyle(.normal).help("The app won't ask again. You can still connect one in project settings.") }
                Spacer()
                Button(isChange ? "Cancel" : "Not now", action: actions.close).buttonStyle(.normal).keyboardShortcut(.cancelAction)
                Button("Connect", action: actions.connect).buttonStyle(.main).keyboardShortcut(.defaultAction).disabled(isEmpty)
            case .connecting, .stopping:
                ProgressView().controlSize(.small).accessibilityHidden(true)
                Text(phase == .stopping ? "Stopping" : usesSSH ? "Connecting through SSH" : "Connecting, and checking that it can read").font(.control).foregroundStyle(Theme.second)
                Spacer()
                Button("Cancel", action: actions.stop).buttonStyle(.normal).keyboardShortcut(.cancelAction).disabled(phase == .stopping)
            case .connected:
                Spacer()
                if canLookAgain {
                    Button("Close", action: actions.close).buttonStyle(.normal).keyboardShortcut(.cancelAction)
                    Button("Investigate again with it", action: actions.lookAgain).buttonStyle(.main).keyboardShortcut(.defaultAction)
                } else { Button("Done", action: actions.close).buttonStyle(.main).keyboardShortcut(.defaultAction) }
            }
        }.frame(height: 32)
    }
}

/// What's connected, and a warning when that user could also write.
private struct DatabaseConnected: View {
    let link: DatabaseLink
    let script: String
    let subscription: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Connected", systemImage: "checkmark").font(.controlStrong).foregroundStyle(Theme.good)
            Text(verbatim: DatabaseWords.name(of: link)).font(.screenTitle).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            Text(verbatim: "\(link.kind.label)\(link.user.isEmpty ? "" : ", as \(link.user)")\(link.sshHost.map { ", through \($0)" } ?? "")")
                .font(.reading).foregroundStyle(Theme.second)
        }
        Text("From now on, requests and chats in this project look things up by themselves. The app only reads. You see every query and what it brought back, and those rows go to \(subscription), like the code does.")
            .font(.reading).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
        if link.canWrite == true {
            VStack(alignment: .leading, spacing: 10) {
                Label(DatabaseWords.writeWarning(for: link), systemImage: "exclamationmark.triangle").font(.readingStrong).fixedSize(horizontal: false, vertical: true)
                Text(DatabaseWords.writeDetail).font(.control).lineSpacing(2).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
                if !script.isEmpty {
                    Text("To make one, an administrator of the database runs this. Then connect with the new user.").font(.control).fixedSize(horizontal: false, vertical: true)
                    ReadOnlyScript(text: script)
                }
            }.waitingPanel()
        }
    }
}

/// The script that makes a user who can only read, for a person to run.
struct ReadOnlyScript: View {
    let text: String
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CodeBox(text: text, maxHeight: 170).clipShape(RoundedRectangle(cornerRadius: 6))
            CopyButton("Copy script", text: text)
        }
    }
}

@MainActor private enum DatabaseFilePanel {
    static func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.message = "Choose the project's SQLite file"
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.url : nil
    }
}
