import Foundation

// The JSON each step returns. Field names match the schemas in Pipeline/Schemas.swift.

public struct SortOutput: Codable, Sendable, Hashable {
    public var type: RequestType
    public var title: String
    public var reason: String
}

public struct QuestionDraft: Codable, Sendable, Hashable {
    public var text: String
    public var depends: String
    public var choices: [String]
    public var suggestion: String
    public init(text: String, depends: String, choices: [String], suggestion: String) {
        self.text = text; self.depends = depends; self.choices = choices; self.suggestion = suggestion
    }
}

public struct Place: Codable, Sendable, Hashable {
    public var kind: String
    public var name: String
    public var file: String?
    public var line: Int?
    public var why: String
}

public struct SimilarRequest: Codable, Sendable, Hashable {
    public var requestID: String
    public var why: String
    enum CodingKeys: String, CodingKey { case requestID = "request_id", why }
}

public struct GatherOutput: Codable, Sendable, Hashable {
    public var places: [Place]
    public var similar: [SimilarRequest]
    public var guesses: [String]
    public var questions: [QuestionDraft]
    /// Set instead of a result.
    public var lookups: [LookupDraft]?
}

public struct BriefBody: Codable, Sendable, Hashable {
    public struct Fact: Codable, Sendable, Hashable, Identifiable {
        public enum Status: String, Codable, Sendable { case known, guess }
        public var text: String
        public var status: Status
        public var id: String { text }
        public init(text: String, status: Status) { self.text = text; self.status = status }
    }
    public var goal: String
    public var background: [Fact]
    public var limits: [String]
    public var finishedWhen: [String]
    enum CodingKeys: String, CodingKey { case goal, background, limits, finishedWhen = "finished_when" }
    public init(goal: String, background: [Fact], limits: [String], finishedWhen: [String]) {
        self.goal = goal; self.background = background; self.limits = limits; self.finishedWhen = finishedWhen
    }
}

public struct ReportBody: Codable, Sendable, Hashable {
    public struct ClaimDraft: Codable, Sendable, Hashable {
        public struct Quote: Codable, Sendable, Hashable {
            public var file: String
            public var line: Int
            public var quote: String
            /// The label of a look-up, when the quote is from its rows and not from a file.
            public var lookup: String?
            public init(file: String, line: Int, quote: String, lookup: String? = nil) {
                self.file = file; self.line = line; self.quote = quote; self.lookup = lookup
            }
            public init(from decoder: Decoder) throws {
                let box = try decoder.container(keyedBy: CodingKeys.self)
                quote = try box.decode(String.self, forKey: .quote)
                lookup = try box.decodeIfPresent(String.self, forKey: .lookup).flatMap { $0.isEmpty ? nil : $0 }
                file = try lookup == nil ? box.decode(String.self, forKey: .file) : box.decodeIfPresent(String.self, forKey: .file) ?? ""
                line = try lookup == nil ? box.decode(Int.self, forKey: .line) : box.decodeIfPresent(Int.self, forKey: .line) ?? 0
            }
            /// What the saved evidence calls the place: a file, or "lookup:L2".
            var place: String { lookup.map { Evidence.lookupPlace($0) } ?? file }
        }
        public var id: String
        public var text: String
        public var status: ClaimStatus
        public var evidence: [Quote]
    }
    public struct Change: Codable, Sendable, Hashable {
        public enum Area: String, Codable, Sendable {
            case screen, api, table, report, email, approval, other
            public var label: String {
                switch self {
                case .screen: "Screens"
                case .api: "APIs"
                case .table: "Tables"
                case .report: "Reports"
                case .email: "Emails"
                case .approval: "Approvals"
                case .other: "Other"
                }
            }
        }
        public var area: Area
        public var text: String
        public var claims: [String]
    }
    public struct Option: Codable, Sendable, Hashable {
        public enum Risk: String, Codable, Sendable {
            case low, medium, high
            public var label: String { rawValue.capitalized + " risk" }
        }
        public var title: String
        public var steps: [String]
        public var risk: Risk
        public var riskWhy: String
        enum CodingKeys: String, CodingKey { case title, steps, risk, riskWhy = "risk_why" }
    }
    public struct Reply: Codable, Sendable, Hashable {
        public var english: String
        public var hinglish: String
        public func text(in language: ReplyLanguage) -> String { language == .english ? english : hinglish }
    }
    public struct DataChange: Codable, Sendable, Hashable {
        public var countQuery: String
        public var depends: [String]
        public var script: String
        public var expectedRows: String
        public var undoScript: String
        enum CodingKeys: String, CodingKey {
            case depends, script
            case countQuery = "count_query", expectedRows = "expected_rows", undoScript = "undo_script"
        }
    }
    public struct DataFinding: Codable, Sendable, Hashable {
        public var text: String
        /// The label of the look-up that shows it, such as "L1".
        public var lookup: String
        public init(text: String, lookup: String) { self.text = text; self.lookup = lookup }
    }
    public var oneLine: String
    public var claims: [ClaimDraft]
    public var today: [String]
    public var changes: [Change]
    public var options: [Option]
    public var test: [String]
    public var undo: [String]
    public var openQuestions: [String]
    public var reply: Reply
    public var dataChange: DataChange?
    /// What the project's database holds now. Nil in reports from before look-ups, and when no database is connected.
    public var data: [DataFinding]?
    enum CodingKeys: String, CodingKey {
        case claims, today, changes, options, test, undo, reply, data
        case oneLine = "one_line", openQuestions = "open_questions", dataChange = "data_change"
    }
}

