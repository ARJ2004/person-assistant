import AppKit
import AssistantCore
import Observation
import SwiftUI

/// Owns what lives as long as the app: the model, the paste window, notifications and a safe quit.
@MainActor @Observable
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var model: AppModel?
    private(set) var startProblem = ""
    @ObservationIgnored let quickPaste = QuickPasteController()
    @ObservationIgnored private let notifier = Notifier()
    @ObservationIgnored private var hotKey: HotKey?
    @ObservationIgnored private var activity: NSObjectProtocol?
    @ObservationIgnored private let demo = DemoMode.fromArguments()

    override init() {
        super.init()
        do {
            let paths = try demo.map { try AppPaths(root: $0.dataFolder) } ?? AppPaths.standard()
            try SingleInstance.claim(in: paths.root)
            let assistant = try Assistant(paths: paths)
            demo?.fill(assistant)
            model = AppModel(assistant: assistant)
        } catch { startProblem = error.localizedDescription }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let model else { return }
        quickPaste.model = model
        if let demo { return demo.begin(model, quickPaste: quickPaste) }
        notifier.start(model: model) { [weak self] in self?.showMainWindow() }
        registerHotKey()
        // Lets the Mac sleep, but keeps macOS from slowing runs down while the app is in the background.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Working on requests")
        Task {
            await model.assistant.open()
            await model.checkEngine(model.settings.engine)
            model.recorder.launch()
        }
    }

    func registerHotKey() {
        hotKey = nil
        guard let shortcut = model?.settings.shortcut else { return }
        hotKey = HotKey(shortcut) { [weak self] in self?.quickPaste.toggle() }
        if hotKey == nil { model?.problem = "\(shortcut.label) is already used by another app. Choose another shortcut in Settings." }
    }

    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        for window in NSApp.windows where window.identifier?.rawValue.contains("main") == true {
            window.makeKeyAndOrderFront(nil)
            return
        }
        MainWindowOpener.open()
    }

    // MARK: Quitting

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        if !hasVisibleWindows { showMainWindow() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, demo == nil else { return .terminateNow }
        Task {
            let count = await model.assistant.activeRuns
            let isRecording = model.recorder.isBusy
            var waits = false
            if count > 0 || isRecording {
                let alert = NSAlert()
                alert.messageText = isRecording ? "A meeting is being recorded" : count == 1 ? "One request is still running" : "\(count) requests are still running"
                alert.informativeText = isRecording ? "Quitting stops the recording and saves it up to now."
                    : "If you quit now, they stop safely and carry on the next time you open the app."
                alert.addButton(withTitle: "Quit")
                if count > 0 && !isRecording { alert.addButton(withTitle: "Quit When They Finish") }
                alert.addButton(withTitle: "Cancel")
                let answer = alert.runModal()
                let title = alert.buttons[answer.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue].title
                if title == "Cancel" { return sender.reply(toApplicationShouldTerminate: false) }
                waits = title == "Quit When They Finish"
            }
            await model.recorder.stopForQuit()
            if waits { await model.assistant.finishThenStop() } else { await model.assistant.prepareToQuit() }
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}

/// Two copies on the same data would start the same runs twice.
enum SingleInstance {
    nonisolated(unsafe) private static var handle: Int32 = -1
    static func claim(in folder: URL) throws {
        handle = Darwin.open(folder.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard handle >= 0, flock(handle, LOCK_EX | LOCK_NB) == 0 else {
            throw AssistantError("Person Assistant is already open. Look for it in the menu bar.")
        }
    }
}
