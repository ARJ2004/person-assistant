import AppKit
import SwiftUI

/// A text box that grows with its text. With `sendsOnReturn`, Return sends and Shift-Return makes a new line;
/// a Return that ends a word in an input method is left alone.
struct GrowingText: View {
    @Binding var text: String
    var label: String
    var prompt = ""
    var font: NSFont = .systemFont(ofSize: 14)
    var minHeight: CGFloat = 54
    var maxHeight: CGFloat = 240
    var sendsOnReturn = false
    var focusesOnAppear = false
    /// Raise it to move the focus here.
    var focusRequest = 0
    var onSend: () -> Void = {}
    /// What Escape does.
    var onCancel: () -> Void = {}

    @State private var height: CGFloat = 0
    @State private var isFocused = false

    var body: some View {
        GrowingTextBox(text: $text, height: $height, isFocused: $isFocused, label: label, prompt: prompt, font: font,
                       sendsOnReturn: sendsOnReturn, focusesOnAppear: focusesOnAppear, focusRequest: focusRequest, onSend: onSend, onCancel: onCancel)
            .frame(height: min(maxHeight, max(minHeight, height)))
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                RoundedRectangle(cornerRadius: 6).strokeBorder(isFocused ? Theme.link : Theme.control, lineWidth: isFocused ? 2 : 1)
                    .allowsHitTesting(false)
            }
    }
}

private struct GrowingTextBox: NSViewRepresentable {
    @Binding var text: String
    @Binding var height: CGFloat
    @Binding var isFocused: Bool
    let label: String, prompt: String, font: NSFont
    let sendsOnReturn: Bool, focusesOnAppear: Bool, focusRequest: Int
    let onSend: () -> Void
    let onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> NSScrollView {
        let view = PromptTextView(frame: NSRect(x: 0, y: 0, width: 300, height: 40))
        view.delegate = context.coordinator
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.drawsBackground = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isContinuousSpellCheckingEnabled = true
        view.isVerticallyResizable = true
        view.isHorizontallyResizable = false
        view.textContainerInset = NSSize(width: 6, height: 9)
        view.textContainer?.widthTracksTextView = true
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        view.string = text
        view.wantsFocusAtStart = focusesOnAppear
        let coordinator = context.coordinator
        view.onWidthChange = { [weak coordinator] in coordinator?.measure() }
        view.onFocusChange = { [weak coordinator] in coordinator?.focus($0) }
        coordinator.view = view
        coordinator.lastFocusRequest = focusRequest

        let scroll = FittingScrollView()
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.documentView = view
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        guard let view = coordinator.view else { return }
        if view.font != font { view.font = font }
        view.textColor = NSColor(Theme.ink)
        view.insertionPointColor = NSColor(Theme.ink)
        view.prompt = prompt
        view.isEditable = context.environment.isEnabled
        view.setAccessibilityLabel(label)
        view.setAccessibilityPlaceholderValue(prompt)
        // Text half way through an input method isn't in the binding yet, so it mustn't be replaced.
        if view.string != text, !view.hasMarkedText() { view.string = text }
        if coordinator.lastFocusRequest != focusRequest {
            coordinator.lastFocusRequest = focusRequest
            DispatchQueue.main.async { view.window?.makeFirstResponder(view) }
        }
        coordinator.measure()
    }

    @MainActor
    final class Coordinator: NSObject, NSTextViewDelegate {
        var parent: GrowingTextBox
        weak var view: PromptTextView?
        var lastFocusRequest = 0

        init(_ parent: GrowingTextBox) { self.parent = parent }

        func textDidChange(_ notification: Notification) {
            guard let view else { return }
            parent.text = view.string
            view.needsDisplay = true
            measure()
        }

        func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            if selector == #selector(NSResponder.cancelOperation(_:)) || selector == #selector(NSTextView.complete(_:)) {
                // Otherwise Escape opens a list of words to complete.
                parent.onCancel()
                return true
            }
            guard parent.sendsOnReturn, selector == #selector(NSResponder.insertNewline(_:)) else { return false }
            let flags = NSApp.currentEvent?.modifierFlags ?? []
            if flags.contains(.shift) || flags.contains(.option) {
                textView.insertNewlineIgnoringFieldEditor(nil)
            } else {
                parent.onSend()
            }
            return true
        }

        /// Later, because a height set while SwiftUI is updating is lost.
        func measure() {
            DispatchQueue.main.async { [weak self] in
                guard let self, let view = self.view, let container = view.textContainer, let layout = view.layoutManager else { return }
                layout.ensureLayout(for: container)
                let height = ceil(layout.usedRect(for: container).height + view.textContainerInset.height * 2)
                if abs(self.parent.height - height) > 0.5 { self.parent.height = height }
            }
        }

        func focus(_ isFocused: Bool) {
            DispatchQueue.main.async { [weak self] in
                guard let self, self.parent.isFocused != isFocused else { return }
                self.parent.isFocused = isFocused
            }
        }
    }
}

/// Keeps its text exactly as wide as itself, so lines wrap at the edge from the first moment.
private final class FittingScrollView: NSScrollView {
    override func tile() {
        super.tile()
        guard let view = documentView as? NSTextView else { return }
        view.minSize = contentSize
        let size = NSSize(width: contentSize.width, height: max(view.frame.height, contentSize.height))
        if view.frame.size != size { view.setFrameSize(size) }
    }
}

final class PromptTextView: NSTextView {
    var prompt = "" { didSet { if prompt != oldValue { needsDisplay = true } } }
    var wantsFocusAtStart = false
    var onWidthChange: (() -> Void)?
    var onFocusChange: ((Bool) -> Void)?

    override func setFrameSize(_ newSize: NSSize) {
        let isNewWidth = newSize.width != frame.width
        super.setFrameSize(newSize)
        if isNewWidth { onWidthChange?() }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard wantsFocusAtStart, window != nil else { return }
        wantsFocusAtStart = false
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self)
        }
    }

    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        if accepted { onFocusChange?(true) }
        return accepted
    }

    override func resignFirstResponder() -> Bool {
        let accepted = super.resignFirstResponder()
        if accepted { onFocusChange?(false) }
        return accepted
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        guard string.isEmpty, !prompt.isEmpty else { return }
        let padding = textContainer?.lineFragmentPadding ?? 5
        let place = NSRect(x: textContainerInset.width + padding, y: textContainerInset.height,
                           width: bounds.width - 2 * (textContainerInset.width + padding), height: bounds.height)
        (prompt as NSString).draw(in: place, withAttributes: [
            .font: font ?? NSFont.systemFont(ofSize: 14), .foregroundColor: NSColor(Theme.third)
        ])
    }

    // Tab moves on, as in any form. Option-Tab still types one.
    override func insertTab(_ sender: Any?) { window?.selectNextKeyView(self) }
    override func insertBacktab(_ sender: Any?) { window?.selectPreviousKeyView(self) }
}
