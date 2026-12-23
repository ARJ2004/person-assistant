// Stand-ins so the app builds. Each is deleted when its real file arrives.
import AppKit
import AssistantCore
import SwiftUI

// --- Owned by the "work" part ---
struct RequestView: View { let requestID: RowID; var body: some View { Text("Request") } }
struct ChatView: View { let chatID: RowID?; var body: some View { Text("Chat") } }
struct MeetingsView: View { var body: some View { Text("Meetings") } }
struct MeetingView: View { let meetingID: RowID; var body: some View { Text("Meeting") } }
/// Shown in the sidebar while something is recorded, and as the offer to record a call that was noticed.
struct RecordingStrip: View { var body: some View { EmptyView() } }
