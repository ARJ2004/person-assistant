import AssistantCore
import SwiftUI

extension EngineProbe {
    /// What stops the app from using the program. Nil when it's ready.
    var failure: RunFailure? {
        if program == nil { return .notInstalled }
        if fit == .tooOld { return .tooOld(version ?? "") }
        switch signIn {
        case .subscription: return nil
        case .signedOut: return .signedOut
        case .notSubscription(let method): return .notSubscription(method)
        case .unknown(let reason): return .cantConfirmSignIn(reason)
        }
    }
}

/// Reading and accepting what Codex can't be held to. Nothing runs through it before that (ENG-8).
struct CodexLimits: View {
    @Binding var isAccepted: Bool
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            WaitingTag(title: "Please read")
            Text(CodexEngine.limits).font(.reading).fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Toggle("I've read this and want to use it anyway", isOn: $isAccepted).toggleStyle(.checkbox).font(.reading)
        }.waitingPanel()
    }
}

/// A menu for the subscription. Choosing ChatGPT asks for the limits first, and changes nothing until they're accepted.
struct EnginePicker: View {
    /// What nil stands for, when the choice can follow the app's own setting.
    var followsTitle: String?
    let engine: EngineID?
    let choose: (EngineID?) -> Void
    @Environment(AppModel.self) private var model
    @State private var isAsking = false

    var body: some View {
        Picker("Run with", selection: Binding(get: { engine }, set: pick)) {
            if let followsTitle { Text(followsTitle).tag(EngineID?.none) }
            ForEach(EngineID.allCases) { Text("\($0.subscriptionName), through \($0.programName)").tag(Optional($0)) }
        }
        .labelsHidden().fixedSize()
        .alert("ChatGPT works with weaker limits", isPresented: $isAsking) {
            Button("Accept and Use ChatGPT") {
                model.update { $0.acceptedCodexLimits = true }
                choose(.codex)
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text(CodexEngine.limits) }
    }
    private func pick(_ next: EngineID?) {
        if next == .codex && !model.settings.acceptedCodexLimits { isAsking = true } else { choose(next) }
    }
}

/// Is the program there, is it signed in, and what to do when it isn't. The sign-in happens in that program, never here.
struct EngineChecks: View {
    let engine: EngineID
    @Environment(AppModel.self) private var model
    @State private var isChecking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let probe = model.probes[engine] { rows(probe) } else {
                CheckLine(kind: .busy, title: "Looking for \(engine.programName)", detail: "This takes a few seconds.")
            }
        }
        .ledgerPanel()
        .task(id: engine) { if model.probes[engine] == nil { await check() } }
        // Coming back from Terminal, the user expects to see the change.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if model.probes[engine]?.isReady != true { Task { await check() } }
        }
    }

    @ViewBuilder private func rows(_ probe: EngineProbe) -> some View {
        let failure = probe.failure
        if probe.program == nil {
            fix(.notInstalled)
        } else if probe.fit == .tooOld {
            fix(.tooOld(probe.version ?? ""))
        } else {
            CheckLine(kind: .good, title: "\(engine.programName) is installed", detail: version(probe))
            Rule()
            if let failure { fix(failure) } else {
                CheckLine(kind: .good, title: "It's signed in with your \(engine.subscriptionName) plan", detail: signIn(probe))
                Rule()
                CheckLine(kind: .good, title: "No API key will be used",
                          detail: "If one is set on this Mac, the app leaves it out of every run, so usage stays on your subscription.")
            }
        }
    }

    private func fix(_ failure: RunFailure) -> some View {
        let words = Wording.engineProblem(failure, engine: engine)
        return CheckLine(kind: .needsYou, title: words.need, detail: words.why) {
            if let command = words.action { TerminalCommand(command: command) }
            HStack(spacing: 8) {
                Button(isChecking ? "Checking…" : "Try again") { Task { await check() } }.buttonStyle(.normal).disabled(isChecking)
                if words.action != nil { Button("Open Terminal", action: openTerminal).buttonStyle(.normal) }
                if case .notInstalled = failure { Button("Choose it by hand", action: chooseProgram).buttonStyle(.quiet) }
            }
        }
    }

    private func version(_ probe: EngineProbe) -> String {
        guard let version = probe.version else { return probe.program?.path ?? "" }
        return probe.fit == .newer ? "Version \(version). It's newer than the ones the app was tested with, and will most likely work."
            : "Version \(version). It works with this app."
    }
    private func signIn(_ probe: EngineProbe) -> String {
        guard case .subscription(let expires) = probe.signIn, let expires else { return "The app can't see your password and never asks for it." }
        return "The sign-in lasts until \(expires.formatted(date: .long, time: .omitted))."
    }

    private func check() async {
        guard !isChecking else { return }
        isChecking = true
        defer { isChecking = false }
        await model.checkEngine(engine)
        if model.probes[engine]?.isReady == true { await model.assistant.tryAgain(engine) }
    }
    private func chooseProgram() {
        guard let url = FilePanels.program(message: "Choose the \(engine == .claudeCode ? "claude" : "codex") program") else { return }
        model.update { $0.programPaths[engine] = url.path }
        Task { await check() }
    }
}

struct CheckLine<Actions: View>: View {
    enum Kind { case good, needsYou, busy }
    let kind: Kind
    let title: String
    let detail: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Group {
                switch kind {
                case .good: Image(systemName: "checkmark.circle").foregroundStyle(Theme.good)
                case .needsYou: Image(systemName: "questionmark.circle").foregroundStyle(Theme.ink)
                case .busy: ProgressView().controlSize(.small)
                }
            }.font(.system(size: 18)).frame(width: 20, height: 22)
            VStack(alignment: .leading, spacing: 5) {
                if kind == .needsYou { WaitingTag(title: "Needs you") }
                Text(title).font(.section)
                if !detail.isEmpty {
                    Text(detail).font(.reading).foregroundStyle(kind == .needsYou ? Theme.ink : Theme.second).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                VStack(alignment: .leading, spacing: 10) { actions }.padding(.top, kind == .needsYou ? 6 : 0)
            }
        }
        .padding(.horizontal, 18).padding(.vertical, 15).frame(maxWidth: .infinity, alignment: .leading)
        .background(kind == .needsYou ? Theme.markerSoft : .clear)
        .accessibilityElement(children: .contain)
    }
}
extension CheckLine where Actions == EmptyView {
    init(kind: Kind, title: String, detail: String) { self.init(kind: kind, title: title, detail: detail) { EmptyView() } }
}
