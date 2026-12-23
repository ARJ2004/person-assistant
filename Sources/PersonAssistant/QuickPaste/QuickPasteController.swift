import AppKit
import AssistantCore
import SwiftUI

/// The paste window. It floats over every app, takes the keyboard without bringing this app forward, and gives it back when it closes.
@MainActor
final class QuickPasteController: NSObject, NSWindowDelegate {
    weak var model: AppModel? { didSet { prepare() } }
    private(set) var window: NSWindow?
    private var editor: DraftEditor?
    private static let draftKey = "quickPasteDraft"

    /// Opens the window, with a saved draft when one is given, or the one that was left unfinished.
    func show(draft: RowID? = nil) {
        guard let model, let window = window ?? build(model), let editor else { return }
        if let draft, draft != editor.id {
            editor.close()
            if !editor.load(draft) { editor.reset() }
        } else if draft == nil && editor.id == nil && !editor.hasContent {
            let unfinished: RowID? = model.store.setting(Self.draftKey)
            if let unfinished, !unfinished.isEmpty { editor.load(unfinished) }
            // The time counts from now, not from when the app was opened.
            if editor.id == nil { editor.reset() }
        } else if let id = editor.id, model.request(id)?.state != .draft {
            editor.reset()
        }
        if !window.isVisible { place(window) }
        window.makeKeyAndOrderFront(nil)
        if let field = Self.messageField(in: window.contentView) { window.makeFirstResponder(field) }
    }

    private static func messageField(in view: NSView?) -> NSView? {
        guard let view else { return nil }
        if view is MessageTextView { return view }
        for child in view.subviews { if let found = messageField(in: child) { return found } }
        return nil
    }

    /// Closes the window and keeps what's in it.
    func hide() {
        guard let window, window.isVisible else { return }
        editor?.close()
        window.orderOut(nil)
    }

    func toggle() {
        if let window, window.isVisible, window.isKeyWindow { hide() } else { show() }
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        hide()
        return false
    }

    // MARK: The window

    /// Built a moment after launch, so the first press of the shortcut opens it at once.
    private func prepare() {
        guard model != nil else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard let self, let model = self.model, self.window == nil else { return }
            _ = self.build(model)
        }
    }

    private func build(_ model: AppModel) -> NSWindow? {
        let editor = DraftEditor(model: model)
        editor.onChangeOfDraft = { [weak model] id in try? model?.store.saveSetting(Self.draftKey, id ?? "") }
        self.editor = editor

        let panel = PastePanel(contentRect: NSRect(x: 0, y: 0, width: 760, height: 580),
                               styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "New request"
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] { panel.standardWindowButton(button)?.isHidden = true }
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .utilityWindow
        panel.minSize = NSSize(width: 620, height: 480)
        panel.delegate = self
        panel.onCancel = { [weak self] in self?.hide() }

        let area = DropArea(frame: NSRect(x: 0, y: 0, width: 760, height: 580))
        area.onFiles = { [weak editor] in editor?.add($0) }
        area.onPicture = { [weak editor] in editor?.add(picture: $0) }
        let host = NSHostingView(rootView: QuickPasteView(editor: editor) { [weak self] in self?.hide() }.environment(model))
        host.sizingOptions = []
        host.safeAreaRegions = []
        host.frame = area.bounds
        host.autoresizingMask = [.width, .height]
        area.addSubview(host)
        panel.contentView = area
        window = panel
        return panel
    }

    /// In the upper middle of the screen the user is looking at.
    private func place(_ window: NSWindow) {
        let mouse = NSEvent.mouseLocation
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return window.center() }
        let area = screen.visibleFrame, size = window.frame.size
        window.setFrameOrigin(NSPoint(x: area.midX - size.width / 2, y: max(area.minY, area.minY + (area.height - size.height) * 0.62)))
    }
}

private final class PastePanel: NSPanel {
    var onCancel: () -> Void = {}
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    override func cancelOperation(_ sender: Any?) { onCancel() }

    /// While another app is in front, this app's menus may not be asked, so the editing shortcuts are handled here.
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if super.performKeyEquivalent(with: event) { return true }
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard !NSApp.isActive, flags == .command || flags == [.command, .shift] else { return false }
        let action: Selector? = switch (event.charactersIgnoringModifiers?.lowercased(), flags.contains(.shift)) {
        case ("v", false): #selector(NSText.paste(_:))
        case ("c", false): #selector(NSText.copy(_:))
        case ("x", false): #selector(NSText.cut(_:))
        case ("a", false): #selector(NSText.selectAll(_:))
        case ("z", false): Selector(("undo:"))
        case ("z", true): Selector(("redo:"))
        case ("w", false): #selector(NSWindow.performClose(_:))
        default: nil
        }
        return action.map { NSApp.sendAction($0, to: nil, from: self) } ?? false
    }
}
