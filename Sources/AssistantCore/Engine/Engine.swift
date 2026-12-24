import Foundation

/// What a run may do. The adapter turns this into the engine's own limits, or refuses.
public enum Access: String, Codable, Sendable {
    /// Text in, text out.
    case nothing
    /// Read and search the project's files. Nothing else.
    case readProject
    /// Read, search and edit files inside one separate working copy. Still no commands.
    case editCopy
}

public enum ConversationMode: Codable, Sendable, Hashable {
    /// Saved, so it can be continued. Claude Code uses our id; Codex reports its own.
    case new(String)
    case resume(String)
    /// Nothing is saved.
    case oneOff
}

/// Everything needed to start a step, and to start it again after a restart.
public struct RunSpec: Codable, Sendable, Hashable {
    public var access: Access
    public var conversation: ConversationMode
    public var workingFolder: String
    public var extraFolders: [String]
    public var prompt: String
    /// The whole task again, for when the engine no longer has the conversation to continue.
    public var rebuildPrompt: String?
    public var rules: String
    /// JSON Schema for the answer. Nil for chat, where the answer is plain text.
    public var schema: String?
    /// Nil uses the engine's own default.
    public var model: String?
    public var maxTurns: Int
    public var timeout: Double
    /// The longest wait with no sign of life.
    public var quietTimeout: Double
    public var blockedFiles: [String]
    public var images: [String]
    /// How many more times this step may end with look-ups instead of its result. Nil when it can't look anything up.
    var lookupRoundsLeft: Int?
    /// The look-ups saved for this run come first, and their rows go into the prompt.
    var waitsForLookups: Bool?
    /// The lines of a meeting that this run may correct.
    var batch: CorrectionBatch?

    public init(access: Access, conversation: ConversationMode, workingFolder: String, extraFolders: [String] = [],
                prompt: String, rebuildPrompt: String? = nil, rules: String, schema: String?, model: String? = nil, maxTurns: Int,
                timeout: Double, quietTimeout: Double = 600,
                blockedFiles: [String] = Project.defaultBlockedFiles, images: [String] = []) {
        self.access = access; self.conversation = conversation; self.workingFolder = workingFolder
        self.extraFolders = extraFolders; self.prompt = prompt; self.rebuildPrompt = rebuildPrompt; self.rules = rules; self.schema = schema
        self.model = model; self.maxTurns = maxTurns; self.timeout = timeout; self.quietTimeout = quietTimeout
        self.blockedFiles = blockedFiles; self.images = images
    }
}

/// A stretch of a transcript. The numbers go on from one batch to the next, so a line has the same one in the whole conversation.
struct CorrectionBatch: Codable, Sendable, Hashable {
    /// Counts from 0 in one conversation.
    var position: Int
    /// The number the first line has in the prompt.
    var first: Int
    var lines: [RowID]
}

extension RunSpec {
    static let carryOn = "The last turn was cut off. Carry on and give the complete answer."

    /// What to say to this run's conversation after it was cut off. One that was going on before may not
    /// have saved its last question, so that's asked again.
    var promptToCarryOn: String {
        guard case .resume = conversation else { return Self.carryOn }
        return prompt.hasPrefix(Self.carryOn) ? prompt : Self.carryOn + "\n\n" + prompt
    }
}

public struct EngineProbe: Sendable, Equatable {
    public enum SignIn: Sendable, Equatable {
        case subscription(expires: Date?)
        /// An API key, a token or another provider. The method's name is for the message only.
        case notSubscription(String)
        case signedOut
        case unknown(String)
    }
    public enum Fit: Sendable, Equatable { case tested, newer, tooOld }
    public var program: URL?
    public var version: String?
    public var fit: Fit
    public var signIn: SignIn

    public static let missing = EngineProbe(program: nil, version: nil, fit: .tested, signIn: .signedOut)

    public var isReady: Bool {
        guard program != nil, fit != .tooOld, case .subscription = signIn else { return false }
        return true
    }
}

public struct PlanUsage: Codable, Sendable, Hashable {
    /// From 0 to 1, when the engine says.
    public var used: Double?
    public var resetsAt: Date?
    public var isWarning: Bool
}

public enum RunFailure: Codable, Sendable, Hashable, Error {
    case notInstalled, tooOld(String), signedOut
    case notSubscription(String)
    case cantConfirmSignIn(String)
    case planLimit(resets: Date?)
    case serviceBusy
    case noAnswer
    case badAnswer(String)
    case turnLimit, timedOut
    case conversationGone
    case unsafeTools([String])
    case notAllowed(String)
    case crashed(String)
    case other(String)

    /// These stop every run of the engine, so they're shown once and the runs go back in the queue.
    public var stopsWholeEngine: Bool {
        switch self {
        case .notInstalled, .tooOld, .signedOut, .notSubscription, .cantConfirmSignIn, .planLimit: true
        default: false
        }
    }
}

extension RunFailure: LocalizedError {
    public var errorDescription: String? { Wording.runProblem(self) }
}

public enum RunOutcome: Sendable, Equatable {
    /// JSON for a step with a schema, plain text for a chat.
    case answer(String)
    case failed(RunFailure)
    case stopped
}

public enum RunEvent: Sendable, Equatable {
    case started(conversation: String, version: String?)
    /// What it's doing now, in plain words.
    case activity(String)
    /// The next piece of a chat answer.
    case text(String)
    case planUsage(PlanUsage)
    /// Always last, exactly once.
    case finished(RunOutcome)
}

public struct ProcessMark: Sendable, Hashable {
    public var pid: Int32
    /// A pid can be used again, so the start time is kept beside it.
    public var startedAt: Int64
}

public struct RunHandle: Sendable {
    public let process: ProcessMark?
    public let events: AsyncStream<RunEvent>
    public let stop: @Sendable () -> Void
    public init(process: ProcessMark?, events: AsyncStream<RunEvent>, stop: @escaping @Sendable () -> Void) {
        self.process = process; self.events = events; self.stop = stop
    }
}

public protocol Engine: Sendable {
    var id: EngineID { get }
    /// Installed? Which version? How is it signed in? Never reads a credential.
    func probe() async -> EngineProbe
    /// Starts one step. Throws a `RunFailure` when it can't hold the run to its limits.
    func launch(_ spec: RunSpec, folder: URL, probe: EngineProbe) async throws -> RunHandle
    /// Follows a run that outlived the app. Nil when there's nothing left to follow.
    func reattach(_ spec: RunSpec, folder: URL, process: ProcessMark?) async -> RunHandle?
    /// True when the conversation can still be continued on this Mac.
    func canResume(_ conversation: String) async -> Bool
    /// Deletes the engine's own copy of one conversation (HIS-4).
    func forget(_ conversation: String) async
}
