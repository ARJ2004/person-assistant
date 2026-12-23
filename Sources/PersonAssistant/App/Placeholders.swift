// Stand-ins so the app builds. Each is deleted when its real file arrives.
import AppKit
import AssistantCore
import SwiftUI

// --- Owned by the "shell" part ---
struct RootView: View { @Environment(AppModel.self) var model; var body: some View { Text("Root") } }
struct MenuBarContent: View { let delegate: AppDelegate; var body: some View { Text("Menu") } }
struct MenuBarLabel: View { let count: Int; var body: some View { Text("\(count)") } }
struct FirstStartView: View { var body: some View { Text("First start") } }
struct AddProjectView: View { var body: some View { Text("Add project") } }
struct ProjectSettingsView: View { let projectID: RowID; var body: some View { Text("Project settings") } }
@MainActor final class QuickPasteController {
    weak var model: AppModel?
    var window: NSWindow?
    func show() {}
    func hide() {}
    func toggle() {}
}
@MainActor final class Notifier { func start(model: AppModel, show: @escaping () -> Void) {} }
@MainActor final class HotKey { init?(_ shortcut: Shortcut, action: @escaping @MainActor () -> Void) { return nil } }

// --- Owned by the "work" part ---
struct RequestView: View { let requestID: RowID; var body: some View { Text("Request") } }
struct ChatView: View { let chatID: RowID?; var body: some View { Text("Chat") } }
struct MeetingsView: View { var body: some View { Text("Meetings") } }
struct MeetingView: View { let meetingID: RowID; var body: some View { Text("Meeting") } }
/// Shown in the sidebar while something is recorded, and as the offer to record a call that was noticed.
struct RecordingStrip: View { var body: some View { EmptyView() } }
