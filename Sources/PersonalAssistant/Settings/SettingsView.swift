import AppKit
import AssistantCore
import ServiceManagement
import SwiftUI

struct SettingsView: View {
    @Environment(AppModel.self) private var model
    @Environment(AppDelegate.self) private var delegate: AppDelegate?
    @State private var archived: [Project] = []

    var body: some View {
        ScreenScroll(maxWidth: 1000) {
            VStack(alignment: .leading, spacing: 0) {
                Text("Settings").font(.screenTitle).accessibilityAddTraits(.isHeader).padding(.bottom, 20)
                subscription
                SettingsSection(title: "New request shortcut", note: "Works from any app.") {
                    ShortcutField(shortcut: model.settings.shortcut) { new in
                        let old = model.settings.shortcut
                        model.update { $0.shortcut = new }
                        // One that another app owns would leave the user with none at all.
                        if let delegate, !delegate.registerHotKey() {
                            model.update { $0.shortcut = old }
                            delegate.registerHotKey()
                            model.problem = "\(new.label) is already used by another app, so the shortcut is still \(old.label)."
                        }
                    }
                }
                requests
                notifications
                MeetingSettings()
                files
                programs
                if !archived.isEmpty { archive }
                about
            }
        }
        .onChange(of: model.revision, initial: true) { archived = (try? model.store.projects(archived: true)) ?? [] }
    }

