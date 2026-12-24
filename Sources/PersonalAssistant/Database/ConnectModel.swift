import AssistantCore
import Foundation
import Observation

/// What the sheet for a connection string holds and does. The string is only here and in the field, never in what's kept of
/// unfinished typing.
@MainActor @Observable
final class ConnectModel {
    let ask: DatabaseAsk
    var text = ""
    var isShown = false
    var sshHost = ""
    var usesSSH = false
    private(set) var phase = ConnectDatabaseForm.Phase.asking
    private(set) var problem: String?
    @ObservationIgnored private var work: Task<Void, Never>?

    init(_ ask: DatabaseAsk) { self.ask = ask }

    func begin(_ model: AppModel) async {
        // The host isn't in the string, so a new password alone would quietly lose it.
        if ask.isChange, sshHost.isEmpty, let host = model.databaseLink(of: ask.project)?.sshHost { sshHost = host; usesSSH = true }
        await model.findDatabase(of: ask.project, again: true)
    }

    func connect(_ model: AppModel) {
        let string = text.trimmingCharacters(in: .whitespacesAndNewlines), host = sshHost.trimmingCharacters(in: .whitespaces)
        guard phase == .asking, !string.isEmpty else { return }
        phase = .connecting
        problem = nil
        let assistant = model.assistant, project = ask.project
        work = Task {
            do {
                let link = try await assistant.connectDatabase(string, sshHost: usesSSH && !host.isEmpty ? host : nil, for: project)
                text = ""
                isShown = false
                phase = .connected(link, script: DatabaseWords.needsWarning(link) ? assistant.readOnlyUserScript(for: link) : "")
                model.refresh()
            } catch {
                // Pressing Cancel isn't a fault.
                if !Task.isCancelled { problem = error.localizedDescription }
                phase = .asking
            }
        }
    }

    func stop() {
        guard phase == .connecting else { return }
        phase = .stopping
        work?.cancel()
    }

    /// The sheet is gone.
    func end() {
        work?.cancel()
        text = ""
    }
}
