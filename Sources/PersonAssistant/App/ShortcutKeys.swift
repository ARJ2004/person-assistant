import AppKit
import AssistantCore
import Carbon.HIToolbox

/// Turns a key press into a shortcut that's safe to take over in every app, or says why it isn't.
enum ShortcutKeys {
    enum Result: Equatable {
        case shortcut(Shortcut)
        case refused(String)
    }

    static func read(keyCode: UInt16, characters: String, flags: NSEvent.ModifierFlags) -> Result {
        let flags = flags.intersection([.command, .option, .control, .shift])
        let isFunctionKey = functionKeys[Int(keyCode)] != nil
        guard let key = name(of: keyCode, characters: characters) else { return .refused("That key can't be used. Try a letter.") }
        if !isFunctionKey && flags.isDisjoint(with: [.command, .option, .control]) {
            return .refused("Hold Command, Option or Control as well.")
        }
        if !isFunctionKey && (flags == .command || flags == [.command, .shift]) {
            return .refused("Add Option or Control, so it doesn't take over a shortcut that other apps use.")
        }
        if !isFunctionKey && (flags == .option || flags == [.option, .shift]) {
            return .refused("Add Command or Control. Option with a letter types a special character.")
        }
        return .shortcut(Shortcut(keyCode: UInt32(keyCode), modifiers: carbon(flags), label: symbols(flags) + key))
    }

    static func carbon(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var result = 0
        if flags.contains(.command) { result |= cmdKey }
        if flags.contains(.option) { result |= optionKey }
        if flags.contains(.control) { result |= controlKey }
        if flags.contains(.shift) { result |= shiftKey }
        return UInt32(result)
    }

    /// In the order macOS writes them.
    static func symbols(_ flags: NSEvent.ModifierFlags) -> String {
        (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "") + (flags.contains(.shift) ? "⇧" : "")
            + (flags.contains(.command) ? "⌘" : "")
    }

    private static func name(of keyCode: UInt16, characters: String) -> String? {
        if let known = functionKeys[Int(keyCode)] ?? namedKeys[Int(keyCode)] { return known }
        guard let first = characters.first, first.isLetter || first.isNumber || first.isPunctuation || first.isSymbol else { return nil }
        return String(first).uppercased()
    }

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8",
        kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15",
        kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19"
    ]
    private static let namedKeys: [Int: String] = [
        kVK_Space: "Space", kVK_Return: "↩", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟"
    ]
}
