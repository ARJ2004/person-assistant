// Stand-ins so the app builds. Each is deleted when its real file arrives.
import AppKit
import AssistantCore
import SwiftUI

// --- Owned by the "shell" part ---
struct RootView: View {
    @Environment(AppModel.self) var model
    var body: some View {
        HStack(spacing: 0) {
            VStack { RecordingStrip(); Spacer() }.padding(12).frame(width: 232).background(Theme.sidebar)
            switch model.screen {
            case .request(let id): RequestView(requestID: id)
            case .chat(let id): ChatView(chatID: id)
            case .meetings: MeetingsView()
            case .meeting(let id): MeetingView(meetingID: id)
            default: Text("Root").frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}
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
