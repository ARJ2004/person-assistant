import Foundation

public struct Project: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var name: String
    /// Names and words clients use, for the suggestion made on this Mac.
    public var words: String
    /// Names and words people say in calls, the most useful first. They help the speech model and the correction after it.
    public var speechWords: [String]
    /// Nil follows the app's own setting.
    public var engine: EngineID?
    public var guidePath: String?
    public var replyLanguage: ReplyLanguage
    public var skipBriefForQuestions: Bool
    /// Nil follows the app's own setting.
    public var editor: CodeEditor?
    public var blockedFiles: [String]
    /// Commands the user approved, such as tests and builds. Run by the app, never by the AI.
    public var checkCommands: [String]
    public var archivedAt: Date?
    public var createdAt: Date

    public init(
        id: RowID = newID(), name: String, words: String = "", speechWords: [String] = [], engine: EngineID? = nil,
        guidePath: String? = nil, replyLanguage: ReplyLanguage = .english,
        skipBriefForQuestions: Bool = true, editor: CodeEditor? = nil,
        blockedFiles: [String] = Project.defaultBlockedFiles, checkCommands: [String] = [],
        archivedAt: Date? = nil, createdAt: Date = Date()
    ) {
        self.id = id; self.name = name; self.words = words; self.speechWords = speechWords; self.engine = engine
        self.guidePath = guidePath; self.replyLanguage = replyLanguage
        self.skipBriefForQuestions = skipBriefForQuestions; self.editor = editor
        self.blockedFiles = blockedFiles; self.checkCommands = checkCommands
        self.archivedAt = archivedAt; self.createdAt = createdAt
    }

    public static let defaultBlockedFiles = [
        ".env", ".env.*", ".envrc", "*.pem", "*.key", "*.p12", "*.pfx", "*.jks", "*.keystore", "id_rsa*", "id_ed25519*",
        ".netrc", ".npmrc", ".pypirc", ".aws/**", ".ssh/**", ".git/**", "secrets/**", "credentials*.json"
    ]
}

public struct ProjectFolder: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var projectID: RowID
    public var path: String
    public var isPrimary: Bool
    public var url: URL { URL(fileURLWithPath: path, isDirectory: true) }
    public var name: String { url.lastPathComponent }
}

public struct Request: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var projectID: RowID?
    public var title: String
    public var type: RequestType?
    public var state: RequestState
    /// Where "needs answers" and "stuck" go back to.
    public var resumeState: RequestState?
    public var sender: String
    public var channel: String
    public var receivedAt: Date?
    public var context: GatherOutput?
    public var createdAt: Date
    public var updatedAt: Date
}

public struct Source: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var kind: SourceKind
    public var originalName: String?
    /// Pasted words. Never edited after they're saved.
    public var text: String?
    /// The original file, relative to the app's data folder.
    public var relativePath: String?
    /// A CSV or PNG copy the engine can read, relative to the app's data folder.
    public var readablePath: String?
    public var sha256: String
    public var detail: String
    public var createdAt: Date
}

public struct EngineSession: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var ownerID: RowID
    public var engine: EngineID
    /// The id Claude Code or Codex knows the conversation by. Passed back to continue it.
    public var externalID: String
    public var purpose: String
    public var workingFolder: String
    public var replacesID: RowID?
    public var createdAt: Date
}

public struct Run: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var requestID: RowID?
    public var chatID: RowID?
    public var meetingID: RowID?
    public var projectID: RowID?
    public var sessionID: RowID?
    public var engine: EngineID
    public var stage: Stage
    public var attempt: Int
    public var state: RunState
    public var priority: Int
    public var spec: RunSpec
    public var result: String?
    public var failure: RunFailure?
    public var pid: Int32?
    public var pidStartedAt: Int64?
    public var engineVersion: String?
    public var codeState: String?
    public var queuedAt: Date
    public var startedAt: Date?
    public var endedAt: Date?

    /// The request, chat, meeting or project this run works for.
    public var ownerID: RowID? { requestID ?? chatID ?? meetingID ?? projectID }
}

