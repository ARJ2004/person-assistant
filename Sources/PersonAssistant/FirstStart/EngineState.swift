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

/// What keeps Claude Code or Codex from working, and what to do about it.
struct EngineTrouble: Equatable {
    let engine: EngineID
    let failure: RunFailure

    init(engine: EngineID, failure: RunFailure) { self.engine = engine; self.failure = failure }
    init?(_ item: AttentionItem) {
        guard item.dedupeKey.hasPrefix("engine:"), let problem = try? JSON.decode(EngineProblem.self, from: item.payload) else { return nil }
        self.init(engine: problem.engine, failure: problem.failure)
    }

    var need: String { Wording.engineProblem(failure, engine: engine).need }
    var why: String { Wording.engineProblem(failure, engine: engine).why }
    /// A command for Terminal, when that's the fix.
    var command: String? { Wording.engineProblem(failure, engine: engine).action }
    /// A plan limit. Work goes on without the user.
    var endsByItself: Bool { if case .planLimit = failure { true } else { false } }

    /// What to do, short enough for the sidebar.
    var short: String {
        switch failure {
        case .notInstalled: "Install \(engine.programName)"
        case .tooOld: "Update \(engine.programName)"
        case .signedOut: "Sign in to \(engine.programName)"
        case .notSubscription: "Sign in with your \(engine.subscriptionName) plan"
        case .planLimit: "\(engine.subscriptionName) plan limit reached"
        default: "Check \(engine.programName)"
        }
    }
}

/// The steps that get Claude Code or Codex going again.
struct EngineFix: View {
    let trouble: EngineTrouble
    var isMain = false
    @Environment(AppModel.self) private var model
    /// Set by Try again, so a look that finds the same thing says so.
    @State private var hasTried = false

    var body: some View {
        let isChecking = model.checking.contains(trouble.engine)
        VStack(alignment: .leading, spacing: 10) {
            if let command = trouble.command { TerminalCommand(command: command) }
            WrappingRow {
                if let command = trouble.command {
                    Button("Copy and open Terminal") { openTerminal(with: command) }.buttonStyle(AppButtonStyle(kind: isMain ? .main : .normal))
                }
                Button(isChecking ? "Checking…" : "Try again") {
                    Task {
                        hasTried = false
                        await model.retryEngine(trouble.engine)
                        hasTried = true
                    }
                }.buttonStyle(AppButtonStyle(kind: isMain && trouble.command == nil ? .main : .normal)).disabled(isChecking)
                if case .notInstalled = trouble.failure { Button("It's installed somewhere else…", action: chooseProgram).buttonStyle(.quiet) }
            }
            if trouble.command != nil {
                Text("Paste it there with ⌘V, press Return and follow what it says. The app looks again when you come back.")
                    .font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            }
            if hasTried && !isChecking { ProblemNote(text: "Nothing has changed yet. \(trouble.need).") }
        }
        .onChange(of: trouble) { hasTried = false }
    }

    private func chooseProgram() {
        guard let url = FilePanels.program(message: "Choose the \(trouble.engine == .claudeCode ? "claude" : "codex") program") else { return }
        model.update { $0.programPaths[trouble.engine] = url.path }
        Task { await model.retryEngine(trouble.engine) }
    }
}

/// In place of a spinner that would never end: why work waits, and how to get it going.
struct EngineNotice: View {
    let trouble: EngineTrouble
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if !trouble.endsByItself { WaitingTag(title: "Needs you") }
            Text(trouble.need).font(.readingStrong)
            Text(trouble.why).font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            EngineFix(trouble: trouble).padding(.top, 5)
        }
        .foregroundStyle(Theme.ink).padding(14).frame(maxWidth: .infinity, alignment: .leading)
        .background(trouble.endsByItself ? Theme.panel : Theme.markerSoft, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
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

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if let probe = model.probes[engine] { rows(probe) } else {
                CheckLine(kind: .busy, title: "Looking for \(engine.programName)", detail: "This takes a few seconds.")
            }
        }
        .ledgerPanel()
        // The app looks again by itself each time the user comes back to it.
        .task(id: engine) { if model.probes[engine] == nil { await model.retryEngine(engine) } }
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
        let trouble = EngineTrouble(engine: engine, failure: failure)
        return CheckLine(kind: .needsYou, title: trouble.need, detail: trouble.why) { EngineFix(trouble: trouble, isMain: true) }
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
}

struct CheckLine<Actions: View>: View {
    enum Kind { case good, needsYou, busy }
    let kind: Kind
    let title: String
    let detail: String
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            if kind != .needsYou {
                Group {
                    if kind == .good { Image(systemName: "checkmark.circle").foregroundStyle(Theme.good) } else { ProgressView().controlSize(.small) }
                }.font(.system(size: 18)).frame(width: 20, height: 22).accessibilityHidden(true)
            }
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