public struct InvestigateOutput: Codable, Sendable, Hashable {
    public enum Outcome: String, Codable, Sendable { case report, questions, answer, lookups }
    public var outcome: Outcome
    public var questions: [QuestionDraft]?
    public var report: ReportBody?
    /// A reply to "Ask more" that leaves the report as it is.
    public var answer: String?
    /// One line worth adding to the project guide after a correction (SET-8).
    public var guideLine: String?
    public var lookups: [LookupDraft]?
    enum CodingKeys: String, CodingKey { case outcome, questions, report, answer, lookups, guideLine = "guide_line" }
}

public struct CheckOutput: Codable, Sendable, Hashable {
    public struct Item: Codable, Sendable, Hashable {
        public var claimID: String
        public var verdict: Verdict
        public var note: String
        public var evidence: [ReportBody.ClaimDraft.Quote]
        enum CodingKeys: String, CodingKey { case verdict, note, evidence, claimID = "claim_id" }
    }
    public var verdicts: [Item]
    /// Set instead of the verdicts.
    public var lookups: [LookupDraft]?
}

public struct FoundRequests: Codable, Sendable, Hashable {
    public struct Item: Codable, Sendable, Hashable {
        public var title: String
        public var summary: String
        public var quote: String
        public var line: Int
    }
    public var requests: [Item]
}

/// What the AI would change in a stretch of a transcript. `MishearingCheck` decides what's used.
public struct CorrectionOutput: Codable, Sendable, Hashable {
    public struct Change: Codable, Sendable, Hashable {
        /// Words copied from the line.
        public var heard: String
        public var meant: String
        public var sure: Bool
        public var why: String
    }
    public struct Fix: Codable, Sendable, Hashable {
        public var line: Int
        public var changes: [Change]
    }
    public struct Unclear: Codable, Sendable, Hashable {
        public var line: Int
        public var why: String
    }
    public var fixes: [Fix]
    public var unclear: [Unclear]
}

public struct ChangeOutput: Codable, Sendable, Hashable {
    public struct Command: Codable, Sendable, Hashable {
        public var command: String
        public var why: String
        public init(command: String, why: String) { self.command = command; self.why = why }
    }
    public var summary: String
    public var notes: [String]
    /// Commands the change needs. The app asks the user about each one, then runs it itself.
    public var commandsNeeded: [Command]
    public var pullRequestTitle: String
    public var pullRequestBody: String
    enum CodingKeys: String, CodingKey {
        case summary, notes
        case commandsNeeded = "commands_needed"
        case pullRequestTitle = "pull_request_title", pullRequestBody = "pull_request_body"
    }
}

public struct SetupOutput: Codable, Sendable, Hashable {
    public var guide: String
    public var questions: [QuestionDraft]
    public var checkCommands: [ChangeOutput.Command]
    public var words: [String]
    enum CodingKeys: String, CodingKey { case guide, questions, words, checkCommands = "check_commands" }
}
