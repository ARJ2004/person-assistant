import AppKit
import AssistantCore
import DatabaseKit
import Observation
import SwiftUI

/// Owns what lives as long as the app: the model, the paste window, notifications and a safe quit.
@MainActor @Observable
final class AppDelegate: NSObject, NSApplicationDelegate {
    private(set) var model: AppModel?
    private(set) var startProblem = ""
    /// The user chose to quit once the running work is done.
    private(set) var isFinishing = false
    @ObservationIgnored private var isReadyToQuit = false
    @ObservationIgnored private var isQuitting = false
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
            let assistant = try Assistant(paths: paths, databases: DatabaseReader(),
                                          secrets: demo == nil ? KeychainSecrets() : MemorySecrets())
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
        WorkDrafts.shared.load(from: model.assistant)
        // Takes out what belonged to something deleted since.
        WorkDrafts.shared.save(for: model.assistant)
        Task {
            await model.assistant.open()
            await model.checkEngine(model.settings.engine)
            model.recorder.launch()
        }
    }

    func applicationDidBecomeActive(_ notification: Notification) { if demo == nil { model?.lookAtEnginesAgain() } }
    func applicationDidResignActive(_ notification: Notification) { saveTyping() }

    /// Everything typed and not sent yet, so a quit or a crash costs nothing.
    private func saveTyping() {
        guard let model, demo == nil else { return }
        DraftEditor.saveAll()
        WorkDrafts.shared.save(for: model.assistant)
    }

    /// False when another app already owns the shortcut.
    @discardableResult
    func registerHotKey() -> Bool {
        hotKey = nil
        guard let shortcut = model?.settings.shortcut else { return false }
        hotKey = HotKey(shortcut) { [weak self] in self?.quickPaste.toggle() }
        if hotKey == nil { model?.problem = "\(shortcut.label) is already used by another app. Choose another shortcut in Settings." }
        return hotKey != nil
    }

    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        guard let window = mainWindow else { return MainWindowOpener.open() }
        if window.isMiniaturized { window.deminiaturize(nil) }
        window.makeKeyAndOrderFront(nil)
    }
    private var mainWindow: NSWindow? { NSApp.windows.first { $0.identifier?.rawValue.contains("main") == true } }

    // MARK: Quitting

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // The paste window and the menu bar window count as visible, but a click on the Dock icon asks for this one.
        if mainWindow?.isVisible != true { showMainWindow() }
        return true
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, demo == nil, !isReadyToQuit else { return .terminateNow }
        saveTyping()
        Task {
            let count = await model.assistant.activeRuns
            let isRecording = model.recorder.isBusy
            if count > 0 || isRecording {
                let alert = NSAlert()
                alert.messageText = isRecording ? "A meeting is being recorded" : "The app is still working on \(count == 1 ? "one thing" : "\(count) things")"
                alert.informativeText = isRecording ? "Quitting stops the recording and saves it up to now."
                    : "If you quit now, it stops safely and carries on the next time you open the app."
                alert.addButton(withTitle: "Quit")
                if count > 0 && !isRecording && !isFinishing { alert.addButton(withTitle: "Quit When It's Done") }
                alert.addButton(withTitle: "Cancel")
                let answer = alert.runModal()
                let title = alert.buttons[answer.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue].title
                if title == "Cancel" { return sender.reply(toApplicationShouldTerminate: false) }
                if title == "Quit When It's Done" {
                    // Answered with no for now. While macOS waits for a late yes, every window of the app is frozen.
                    sender.reply(toApplicationShouldTerminate: false)
                    return await quitWhenDone(model)
                }
            }
            isQuitting = true
            await model.recorder.stopForQuit()
            await model.settingsSaved()
            await model.assistant.prepareToQuit()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    private func quitWhenDone(_ model: AppModel) async {
        isFinishing = true
        await model.assistant.finishThenStop()
        // A recording started in the meantime is the user's to stop.
        while model.recorder.isBusy { try? await Task.sleep(for: .seconds(1)) }
        // The user may have pressed Quit now in the meantime.
        guard !isQuitting else { return }
        saveTyping()
        await model.recorder.stopForQuit()
        await model.settingsSaved()
        isReadyToQuit = true
        NSApp.terminate(nil)
    }
}

/// Two copies on the same data would start the same runs twice.
enum SingleInstance {
    nonisolated(unsafe) private static var handle: Int32 = -1
    static func claim(in folder: URL) throws {
        handle = Darwin.open(folder.appendingPathComponent("lock").path, O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
        guard handle >= 0, flock(handle, LOCK_EX | LOCK_NB) == 0 else {
            throw AssistantError("Personal Assistant is already open. Look for it in the menu bar.")
        }
    }
}
