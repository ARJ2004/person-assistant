import AppKit
import AssistantCore
import SwiftUI

@main
struct PersonAssistantApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Person Assistant", id: "main") {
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
            }
            GoCommands(delegate: delegate)
        }

        MenuBarExtra {
            if let model = delegate.model { MenuBarContent(delegate: delegate).environment(model) }
        } label: { MenuBarLabel(count: delegate.model?.attention.count ?? 0, isRecording: delegate.model?.recorder.isBusy ?? false) }
            .menuBarExtraStyle(.window)
    }
}

struct StartProblem: View {
    let text: String
    var body: some View {
        VStack(spacing: 12) {
            Text("Person Assistant couldn't open its data").font(.screenTitle)
            Text(text).font(.reading).foregroundStyle(Theme.second).multilineTextAlignment(.center).textSelection(.enabled)
            Button("Show the data folder") {
                if let paths = try? AppPaths.standard() { NSWorkspace.shared.activateFileViewerSelecting([paths.root]) }
            }.buttonStyle(.normal)
        }.padding(40).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.window)
    }
}
