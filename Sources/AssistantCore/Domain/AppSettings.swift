import Foundation

public enum CodeEditor: String, Codable, Sendable, CaseIterable, Identifiable {
    case vscode, cursor, intellij, xcode, zed, finder

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .vscode: "Visual Studio Code"
        case .cursor: "Cursor"
        case .intellij: "IntelliJ IDEA"
        case .xcode: "Xcode"
        case .zed: "Zed"
        case .finder: "Show in Finder"
        }
    }

    /// The link that opens a file at a line. Nil when the editor has none and needs a command instead.
    public func link(file: URL, line: Int) -> URL? {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove(charactersIn: ":?#&")
        guard let path = file.path.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        switch self {
        case .vscode: return URL(string: "vscode://file\(path):\(line)")
        case .cursor: return URL(string: "cursor://file\(path):\(line)")
        case .zed: return URL(string: "zed://file\(path):\(line)")
        case .intellij: return URL(string: "idea://open?file=\(path)&line=\(line)")
        case .xcode, .finder: return nil
        }
    }
}

public struct Shortcut: Codable, Sendable, Hashable {
    /// A virtual key code and Carbon modifier flags, as the hot key API takes them.
    public var keyCode: UInt32
    public var modifiers: UInt32
    public var label: String
    public init(keyCode: UInt32, modifiers: UInt32, label: String) {
        self.keyCode = keyCode; self.modifiers = modifiers; self.label = label
    }
    /// Option, Command and V.
    public static let standard = Shortcut(keyCode: 9, modifiers: 0x0100 | 0x0800, label: "⌥⌘V")
}

public struct AppSettings: Codable, Sendable, Equatable {
    public enum MeetingOffer: String, Codable, Sendable, CaseIterable, Identifiable {
        case ask, automatic, off
        public var id: String { rawValue }
        public var label: String {
            switch self {
            case .ask: "Ask me each time"
            case .automatic: "Start recording by itself"
            case .off: "Don't watch for calls"
            }
        }
    }

    public var engine: EngineID = .claudeCode
    public var finishedFirstStart = false
    public var shortcut: Shortcut = .standard
    public var editor: CodeEditor = .vscode
    public var runsAtOnce = 3
    public var notifies = true
    public var keepsRunFilesDays = 30
    public var programPaths: [EngineID: String] = [:]
    /// Claude Code's own settings folder, when the user keeps it somewhere else.
    public var claudeConfigFolder: String?
    /// Set once the user has read what Codex can't be held to.
    public var acceptedCodexLimits = false
    public var meetingOffer: MeetingOffer = .ask
    public var speechModelID = "best"
    /// The speech model in use before the default changed, so the app can say what's new. Nil once that's been dealt with.
    public var speechModelBefore: String?
    /// The user asked for the chosen speech model, and it isn't all here yet. A download that a quit cut off goes on at the next launch.
    public var isGettingSpeechModel = false
    /// Lets the AI put misheard words of a meeting right.
    public var correctsMeetings = true
    public var ignoredMeetingApps: [String] = []
    public var senders: [String] = []

    public init() {}

    // Decoding field by field keeps old settings when a new one is added.
    public init(from decoder: Decoder) throws {
        let box = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ fallback: T) -> T {
            (try? box.decodeIfPresent(T.self, forKey: key)) ?? fallback
        }
        let base = AppSettings()
        engine = read(.engine, base.engine)
        finishedFirstStart = read(.finishedFirstStart, base.finishedFirstStart)
        shortcut = read(.shortcut, base.shortcut)
        editor = read(.editor, base.editor)
        runsAtOnce = min(6, max(1, read(.runsAtOnce, base.runsAtOnce)))
        notifies = read(.notifies, base.notifies)
        keepsRunFilesDays = read(.keepsRunFilesDays, base.keepsRunFilesDays)
        programPaths = read(.programPaths, base.programPaths)
        claudeConfigFolder = read(.claudeConfigFolder, base.claudeConfigFolder)
        acceptedCodexLimits = read(.acceptedCodexLimits, base.acceptedCodexLimits)
        meetingOffer = read(.meetingOffer, base.meetingOffer)
        speechModelID = read(.speechModelID, base.speechModelID)
        speechModelBefore = read(.speechModelBefore, base.speechModelBefore)
        isGettingSpeechModel = read(.isGettingSpeechModel, base.isGettingSpeechModel)
        correctsMeetings = read(.correctsMeetings, base.correctsMeetings)
        ignoredMeetingApps = read(.ignoredMeetingApps, base.ignoredMeetingApps)
        senders = read(.senders, base.senders)
    }
}
