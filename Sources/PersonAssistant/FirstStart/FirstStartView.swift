import AssistantCore
import SwiftUI

/// Claude or ChatGPT, whether it's ready, and the first project.
struct FirstStartView: View {
    enum Step { case choose, check, project }
    @Environment(AppModel.self) private var model
    @State private var step: Step

    init(step: Step = .choose) { _step = State(initialValue: step) }

    var body: some View {
        Group {
            switch step {
            case .choose: ChooseEngine { step = .check }
            case .check: CheckEngine(back: { step = .choose }) { if model.projects.isEmpty { step = .project } else { finish(.home) } }
            case .project:
                AddProjectForm(step: "Step 3 of 3", cancelTitle: "Skip for now", cancel: { finish(.home) }) { finish(.project($0)) }
            }
        }.background(Theme.window).foregroundStyle(Theme.ink)
    }

    private func finish(_ screen: Screen) {
        model.screen = screen
        model.update { $0.finishedFirstStart = true }
    }
}

private struct ChooseEngine: View {
    let next: () -> Void
    @Environment(AppModel.self) private var model
    @State private var engine = EngineID.claudeCode
    @State private var accepts = false
    @State private var isDiskOpen = false

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    StepHead(step: "Step 1 of 3")
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Claude or ChatGPT?").font(.startTitle).accessibilityAddTraits(.isHeader)
                        Text("Pick the subscription you already pay for. You can change this later, or set it for one project.")
                            .font(.system(size: 15)).foregroundStyle(Theme.second)
                    }
                    HStack(alignment: .top, spacing: 14) {
                        ForEach(EngineID.allCases) { choice in
                            EngineCard(engine: choice, isChosen: engine == choice) { engine = choice }
                        }
                    }.fixedSize(horizontal: false, vertical: true)
                    if engine == .codex { CodexLimits(isAccepted: $accepts) }
                    Rule()
                    VStack(alignment: .leading, spacing: 11) {
                        fact("lock", "No password, no API key.", "You sign in inside \(engine.programName) itself. This app never asks for either.")
                        fact("house", "Your history stays on this Mac.", "Only the text and files of a request, and the code it reads, go to the AI you pick.")
                        fact("slider.horizontal.3", "Check the training setting.", "Look in your \(engine.subscriptionName) account for whether your chats are used to train models.")
                        if isDiskOpen {
                            fact("externaldrive.badge.exclamationmark", "FileVault is off on this Mac.",
                                 "Anyone who gets the disk could read what's saved here. You can turn it on in System Settings, under Privacy & Security.")
                        }
                    }
                }.padding(.horizontal, 40).padding(.vertical, 26).frame(maxWidth: .infinity, alignment: .leading)
            }
            StartFoot(note: "Next: check that \(engine.programName) is ready") {
                Button("Continue", action: go).buttonStyle(.main).keyboardShortcut(.defaultAction).disabled(engine == .codex && !accepts)
            }
        }
        .onAppear { engine = model.settings.engine; accepts = model.settings.acceptedCodexLimits }
        .task { isDiskOpen = await DiskProtection.isOff() }
    }

    private func go() {
        model.update { settings in
            settings.engine = engine
            if engine == .codex { settings.acceptedCodexLimits = true }
        }
        next()
    }
    private func fact(_ symbol: String, _ title: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 11) {
            Image(systemName: symbol).font(.system(size: 13)).foregroundStyle(Theme.second).frame(width: 18).accessibilityHidden(true)
            Text("\(Text(title).fontWeight(.semibold)) \(detail)").font(.reading).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private struct EngineCard: View {
    let engine: EngineID
    let isChosen: Bool
    let choose: () -> Void

    var body: some View {
        Button(action: choose) {
            HStack(alignment: .top, spacing: 13) {
                Circle().strokeBorder(Theme.ink, lineWidth: isChosen ? 6 : 1.5).frame(width: 18, height: 18).padding(.top, 4)
                VStack(alignment: .leading, spacing: 4) {
                    Text(engine.subscriptionName).font(.system(size: 20, weight: .semibold))
                    Text("Runs through \(engine.programName) on this Mac.\(engine == .codex ? " It works with weaker limits." : "")").font(.reading)
                        .foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .multilineTextAlignment(.leading).padding(18).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .background(isChosen ? Theme.selected : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isChosen ? Theme.ink : Theme.control, lineWidth: 1))
            .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain).accessibilityAddTraits(isChosen ? .isSelected : [])
    }
}

private struct CheckEngine: View {
    let back: () -> Void
    let next: () -> Void
    @Environment(AppModel.self) private var model

    var body: some View {
        let engine = model.settings.engine, isReady = model.probes[engine]?.isReady == true
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    StepHead(step: "Step 2 of 3")
                    VStack(alignment: .leading, spacing: 7) {
                        Text("Is \(engine.programName) ready?").font(.startTitle).accessibilityAddTraits(.isHeader)
                        Text(isReady ? "Everything is ready." : model.probes[engine] == nil ? "Looking on this Mac." : "One step is left before the app can work.")
                            .font(.system(size: 15)).foregroundStyle(Theme.second)
                    }
                    EngineChecks(engine: engine)
                }.padding(.horizontal, 40).padding(.vertical, 26).frame(maxWidth: .infinity, alignment: .leading)
            }
            StartFoot(note: isReady ? "Next: add a project" : "You can go on now. Requests wait until \(engine.programName) is ready.") {
                Button("Back", action: back).buttonStyle(.normal)
                Button(isReady ? "Continue" : "Continue anyway", action: next)
                    .buttonStyle(AppButtonStyle(kind: isReady ? .main : .normal)).keyboardShortcut(isReady ? .defaultAction : nil)
            }
        }
    }
}

enum DiskProtection {
    /// Asks macOS whether FileVault is off. False when it can't tell.
    static func isOff() async -> Bool {
        guard let result = try? await Command.run("/usr/bin/fdesetup", ["status"], timeout: 5) else { return false }
        return result.output.contains("FileVault is Off")
    }
}
