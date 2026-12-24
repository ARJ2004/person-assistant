import AppKit
import AssistantCore
import SwiftUI

/// Shows the shortcut, and takes a new one from the keyboard.
struct ShortcutField: View {
    let shortcut: Shortcut
    let change: (Shortcut) -> Void
    @State private var isListening = false
    @State private var refusal: String?
    @State private var monitor: Any?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Text(isListening ? "Press the new shortcut" : shortcut.label)
                    .font(.system(size: 14, weight: isListening ? .regular : .semibold)).padding(.horizontal, 12).padding(.vertical, 5)
                    .background(isListening ? Theme.selected : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isListening ? Theme.link : Theme.control, lineWidth: isListening ? 2 : 1))
                    .accessibilityLabel(isListening ? "Press the new shortcut" : "The shortcut is \(shortcut.label)")
                Button(isListening ? "Cancel" : "Change shortcut") { isListening ? stop() : listen() }.buttonStyle(.small)
                if !isListening && shortcut != .standard { Button("Use \(Shortcut.standard.label) again") { change(.standard) }.buttonStyle(.quiet) }
            }
            if let refusal { Text(refusal).font(.control).foregroundStyle(Theme.risk) }
        }
        .onDisappear(perform: stop)
        // Otherwise the shortcut would stay switched off while the user is in another app.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stop() }
    }

    private func listen() {
        refusal = nil
        isListening = true
        HotKey.isPaused = true
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            take(event)
            return nil
        }
    }
    private func take(_ event: NSEvent) {
        let isPlain = event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift])
        if event.keyCode == 53 && isPlain { return stop() }
        switch ShortcutKeys.read(keyCode: event.keyCode, characters: event.charactersIgnoringModifiers ?? "", flags: event.modifierFlags) {
        case .shortcut(let new):
            stop()
            change(new)
        case .refused(let why): refusal = why
        }
    }
    private func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        isListening = false
        HotKey.isPaused = false
        refusal = nil
    }
}
