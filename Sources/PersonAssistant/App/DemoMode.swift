import AppKit
import AssistantCore
import SwiftUI

/// `--demo <folder>` opens the app on made-up data. With `--pictures <folder>` it also takes a picture of
/// each screen in light and dark, which is how the screens are checked on a machine nobody is looking at.
@MainActor
final class DemoMode {
    let dataFolder: URL
    private let pictures: URL?
    private var ids: DemoData.Ids?

    static func fromArguments() -> DemoMode? {
        func value(_ flag: String) -> String? {
            let list = CommandLine.arguments
            return list.firstIndex(of: flag).flatMap { list.indices.contains($0 + 1) ? list[$0 + 1] : nil }
        }
        guard let folder = value("--demo") else { return nil }
        return DemoMode(dataFolder: URL(fileURLWithPath: folder, isDirectory: true),
                        pictures: value("--pictures").map { URL(fileURLWithPath: $0, isDirectory: true) })
    }
    private init(dataFolder: URL, pictures: URL?) { self.dataFolder = dataFolder; self.pictures = pictures }

    func fill(_ assistant: Assistant) {
        guard (try? assistant.store.projects().isEmpty) == true else { return }
        do { ids = try DemoData.fill(assistant) } catch { print("demo: \(error)") }
    }

    func begin(_ model: AppModel, quickPaste: QuickPasteController) {
        guard let pictures, let ids else { return }
        try? FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        let screens: [(String, Screen)] = [
            ("home", .home), ("project", .project(ids.hr)), ("questions", .request(ids.questions)), ("brief", .request(ids.brief)),
            ("report", .request(ids.report)), ("stuck", .request(ids.stuck)), ("working", .request(ids.working)),
            ("change", .request(ids.change)), ("draft", .request(ids.draft)), ("approved", .request(ids.approved)), ("permission", .request(ids.permission)),
            ("meeting-ready", .meeting(ids.ready)), ("chat-problem", .chat(ids.problem)), ("request-preparing", .request(ids.preparing)), ("chat", .chat(ids.chat)), ("chat-new", .chat(nil)), ("meetings", .meetings),
            ("meeting", .meeting(ids.meeting)), ("history", .history), ("project-settings", .projectSettings(ids.portal)), ("settings", .settings)
        ]
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard let window = NSApp.windows.first(where: { $0.title == "Person Assistant" }) else { print("demo: no window"); exit(1) }
            window.setFrame(NSRect(x: 0, y: 0, width: 1280, height: 860), display: true)
            for (look, name) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
                NSApp.appearance = NSAppearance(named: name)
                for (title, screen) in screens where look == "light" || ["home", "report", "chat", "meeting"].contains(title) {
                    model.screen = screen
                    try? await Task.sleep(for: .milliseconds(700))
                    Self.capture(window, to: pictures.appendingPathComponent("\(title)-\(look).png"))
                }
            }
            NSApp.appearance = NSAppearance(named: .aqua)
            quickPaste.show()
            try? await Task.sleep(for: .milliseconds(700))
            if let panel = quickPaste.window { Self.capture(panel, to: pictures.appendingPathComponent("quick-paste-light.png")) }
            quickPaste.hide()
            model.screen = .request(ids.change)
            try? await Task.sleep(for: .seconds(4))
            Self.capture(window, to: pictures.appendingPathComponent("change-light.png"))
            WorkDrafts.shared.request(ids.brief).isEditingBrief = true
            WorkDrafts.shared.chats[ids.chat] = "First line\nSecond line of a message that is still being written, long enough to need more than one line in the box, so that it has to grow a little."
            for (name, view, height) in [("tall-report", AnyView(RequestView(requestID: ids.report)), 3900.0), ("tall-brief-edit", AnyView(RequestView(requestID: ids.brief)), 1300),
                                         ("tall-chat", AnyView(ChatView(chatID: ids.chat)), 700), ("tall-chat-live", AnyView(ChatView(chatID: ids.live)), 700), ("tall-meeting", AnyView(MeetingView(meetingID: ids.meeting)), 1300),
                                         ("narrow-report", AnyView(RequestView(requestID: ids.report).frame(width: 668)), 2400), ("narrow-questions", AnyView(RequestView(requestID: ids.questions).frame(width: 668)), 900)] {
                let width = name.hasPrefix("narrow") ? 668.0 : 1048
                let extra = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.borderless], backing: .buffered, defer: false)
                extra.isReleasedWhenClosed = false
                extra.contentView = NSHostingView(rootView: view.frame(width: width, height: height).environment(model))
                extra.setFrame(NSRect(x: 0, y: 0, width: width, height: height), display: true)
                extra.orderFrontRegardless()
                try? await Task.sleep(for: .milliseconds(900))
                Self.capture(extra, to: pictures.appendingPathComponent("\(name).png"))
                extra.close()
            }
            for kind in 0..<4 {
                model.recorder.pretend(kind)
                let extra = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 700, height: 420), styleMask: [.borderless], backing: .buffered, defer: false)
                extra.isReleasedWhenClosed = false
                model.screen = .home
                extra.contentView = NSHostingView(rootView: HStack(alignment: .top, spacing: 30) { RecordingPanelView(); RecordingStrip().frame(width: 208) }.padding(30).frame(width: 700, height: 420, alignment: .top).background(Theme.sidebar).environment(model))
                extra.orderFrontRegardless()
                try? await Task.sleep(for: .milliseconds(500))
                Self.capture(extra, to: pictures.appendingPathComponent("panel-\(kind).png"))
                extra.close()
            }
            for (kind, title) in ["offer", "recording", "recording-silent", "recording-ended"].enumerated() {
                model.recorder.pretend(kind)
                model.screen = .meetings
                try? await Task.sleep(for: .milliseconds(500))
                Self.capture(window, to: pictures.appendingPathComponent("\(title)-light.png"))
            }
            for (title, view) in extraViews(model) {
                let extra = NSWindow(contentRect: NSRect(x: 80, y: 80, width: 880, height: 640), styleMask: [.titled], backing: .buffered, defer: false)
                extra.isReleasedWhenClosed = false
                extra.contentViewController = NSHostingController(rootView: view.environment(model))
                extra.makeKeyAndOrderFront(nil)
                try? await Task.sleep(for: .milliseconds(600))
                Self.capture(extra, to: pictures.appendingPathComponent("\(title)-light.png"))
                extra.close()
            }
            exit(0)
        }
    }

    private func extraViews(_ model: AppModel) -> [(String, AnyView)] {
        [("first-start", AnyView(FirstStartView().frame(width: 880, height: 620))),
         ("add-project", AnyView(AddProjectView().frame(width: 720, height: 560)))]
    }

    /// Asks the window server, so the picture is what a person would see.
    private static func capture(_ window: NSWindow, to file: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-o", "-l", "\(window.windowNumber)", file.path]
        try? process.run()
        process.waitUntilExit()
    }
}
