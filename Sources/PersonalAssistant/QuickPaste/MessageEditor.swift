import AppKit
import SwiftUI

/// The field for the client's words: plain text in the client's typeface, which also takes pasted and dropped files.
struct MessageEditor: NSViewRepresentable {
    @Binding var text: String
    var takesFocus = false
    let onFiles: @MainActor ([URL]) -> Void
    let onPicture: @MainActor (Data) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let view = MessageTextView(usingTextLayoutManager: false)
        view.delegate = context.coordinator
        view.string = text
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.usesFindBar = false
        // The client's words are kept as they came.
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.font = Self.font
        view.textColor = NSColor(Theme.ink)
        view.insertionPointColor = NSColor(Theme.ink)
        view.drawsBackground = false
        view.textContainerInset = NSSize(width: 9, height: 11)
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.autoresizingMask = [.width]
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.setAccessibilityLabel("What did the client send?")
        view.takesFocus = takesFocus

        let scroll = NSScrollView()
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? MessageTextView else { return }
        context.coordinator.text = $text
        view.onFiles = onFiles
        view.onPicture = onPicture
        // Text still being composed, as with Hindi input, isn't in the binding yet and mustn't be replaced.
        if view.string != text && !view.hasMarkedText() { view.string = text }
    }

    static var font: NSFont {
        let plain = NSFont.systemFont(ofSize: 16)
        return plain.fontDescriptor.withDesign(.serif).flatMap { NSFont(descriptor: $0, size: 16) } ?? plain
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard let view = notification.object as? NSTextView else { return }
            text.wrappedValue = view.string
        }
        /// Tab goes to the next control, as in a form. Option-Tab still types a tab.
        func textView(_ view: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertTab(_:)): view.window?.selectNextKeyView(nil)
            case #selector(NSResponder.insertBacktab(_:)): view.window?.selectPreviousKeyView(nil)
            default: return false
            }
            return true
        }
    }
}

final class MessageTextView: NSTextView {
    var onFiles: @MainActor ([URL]) -> Void = { _ in }
    var onPicture: @MainActor (Data) -> Void = { _ in }
    var takesFocus = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if takesFocus { window?.makeFirstResponder(self) }
    }

    // MARK: Paste

    override func paste(_ sender: Any?) {
        if Dropped.take(.general, files: onFiles, picture: onPicture) { return }
        pasteAsPlainText(sender)
    }
    override func validateUserInterfaceItem(_ item: NSValidatedUserInterfaceItem) -> Bool {
        if item.action == #selector(paste(_:)) && Dropped.canTake(.general) { return true }
        return super.validateUserInterfaceItem(item)
    }
    /// Escape closes the window instead of offering words.
    override func cancelOperation(_ sender: Any?) { window?.cancelOperation(sender) }

    // MARK: Drop. A plain text view would type the file's path.

    override var acceptableDragTypes: [NSPasteboard.PasteboardType] { super.acceptableDragTypes + Dropped.types }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        Dropped.canTake(sender.draggingPasteboard) ? .copy : super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        Dropped.canTake(sender.draggingPasteboard) ? .copy : super.draggingUpdated(sender)
    }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool {
        Dropped.canTake(sender.draggingPasteboard) || super.prepareForDragOperation(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if Dropped.take(sender.draggingPasteboard, files: onFiles, picture: onPicture) { return true }
        return super.performDragOperation(sender)
    }
    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        if let board = sender?.draggingPasteboard, Dropped.canTake(board) { return }
        super.concludeDragOperation(sender)
    }
}
