import Foundation

/// A past request whose answer is known, kept to see whether a guide or skill really helps (SET-6, SET-7).
public struct ScoreCase: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var projectID: RowID
    public var title: String
    public var message: String
    /// Files, tables or screens a good report has to name.
    public var expected: [String]
    public var createdAt: Date
}

public struct ScoreResult: Codable, Sendable, Identifiable, Hashable {
    public enum Setup: String, Codable, Sendable, CaseIterable {
        case none, full
        public var label: String { self == .none ? "Without the guide" : "With the guide and skills" }
    }
    public var id: RowID
    public var caseID: RowID
    public var setup: Setup
    public var found: [String]
    public var score: Double
    public var createdAt: Date
}

struct Scoring: Sendable {
    let store: Store
    let paths: AppPaths
    let flow: RequestFlow

    func addCase(from id: RowID, expected: [String]) throws {
        guard let request = try store.request(id), let project = request.projectID else { throw AssistantError("That request no longer exists.") }
        let expected = expected.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        guard !expected.isEmpty else { throw AssistantError("Name at least one part that was really affected.") }
        let message = try store.sources(of: id).compactMap(\.text).joined(separator: "\n\n")
        try store.save(ScoreCase(id: newID(), projectID: project, title: request.title, message: message, expected: expected, createdAt: Date()))
    }

    /// Runs each case once without the guide and once with it.
    func run(_ project: Project) throws -> Int {
        let cases = try store.scoreCases(of: project.id)
        guard !cases.isEmpty else { throw AssistantError("Save a finished request as a test first.") }
        let folders = try flow.workingFolders(project)
        try store.write {
            for test in cases {
                for setup in ScoreResult.Setup.allCases {
                    let knowledge = setup == .full ? try flow.prompts.guide(project, stage: .investigate) : nil
                    let prompt = Prompts.join([
                        "# Task\n\(Prompts.reportTask)\n\nYou can't ask anything. Put what's missing under open_questions.", knowledge,
                        "# Client's words\n" + Prompts.marked("client-words", test.message)])
                    try store.insert(Run(
                        id: newID(), projectID: project.id, engine: flow.engine(for: project), stage: .score, attempt: 1,
                        state: .queued, priority: -1, spec: RunSpec(
                            access: .readProject, conversation: .oneOff, workingFolder: folders[0],
                            extraFolders: Array(folders.dropFirst()), prompt: prompt,
                            rebuildPrompt: "\(test.id) \(setup.rawValue)", rules: Prompts.rules,
                            schema: Schemas.investigate(questionsLeft: 0, mayAnswer: false), maxTurns: 200, timeout: 2400,
                            blockedFiles: project.blockedFiles), queuedAt: Date()))
                }
            }
        }
        return cases.count * 2
    }

    func finish(_ run: Run, _ outcome: RunOutcome) throws {
        try store.write {
            var ended = run
            ended.endedAt = Date()
            switch outcome {
            case .answer(let text):
                ended.state = .succeeded
                let label = (run.spec.rebuildPrompt ?? "").split(separator: " ").map(String.init)
                if label.count == 2, let setup = ScoreResult.Setup(rawValue: label[1]),
                   let test = try store.scoreCase(label[0]) {
                    let found = Self.found(test.expected, in: text)
                    try store.save(ScoreResult(id: newID(), caseID: test.id, setup: setup, found: found,
                                               score: Double(found.count) / Double(max(1, test.expected.count)), createdAt: Date()))
                }
            case .failed(let failure): ended.state = .failed; ended.failure = failure
            case .stopped: ended.state = .cancelled
            }
            try store.update(ended)
        }
    }

    static func found(_ expected: [String], in report: String) -> [String] {
        func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let text = plain(report)
        return expected.filter { !plain($0).isEmpty && text.contains(plain($0)) }
    }
}

extension Store {
    public func scoreCases(of project: RowID) throws -> [ScoreCase] {
        try database.query("SELECT * FROM score_case WHERE project_id = ? ORDER BY created_at", [.text(project)]).map(Self.scoreCase)
    }
    func scoreCase(_ id: RowID) throws -> ScoreCase? {
        try database.query("SELECT * FROM score_case WHERE id = ?", [.text(id)]).first.map(Self.scoreCase)
    }
    private static func scoreCase(_ row: DBRow) throws -> ScoreCase {
        ScoreCase(id: try row.text("id"), projectID: try row.text("project_id"), title: try row.text("title"),
                  message: try row.text("message"), expected: try row.json("expected_json") ?? [], createdAt: row.date("created_at") ?? Date())
    }
    func save(_ test: ScoreCase) throws {
        try write {
            try database.run("INSERT INTO score_case (id, project_id, title, message, expected_json, created_at) VALUES (?,?,?,?,?,?)",
                             [.text(test.id), .text(test.projectID), .text(test.title), .text(test.message),
                              .text(try JSON.encode(test.expected)), DBValue(test.createdAt)])
        }
    }
    func deleteScoreCase(_ id: RowID) throws { try write { try database.run("DELETE FROM score_case WHERE id = ?", [.text(id)]) } }
    public func scoreResults(of test: RowID) throws -> [ScoreResult] {
        try database.query("SELECT * FROM score_result WHERE case_id = ? ORDER BY created_at DESC, rowid DESC", [.text(test)]).map { row in
            ScoreResult(id: try row.text("id"), caseID: test, setup: try row.required("setup"), found: try row.json("found_json") ?? [],
                        score: row.double("score") ?? 0, createdAt: row.date("created_at") ?? Date())
        }
    }
    func save(_ result: ScoreResult) throws {
        try write {
            try database.run("INSERT INTO score_result (id, case_id, setup, found_json, score, created_at) VALUES (?,?,?,?,?,?)",
                             [.text(result.id), .text(result.caseID), .text(result.setup.rawValue), .text(try JSON.encode(result.found)),
                              .double(result.score), DBValue(result.createdAt)])
        }
    }
}
