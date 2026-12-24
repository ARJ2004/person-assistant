import Foundation

/// Lower-case UUID text. Used for every row.
public typealias RowID = String

public func newID() -> RowID { UUID().uuidString.lowercased() }

public enum EngineID: String, Codable, Sendable, CaseIterable, Identifiable {
    case claudeCode = "claude_code"
    case codex

    public var id: String { rawValue }
    /// The subscription people know, not the program that runs it.
    public var subscriptionName: String { self == .claudeCode ? "Claude" : "ChatGPT" }
    public var programName: String { self == .claudeCode ? "Claude Code" : "Codex" }
}

public enum RequestType: String, Codable, Sendable, CaseIterable, Identifiable {
    case dataChange = "data_change"
    case newFeature = "new_feature"
    case bug
    case question

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .dataChange: "Data change"
        case .newFeature: "New feature"
        case .bug: "Bug"
        case .question: "Question"
        }
    }
}

public enum RequestState: String, Codable, Sendable, CaseIterable, Identifiable {
    case draft, preparing
    case needsAnswers = "needs_answers"
    case investigating
    case reportReady = "report_ready"
    case approved, changing
    case changeReady = "change_ready"
    case done, declined, stuck, cancelled

    public var id: String { rawValue }
    public var label: String {
        switch self {
        case .draft: "Draft"
        case .preparing: "Preparing"
        case .needsAnswers: "Needs answers"
        case .investigating: "Investigating"
        case .reportReady: "Report ready"
        case .approved: "Approved"
        case .changing: "Changing"
        case .changeReady: "Change ready"
        case .done: "Done"
        case .declined: "Declined"
        case .stuck: "Stuck"
        case .cancelled: "Cancelled"
        }
    }

    /// Nothing more will happen unless the user starts it again.
    public var isClosed: Bool { self == .done || self == .declined || self == .cancelled }
    /// A run is, or should be, under way.
    public var isWorking: Bool { self == .preparing || self == .investigating || self == .changing }

    /// Every allowed move. Anything else is a bug and is refused.
    public func canMove(to next: RequestState) -> Bool {
        if next == .cancelled { return !isClosed }
        if next == .stuck { return isWorking }
        switch (self, next) {
        case (.draft, .preparing),
             (.preparing, .needsAnswers), (.preparing, .investigating),
             (.needsAnswers, .preparing), (.needsAnswers, .investigating),
             (.investigating, .needsAnswers), (.investigating, .reportReady),
             (.reportReady, .investigating), (.reportReady, .approved), (.reportReady, .declined),
             (.approved, .done), (.approved, .reportReady), (.approved, .changing),
             (.changing, .changeReady), (.changing, .approved),
             (.changeReady, .changing), (.changeReady, .done), (.changeReady, .approved),
             (.stuck, .preparing), (.stuck, .investigating), (.stuck, .changing):
            return true
        default:
            return false
        }
    }
}

public enum SourceKind: String, Codable, Sendable { case text, image, table, audio, transcript }

public enum ReplyLanguage: String, Codable, Sendable, CaseIterable, Identifiable {
    case english, hinglish
    public var id: String { rawValue }
    public var label: String { self == .english ? "English" : "Hinglish" }
}

public enum Stage: String, Codable, Sendable {
    case sort, gather, brief, investigate, check
    case change
    case chat
    case findRequests = "find_requests"
    /// Puts misheard words of a meeting's text right.
    case correct = "correct_transcript"
    case setup
    case score
}

public enum RunState: String, Codable, Sendable {
    case queued, starting, running, stopping, succeeded, failed, cancelled, interrupted
    public var isOpen: Bool { self == .queued || self == .starting || self == .running || self == .stopping }
}

public enum AttentionKind: String, Codable, Sendable, CaseIterable {
    case question, brief, report, stuck, permission
    case heardRequests = "heard_requests"
    case change
    case guide
    /// The app found which database a project uses and needs its connection string, once.
    case database

    public var label: String {
        switch self {
        case .question: "Question"
        case .brief: "Brief to check"
        case .report: "Report to review"
        case .stuck: "Something stuck"
        case .permission: "Permission for a risky step"
        case .heardRequests: "Requests heard in a meeting"
        case .change: "Change to review"
        case .guide: "Project guide to check"
        case .database: "Database to connect"
        }
    }

    /// Only these send a notification. The rest just add to the count (ATT-9).
    public var blocksWork: Bool {
        switch self {
        case .question, .brief, .stuck, .permission: true
        case .report, .heardRequests, .change, .guide, .database: false
        }
    }
}

public enum ClaimStatus: String, Codable, Sendable { case found, guess, notFound = "not_found" }
public enum Verdict: String, Codable, Sendable { case unchecked, confirmed, notConfirmed = "not_confirmed" }
public enum DecisionKind: String, Codable, Sendable {
    case approve, change, decline, done
    case askMore = "ask_more"
    case takeBack = "take_back"
}
public enum AnswerKind: String, Codable, Sendable { case choice, typed, youDecide = "you_decide" }

/// An error whose text can be shown to the user as it is.
public struct AssistantError: LocalizedError, Sendable, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
