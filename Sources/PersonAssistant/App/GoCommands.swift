import AssistantCore
import SwiftUI

/// Command-1 to 5 for the main places, in a menu so they can be found.
struct GoCommands: Commands {
    let delegate: AppDelegate

    var body: some Commands {
        SidebarCommands()
        CommandMenu("Go") {
            Group {
                Button("Home") { go(.home) }.keyboardShortcut("1")
                Button("Chat") { go(.chat(nil)) }.keyboardShortcut("2")
                Button("Meetings") { go(.meetings) }.keyboardShortcut("3")
                Button("Past Requests") { go(.history) }.keyboardShortcut("4")
                Button("Settings") { go(.settings) }.keyboardShortcut("5")
                Divider()
                Button("Add a Project…") {
                    delegate.showMainWindow()
                    delegate.model?.isAddingProject = true
                }.keyboardShortcut("n", modifiers: [.command, .shift])
            }.disabled(delegate.model?.settings.finishedFirstStart != true)
        }
    }

    private func go(_ screen: Screen) {
        delegate.model?.screen = screen
        delegate.showMainWindow()
    }
}
