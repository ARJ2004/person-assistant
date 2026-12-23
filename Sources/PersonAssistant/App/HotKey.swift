import AppKit
import AssistantCore
import Carbon.HIToolbox

/// One shortcut that works in every app. macOS needs no permission for it, unlike watching all key presses.
@MainActor
final class HotKey {
    /// True while a new shortcut is being typed in Settings, so the old one doesn't open the paste window.
    static var isPaused = false
    private static var actions: [UInt32: @MainActor () -> Void] = [:]
    private static var nextID: UInt32 = 1
    private static var isListening = false
    private static let signature: OSType = 0x5041_5354 // "PAST"

    private let id: UInt32
    private var reference: EventHotKeyRef?

    /// Nil when macOS or another app already owns the shortcut.
    init?(_ shortcut: Shortcut, action: @escaping @MainActor () -> Void) {
        guard Self.listen() else { return nil }
        id = Self.nextID
        Self.nextID += 1
        let status = RegisterEventHotKey(shortcut.keyCode, shortcut.modifiers, EventHotKeyID(signature: Self.signature, id: id),
                                         GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, reference != nil else { return nil }
        Self.actions[id] = action
    }

    deinit {
        if let reference { UnregisterEventHotKey(reference) }
        let id = id
        Task { @MainActor in Self.actions[id] = nil }
    }

    private static func listen() -> Bool {
        if isListening { return true }
        var kind = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var pressed = EventHotKeyID()
            let found = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
                                          MemoryLayout<EventHotKeyID>.size, nil, &pressed)
            guard found == noErr, pressed.signature == 0x5041_5354 else { return OSStatus(eventNotHandledErr) }
            // Carbon calls this on the main thread.
            MainActor.assumeIsolated { HotKey.press(pressed.id) }
            return noErr
        }, 1, &kind, nil, nil)
        isListening = status == noErr
        return isListening
    }

    private static func press(_ id: UInt32) {
        guard !isPaused else { return }
        actions[id]?()
    }
}
