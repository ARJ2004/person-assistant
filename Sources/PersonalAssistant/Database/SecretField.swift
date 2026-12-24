import AppKit
import SwiftUI

/// One line for something secret. Hidden until the user presses Show. It keeps no undo history, isn't checked for spelling,
/// is never part of what macOS saves about a window, and empties itself when it leaves the screen.
struct SecretField: View {
    let label: String
    let prompt: String
    @Binding var text: String
    @Binding var isShown: Bool
    var onSubmit: () -> Void = {}
    var onCancel: () -> Void = {}

    var body: some View {
        HStack(spacing: 8) {
            SecretBox(label: label, prompt: prompt, text: $text, isShown: isShown, onSubmit: onSubmit, onCancel: onCancel).frame(height: 20)
            Button { isShown.toggle() } label: { Label(isShown ? "Hide" : "Show", systemImage: isShown ? "eye.slash" : "eye") }
                .buttonStyle(.textLink).font(.control).fixedSize()
                .accessibilityLabel(isShown ? "Hide the \(label.lowercased())" : "Show the \(label.lowercased())")
        }
        .padding(.horizontal, 9).frame(height: 34).background(Theme.panel, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.control, lineWidth: 1))
    }
}

private struct SecretBox: NSViewRepresentable {
    let label: String
    let prompt: String
    @Binding var text: String
    let isShown: Bool
    let onSubmit: () -> Void
    let onCancel: () -> Void
    @Environment(\.isEnabled) private var isEnabled

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeNSView(context: Context) -> SecretFieldPair {
        let pair = SecretFieldPair()
        for field in pair.fields { field.delegate = context.coordinator }
        return pair
    }

    func updateNSView(_ pair: SecretFieldPair, context: Context) {
        context.coordinator.parent = self
        for field in pair.fields {
            field.setAccessibilityLabel(label)
            field.placeholderAttributedString = NSAttributedString(string: prompt, attributes: [
                .font: NSFont.systemFont(ofSize: 13), .foregroundColor: NSColor(Theme.third)])
            field.textColor = NSColor(Theme.ink)
            field.isEnabled = isEnabled
        }
        pair.show(text, plainly: isShown)
    }

    static func dismantleNSView(_ pair: SecretFieldPair, coordinator: Coordinator) { pair.clear() }

    func sizeThatFits(_ proposal: ProposedViewSize, nsView: SecretFieldPair, context: Context) -> CGSize? {
        CGSize(width: proposal.width(or: 300), height: 20)
    }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: SecretBox
        init(_ parent: SecretBox) { self.parent = parent }

        func controlTextDidChange(_ notification: Notification) {
            guard let field = notification.object as? NSTextField else { return }
            parent.text = field.stringValue
        }
        func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
            switch selector {
            case #selector(NSResponder.insertNewline(_:)): parent.onSubmit()
            case #selector(NSResponder.cancelOperation(_:)): parent.onCancel()
            default: return false
            }
            return true
        }
    }
}

/// The hidden and the readable field in one place. Only the one in sight ever holds the text.
final class SecretFieldPair: NSView {
    private let secure: NSTextField = QuietSecureField(), plain: NSTextField = QuietField()
    private var isPlain = false
    private var hasTakenFocus = false
    var fields: [NSTextField] { [secure, plain] }
    private var current: NSTextField { isPlain ? plain : secure }

    init() {
        super.init(frame: .zero)
        for field in fields {
            field.isBezeled = false
            field.isBordered = false
            field.drawsBackground = false
            field.focusRingType = .none
            field.font = .systemFont(ofSize: 13)
            field.usesSingleLineMode = true
            field.cell?.isScrollable = true
            field.cell?.wraps = false
            field.isAutomaticTextCompletionEnabled = false
            addSubview(field)
        }
        plain.isHidden = true
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func show(_ text: String, plainly: Bool) {
        if plainly != isPlain {
            let old = current, hadFocus = old.currentEditor() != nil
            isPlain = plainly
            old.stringValue = ""
            old.isHidden = true
            current.isHidden = false
            current.stringValue = text
            if hadFocus { window?.makeFirstResponder(current); current.currentEditor()?.moveToEndOfLine(nil) }
        } else if current.stringValue != text { current.stringValue = text }
    }

    func clear() {
        for field in fields {
            field.abortEditing()
            field.stringValue = ""
        }
    }

    override func layout() {
        super.layout()
        // A one-line field draws at its top, so it's no taller than its line.
        let height: CGFloat = 17
        for field in fields { field.frame = NSRect(x: 0, y: ((bounds.height - height) / 2).rounded(.down), width: bounds.width, height: height) }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !hasTakenFocus else { return }
        hasTakenFocus = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.window?.makeFirstResponder(self.current)
        }
    }
}

private final class QuietField: NSTextField {
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        keepNothing(in: currentEditor())
        return accepted
    }
    override func encodeRestorableState(with coder: NSCoder) {}
}
private final class QuietSecureField: NSSecureTextField {
    override func becomeFirstResponder() -> Bool {
        let accepted = super.becomeFirstResponder()
        keepNothing(in: currentEditor())
        return accepted
    }
    override func encodeRestorableState(with coder: NSCoder) {}
}

@MainActor private func keepNothing(in editor: NSText?) {
    guard let editor = editor as? NSTextView else { return }
    editor.allowsUndo = false
    editor.isContinuousSpellCheckingEnabled = false
    editor.isGrammarCheckingEnabled = false
    editor.isAutomaticSpellingCorrectionEnabled = false
    editor.isAutomaticTextReplacementEnabled = false
    editor.isAutomaticQuoteSubstitutionEnabled = false
    editor.isAutomaticDashSubstitutionEnabled = false
    editor.isAutomaticLinkDetectionEnabled = false
}