public struct AttentionItem: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var requestID: RowID?
    public var meetingID: RowID?
    public var projectID: RowID?
    public var runID: RowID?
    public var kind: AttentionKind
    public var need: String
    public var why: String
    public var blocksWork: Bool
    /// Extra facts for the screen that answers this item, as JSON.
    public var payload: String
    public var dedupeKey: String
    public var createdAt: Date
    public var notifiedAt: Date?
}

public struct Question: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var itemID: RowID
    public var requestID: RowID
    public var number: Int
    public var text: String
    public var depends: String
    public var choices: [String]
    public var suggestion: String
    public var answerKind: AnswerKind?
    public var answer: String?
    public var answeredAt: Date?
}

public struct Brief: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var requestID: RowID
    public var version: Int
    public var writtenByUser: Bool
    public var body: BriefBody
    public var acceptedAt: Date?
    public var createdAt: Date
}

public struct Report: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var requestID: RowID
    public var briefID: RowID
    public var version: Int
    public var body: ReportBody
    /// What an approval is tied to.
    public var sha256: String
    public var codeState: String?
    public var checkedAt: Date?
    public var createdAt: Date
}

public struct Claim: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var reportID: RowID
    /// The id used inside the report, such as c4.
    public var key: String
    public var text: String
    public var status: ClaimStatus
    public var verdict: Verdict
    public var note: String
    public var evidence: [Evidence]
}

public struct Evidence: Codable, Sendable, Hashable {
    /// A path, or "lookup:L2" for a quote from the rows of a look-up.
    public var file: String
    public var line: Int
    public var quote: String
    public var fromCheck: Bool
    /// The app's own comparison with the file on disk, or with the saved rows.
    public var matches: Bool?

    static func lookupPlace(_ label: String) -> String { "lookup:\(label)" }
    /// The label of the look-up the quote is from. Nil for a file.
    var lookup: String? { file.hasPrefix("lookup:") ? String(file.dropFirst(7)) : nil }
    /// As a prompt or an export names it.
    var placeName: String { lookup.map { "look-up \($0)" } ?? "\(file):\(line)" }
}

public struct Decision: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var requestID: RowID
    public var reportID: RowID?
    public var kind: DecisionKind
    public var option: Int?
    public var note: String
    public var createdAt: Date
}

/// A question asked about a finished report, and its answer.
public struct FollowUp: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var requestID: RowID
    public var question: String
    public var answer: String?
    public var createdAt: Date
    public var answeredAt: Date?
}

public struct TimelineEvent: Codable, Sendable, Identifiable, Hashable {
    public var id: Int64
    public var requestID: RowID
    public var kind: String
    public var detail: String
    public var createdAt: Date
}

public struct ChatThread: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var projectID: RowID
    public var title: String
    /// Set when the chat is about one request.
    public var requestID: RowID?
    public var createdAt: Date
    public var updatedAt: Date
}

public struct ChatMessage: Codable, Sendable, Identifiable, Hashable {
    public enum Author: String, Codable, Sendable { case user, assistant, problem }
    public var id: RowID
    public var chatID: RowID
    public var author: Author
    public var text: String
    public var runID: RowID?
    public var createdAt: Date
}

public struct Meeting: Codable, Sendable, Identifiable, Hashable {
    public enum State: String, Codable, Sendable {
        case recording, recorded, transcribing, ready, correcting, finding, sorted, failed
    }
    public var id: RowID
    public var title: String
    public var appName: String
    public var state: State
    public var projectIDs: [RowID]
    /// Relative to the app's data folder. Nil once the audio is deleted.
    public var audioFolder: String?
    public var duration: Double
    public var problem: String?
    public var startedAt: Date
    public var endedAt: Date?
    /// What the text was made with. Nil for text from before 0.2.0.
    public var textSetup: TextSetup?
    /// Set while the text is being made again, and when that went wrong. The text that's there stays until the new one is complete.
    public var textAgain: TextAgain?
    /// How the correction of this text went. Nil when it wasn't tried.
    public var correction: CorrectionNote?

