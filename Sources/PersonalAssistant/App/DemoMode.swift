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
    private var rare: DemoData.RareIds?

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
        if let rehearsal = Rehearsal.fromArguments() { return rehearsal.begin(model) }
        guard let pictures, let ids else { return }
        try? FileManager.default.createDirectory(at: pictures, withIntermediateDirectories: true)
        let rare = try? DemoData.addRareStates(to: model.assistant, ids)
        self.rare = rare
        model.refresh()
        let rareScreens: [(String, Screen)] = rare.map { [
            ("draft", .request($0.draft)), ("approved", .request($0.approved)), ("permission", .request($0.permission)),
            ("transcript", .meeting($0.transcript)), ("chat-problem", .chat($0.problemChat)), ("chat-live", .chat($0.liveChat))
        ] } ?? []
        let screens: [(String, Screen)] = [
            ("home", .home), ("project", .project(ids.hr)), ("questions", .request(ids.questions)), ("brief", .request(ids.brief)),
            ("report", .request(ids.report)), ("stuck", .request(ids.stuck)), ("working", .request(ids.working)),
            ("change", .request(ids.change)), ("chat", .chat(ids.chat)), ("chat-new", .chat(nil)), ("meetings", .meetings),
            ("meeting", .meeting(ids.meeting)), ("history", .history), ("project-settings", .projectSettings(ids.portal)), ("settings", .settings)
        ] + rareScreens
        model.pretend(ShellPictures.ready, for: .claudeCode)
        Task {
            try? await Task.sleep(for: .seconds(1.5))
            guard let window = NSApp.windows.first(where: { $0.title == "Personal Assistant" }) else { print("demo: no window"); exit(1) }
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
            await takeNarrow(window, model, screens, ids, to: pictures)
            quickPaste.show(draft: ShellPictures.draft(model))
            try? await Task.sleep(for: .milliseconds(700))
            if let panel = quickPaste.window { Self.capture(panel, to: pictures.appendingPathComponent("quick-paste-light.png")) }
            quickPaste.hide()
            for (title, view, height) in [("tall-report", AnyView(RequestView(requestID: ids.report)), 4300.0), ("tall-report-dark", AnyView(RequestView(requestID: ids.report)), 4300),
                                          ("tall-meeting", AnyView(MeetingView(meetingID: ids.meeting)), 1300), ("tall-change", AnyView(RequestView(requestID: ids.change)), 1500)] {
                let frame = NSRect(x: 0, y: 0, width: 1048, height: height)
                let tall = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
                tall.isReleasedWhenClosed = false
                if title.hasSuffix("-dark") { tall.appearance = NSAppearance(named: .darkAqua) }
                tall.contentView = NSHostingView(rootView: view.frame(width: 1048, height: height).environment(model))
                tall.setFrame(frame, display: true)
                tall.orderFrontRegardless()
                try? await Task.sleep(for: .milliseconds(900))
                Self.capture(tall, to: pictures.appendingPathComponent("\(title).png"))
                tall.close()
            }
            for kind in RecorderModel.Pretend.allCases {
                model.recorder.pretend(kind)
                model.screen = .meetings
                try? await Task.sleep(for: .milliseconds(500))
                Self.capture(window, to: pictures.appendingPathComponent("recording-\(kind).png"))
            }
            model.pretend(.missing, for: .claudeCode)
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

    /// The smallest window, with Claude Code signed out, long titles and Hindi.
    private func takeNarrow(_ window: NSWindow, _ model: AppModel, _ screens: [(String, Screen)], _ ids: DemoData.Ids, to pictures: URL) async {
        let usual = window.frame
        window.setFrame(NSRect(x: 0, y: 0, width: 900, height: 640), display: true)
        let wanted = ["home", "questions", "brief", "report", "change", "stuck", "chat", "history", "project-settings"]
        for (title, screen) in screens where wanted.contains(title) {
            model.screen = screen
            try? await Task.sleep(for: .milliseconds(600))
            Self.capture(window, to: pictures.appendingPathComponent("narrow-\(title).png"))
        }
        model.askingDatabase = DatabaseAsk(project: ids.hr)
        try? await Task.sleep(for: .milliseconds(900))
        if let sheet = window.attachedSheet { Self.capture(sheet, to: pictures.appendingPathComponent("narrow-database-sheet.png")) } else { print("demo: no sheet") }
        model.askingDatabase = nil
        try? await Task.sleep(for: .milliseconds(500))
        model.pretend(ShellPictures.signedOut, for: .claudeCode)
        for (title, screen) in ShellPictures.longWords(model, project: ids.portal) + [("long-home", .home), ("signed-out-new-chat", .chat(nil))] {
            model.screen = screen
            try? await Task.sleep(for: .milliseconds(600))
            Self.capture(window, to: pictures.appendingPathComponent("narrow-\(title).png"))
        }
        NSApp.appearance = NSAppearance(named: .darkAqua)
        model.screen = .home
        try? await Task.sleep(for: .milliseconds(600))
        Self.capture(window, to: pictures.appendingPathComponent("narrow-signed-out-dark.png"))
        NSApp.appearance = NSAppearance(named: .aqua)
        window.setFrame(usual, display: true)
        model.pretend(ShellPictures.ready, for: .claudeCode)
    }

    private func extraViews(_ model: AppModel) -> [(String, AnyView)] {
        [("first-start", AnyView(FirstStartView().frame(width: 880, height: 620))),
         ("add-project", AnyView(AddProjectView().frame(width: 720, height: 560)))] + (ids.map { DatabasePictures.views(model, $0) } ?? [])
            + (ids.flatMap { ids in rare.map { MeetingPictures.views(model, ids, $0) } } ?? []) + ShellPictures.views(model)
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