    private var subscription: some View {
        SettingsSection(title: "Subscription", note: "Used by every project unless you change it there.") {
            EnginePicker(engine: model.settings.engine) { engine in
                guard let engine else { return }
                model.update { $0.engine = engine }
                Task { await model.checkEngine(engine) }
            }
            EngineChecks(engine: model.settings.engine).id(model.settings.engine)
            HStack(spacing: 10) {
                if model.probes[model.settings.engine]?.isReady == true {
                    let isChecking = model.checking.contains(model.settings.engine)
                    Button(isChecking ? "Checking…" : "Check again") { Task { await model.retryEngine(model.settings.engine) } }.buttonStyle(.small).disabled(isChecking)
                }
                Text("The app never sees your password. You sign in to \(model.settings.engine.programName) yourself.")
                    .font(.control).foregroundStyle(Theme.second)
            }
            if model.settings.engine == .codex || model.settings.acceptedCodexLimits {
                VStack(alignment: .leading, spacing: 3) {
                    Text("What you accepted for ChatGPT").font(.smallStrong)
                    Text(CodexEngine.limits).font(.small).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    @ViewBuilder private var requests: some View {
        SettingsSection(title: "Running requests", note: "More at once uses your plan faster.") {
            Field(title: "Requests working at once") {
                Picker("Requests working at once", selection: binding(\.runsAtOnce)) {
                    ForEach(1...6, id: \.self) { Text("\($0)").tag($0) }
                }.labelsHidden().fixedSize()
            }
        }
        SettingsSection(title: "Code links", note: "A project can use a different editor.") {
            Field(title: "Open code links in") {
                Picker("Open code links in", selection: binding(\.editor)) {
                    ForEach(CodeEditor.allCases) { Text($0.label).tag($0) }
                }.labelsHidden().fixedSize()
            }
        }
    }

    private var notifications: some View {
        SettingsSection(title: "Notifications", note: "The menu bar always shows how many wait on you.") {
            CheckRow(title: "Notify me when something blocks work",
                     note: "A question, a brief to check, a permission, or something stuck. A finished report only adds to the count.",
                     isOn: binding(\.notifies))
            LoginSwitch()
        }
    }

    private var files: some View {
        SettingsSection(title: "Saved run files", note: "Requests and reports stay until you delete them.") {
            Field(title: "Delete run files after a request is closed") {
                Picker("Delete run files after a request is closed", selection: binding(\.keepsRunFilesDays)) {
                    ForEach(dayChoices, id: \.self) { Text($0 == 0 ? "Never" : "After \($0) days").tag($0) }
                }.labelsHidden().fixedSize()
            }
            Text("These are the working files of each run. They can hold parts of your code.").font(.control).foregroundStyle(Theme.second)
            Button("Show the data folder") { NSWorkspace.shared.activateFileViewerSelecting([model.assistant.paths.root]) }.buttonStyle(.small)
        }
    }
    private var dayChoices: [Int] {
        let usual = [7, 30, 90, 0]
        return usual.contains(model.settings.keepsRunFilesDays) ? usual : [model.settings.keepsRunFilesDays] + usual
    }

    private var programs: some View {
        SettingsSection(title: "Programs", note: "The app finds these by itself. Choose one only when it can't.") {
            ForEach(EngineID.allCases) { engine in
                PathRow(title: engine.programName, path: model.settings.programPaths[engine], usual: found(engine), choose: {
                    guard let url = FilePanels.program(message: "Choose the \(engine == .claudeCode ? "claude" : "codex") program") else { return }
                    set(engine, url.path)
                }, clear: { set(engine, nil) })
            }
            PathRow(title: "Claude Code's settings folder", path: model.settings.claudeConfigFolder, usual: "~/.claude", choose: {
                guard let url = FilePanels.folders(message: "Choose the folder that holds Claude Code's settings", several: false).first else { return }
                model.update { $0.claudeConfigFolder = url.path }
            }, clear: { model.update { $0.claudeConfigFolder = nil } })
        }
    }
    private func found(_ engine: EngineID) -> String {
        model.probes[engine]?.program.map { ($0.path as NSString).abbreviatingWithTildeInPath } ?? "Found when it's needed"
    }
    private func set(_ engine: EngineID, _ path: String?) {
        model.update { $0.programPaths[engine] = path }
        Task { await model.checkEngine(engine) }
    }

    private var archive: some View {
        SettingsSection(title: "Archived projects", note: "Hidden from the sidebar. Everything in them is kept.") {
            VStack(spacing: 0) {
                ForEach(Array(archived.enumerated()), id: \.element.id) { index, project in
                    if index > 0 { Rule() }
                    HStack(spacing: 8) {
                        Text(project.name).font(.readingStrong)
                        Spacer()
                        Button("Settings") { model.screen = .projectSettings(project.id) }.buttonStyle(.quiet)
                            .accessibilityLabel("Settings of \(project.name)")
                        Button("Bring it back") { model.perform { try model.assistant.setArchived(false, project.id) } }.buttonStyle(.small)
                            .accessibilityLabel("Bring back \(project.name)")
                    }.padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 7)
                }
            }.ledgerPanel()
        }
    }

    private var about: some View {
        SettingsSection(title: "About") {
            Text("Personal Assistant \(AppVersion.words)").font(.reading).textSelection(.enabled)
            Text("Everything stays on this Mac, except what goes to the AI you picked. The app collects no usage data.")
                .font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func binding<Value>(_ path: WritableKeyPath<AppSettings, Value>) -> Binding<Value> {
        Binding(get: { model.settings[keyPath: path] }, set: { new in model.update { $0[keyPath: path] = new } })
    }
}

enum AppVersion {
    static var words: String {
        let info = Bundle.main.infoDictionary
        guard let version = info?["CFBundleShortVersionString"] as? String else { return "built from source" }
        return "\(version) (\(info?["CFBundleVersion"] as? String ?? "0"))"
    }
}

/// A path the app finds by itself, or the one the user chose.
private struct PathRow: View {
    let title: String
    let path: String?
    let usual: String
    let choose: () -> Void
    let clear: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.controlStrong)
                Text(path.map { ($0 as NSString).abbreviatingWithTildeInPath } ?? usual).font(path != nil || usual.contains("/") ? .code : .small).foregroundStyle(Theme.second)
                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if let path, !FileManager.default.fileExists(atPath: path) {
                    Text("Nothing is there any more").font(.small).foregroundStyle(Theme.risk)
                }
            }
            Spacer(minLength: 8)
            if path != nil { Button("Find it by itself", action: clear).buttonStyle(.quiet) }
            Button("Choose…", action: choose).buttonStyle(.small).accessibilityLabel("Choose \(title)")
        }
    }
}

/// Opening at login is kept by macOS, so its own answer is shown, not a copy of it.
private struct LoginSwitch: View {
    @Environment(AppModel.self) private var model
    @State private var status = SMAppService.Status.notRegistered

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            CheckRow(title: "Open Personal Assistant when I log in", note: "It then waits in the menu bar.",
                     isOn: Binding(get: { status == .enabled || status == .requiresApproval }, set: set))
            if status == .requiresApproval {
                HStack(spacing: 8) {
                    Text("macOS wants you to allow this in System Settings.").font(.control).foregroundStyle(Theme.second)
                    Button("Open System Settings") { SMAppService.openSystemSettingsLoginItems() }.buttonStyle(.small)
                }.padding(.leading, 22)
            }
        }
        .onAppear(perform: look)
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in look() }
    }
    private func look() { status = SMAppService.mainApp.status }
    private func set(_ isOn: Bool) {
        do { if isOn { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } } catch {
            model.problem = "macOS didn't accept that. Move the app to the Applications folder and try again. \(error.localizedDescription)"
        }
        look()
    }
}
