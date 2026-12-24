import AppKit
import AssistantCore
import SwiftUI

@main
struct PersonalAssistantApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Personal Assistant", id: "main") {
            Group {
                if let model = delegate.model { RootView().environment(model).environment(delegate)
                    .environment(\.openDraftInPasteWindow) { delegate.quickPaste.show(draft: $0) } } else { StartProblem(text: delegate.startProblem) }
            }
            .frame(minWidth: 900, minHeight: 600)
        }
        .defaultSize(width: 1280, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Request") { delegate.quickPaste.show() }.keyboardShortcut("n")
            }
            CommandGroup(replacing: .appSettings) {
                Button("Settings…") { delegate.model?.screen = .settings; delegate.showMainWindow() }.keyboardShortcut(",")
                    .disabled(delegate.model?.settings.finishedFirstStart != true)
            }
            GoCommands(delegate: delegate)
        }

        MenuBarExtra {
            if let model = delegate.model { MenuBarContent(delegate: delegate).environment(model) } else {
                Button("Quit Personal Assistant") { NSApp.terminate(nil) }.buttonStyle(.normal).padding(16)
            }
        } label: { MenuBarLabel(count: delegate.model?.attention.count ?? 0, isRecording: delegate.model?.recorder.isBusy ?? false) }
            .menuBarExtraStyle(.window)
    }
}

struct StartProblem: View {
    let text: String
    var body: some View {
        VStack(spacing: 12) {
            Text("Personal Assistant couldn't start").font(.screenTitle)
            Text(text).font(.reading).foregroundStyle(Theme.second).multilineTextAlignment(.center).textSelection(.enabled)
            HStack(spacing: 8) {
                Button("Show the data folder") {
                    if let paths = try? AppPaths.standard() { NSWorkspace.shared.activateFileViewerSelecting([paths.root]) }
                }.buttonStyle(.normal)
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.main).keyboardShortcut(.defaultAction)
            }
        }.padding(40).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.window)
    }
}