    /// How many of the lines the AI has read while it corrects them. Nil when there's nothing to count.
    public func corrected(of lines: [Segment]) -> (read: Int, all: Int)? {
        var read = 0, all = 0
        for part in correction?.parts ?? [] {
            let own = MeetingFlow.part(of: lines, for: part.project, isShared: projectIDs.count > 1)
            all += own.count
            read += part.next.map { next in own.firstIndex { $0.id == next } ?? 0 } ?? own.count
        }
        return all > 0 ? (read, all) : nil
    }
}

/// How a meeting's text was made, so the app can offer to make an older one again.
public struct TextSetup: Codable, Sendable, Hashable {
    /// Goes up when the way from sound to text gets better with the same model.
    public static let current = 2
    public var model: String
    public var version: Int
    public init(model: String, version: Int = TextSetup.current) { self.model = model; self.version = version }
}

public struct TextAgain: Codable, Sendable, Hashable {
    public var askedAt: Date
    /// Nil while it's waiting or going on.
    public var problem: String?
    /// The speech model it was asked for, when that one still had to be downloaded.
    public var waitsFor: String?
}

public struct CorrectionNote: Codable, Sendable, Hashable {
    /// One for each project of the meeting, because each sees only its own lines.
    public struct Part: Codable, Sendable, Hashable {
        public var project: RowID
        /// The first line that hasn't been read yet. Nil when all of them were.
        public var next: RowID?
        public var problem: String?
    }
    public var engine: EngineID
    public var parts: [Part]
    /// The state the meeting goes back to. Nil when the search for requests comes next.
    var returnsTo: Meeting.State?
    /// The search for requests comes right after it.
    public var isBeforeSearch: Bool { returnsTo == nil }
    /// The user put every line back.
    public var isPutBack = false
    public var problem: String? { parts.compactMap(\.problem).first }
}

public struct Segment: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var meetingID: RowID
    public var start: Double
    public var end: Double
    public var speaker: String
    public var text: String
    /// Set when one meeting covers two projects (PRJ-5).
    public var projectID: RowID?
    /// The user has checked the names, amounts and numbers.
    public var confirmed: Bool
    /// What the other speech model heard here, when two were used.
    public var otherText: String?
    /// The line as it was first heard. Nil when it was never corrected.
    public var heardText: String?
    /// Who changed the line last. Nil when it's as it was heard.
    public var fix: Fix?
    /// Set when the AI couldn't tell what was said: why, or what it might be. Empty when it gave no reason.
    public var unclear: String?

    public enum Fix: String, Codable, Sendable {
        case assistant, user
        /// The user put it back to what was heard. The AI leaves it alone from then on.
        case putBack = "put_back"
    }
    /// What the user has changed, checked or put back is never touched.
    public var isSettled: Bool { confirmed || fix == .user || fix == .putBack }
}

public struct HeardRequest: Codable, Sendable, Identifiable, Hashable {
    public enum State: String, Codable, Sendable {
        case open, kept, dropped, merged
        /// A new search is on. It takes this one's place, or gives it back when it fails.
        case replaced
    }
    public var id: RowID
    public var meetingID: RowID
    public var projectID: RowID
    public var title: String
    public var summary: String
    public var quote: String
    public var speaker: String
    public var start: Double
    public var state: State
    public var requestID: RowID?
}

public struct CodeChange: Codable, Sendable, Identifiable, Hashable {
    public enum State: String, Codable, Sendable { case editing, checking, ready, pushed, merged, dropped }
    public var id: RowID
    public var requestID: RowID
    public var folder: String
    public var branch: String
    public var worktree: String
    public var baseCommit: String
    public var state: State
    public var summary: ChangeOutput?
    public var checks: [CheckResult]
    public var pullRequestURL: String?
    public var createdAt: Date
    public var updatedAt: Date
}

public struct CheckResult: Codable, Sendable, Hashable {
    public var command: String
    public var exitCode: Int32
    public var output: String
    public var seconds: Double
    public init(command: String, exitCode: Int32, output: String, seconds: Double) {
        self.command = command; self.exitCode = exitCode; self.output = output; self.seconds = seconds
    }
    public var passed: Bool { exitCode == 0 }
}
