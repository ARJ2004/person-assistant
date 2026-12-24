import CryptoKit
import Foundation

func sha256(_ data: Data) -> String { SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined() }

/// Moves requests from step to step. The only code that changes a request's state. Each move, its
/// attention item and the next run are saved in one transaction.
struct RequestFlow: Sendable {
    let store: Store
    let paths: AppPaths
    /// Nil only in tests of single parts.
    var databases: DatabaseFlow?
    var prompts: Prompts { Prompts(store: store, paths: paths) }

    // MARK: State

    func move(_ id: RowID, to state: RequestState, resume: RequestState? = nil, note: String = "") throws {
        guard let request = try store.request(id) else { throw AssistantError("That request no longer exists.") }
        guard request.state.canMove(to: state) else {
            throw AssistantError("This request is \(request.state.label.lowercased()), so that can't be done now.")
        }
        try store.setState(state, resume: resume, of: id)
        try store.log(state.rawValue, note, for: id)
    }

    private func load(_ id: RowID) throws -> (Request, Project) {
        guard let request = try store.request(id) else { throw AssistantError("That request no longer exists.") }
        guard let project = try request.projectID.flatMap({ try store.project($0) }) else {
            throw AssistantError("Choose a project for this request first.")
        }
        return (request, project)
    }

    func questionsLeft(_ request: RowID) throws -> Int { max(0, 3 - (try store.questions(of: request).count)) }

    // MARK: Queueing steps

    func engine(for project: Project) -> EngineID { project.engine ?? store.appSettings().engine }

    /// The project's folders, primary first. Throws when one has moved, because a run without it would be wrong.
    func workingFolders(_ project: Project) throws -> [String] {
        let folders = try store.folders(of: project.id)
        guard !folders.isEmpty else { throw AssistantError("\(project.name) has no folder. Add one in its settings.") }
        for folder in folders {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
                throw AssistantError("The folder \(folder.name) has moved or been renamed. Choose it again in the settings of \(project.name).")
            }
        }
        return folders.map(\.path)
    }

    func enqueue(_ stage: Stage, for request: Request, _ project: Project, conversation: ConversationMode? = nil,
                 prompt: String, rebuild: String? = nil, rules givenRules: String = Prompts.rules, schema: String,
                 access: Access = .readProject, folder: String? = nil, priority: Int = 0) throws {
        var rules = givenRules
        let limits: (turns: Int, minutes: Double) = switch stage {
        case .sort: (4, 3)
        case .gather: (60, 20)
        case .brief: (25, 8)
        case .investigate: (200, 60)
        case .check: (120, 30)
        case .change: (250, 60)
        default: (60, 15)
        }
        let engine = engine(for: project)
        var folders = access == .nothing ? [paths.empty.path] : try workingFolders(project)
        if let folder { folders = [folder] }
        let material = paths.material(of: request.id)
        if access == .readProject, FileManager.default.fileExists(atPath: material.path) { folders.append(material.path) }
        let mayLook = DatabaseFlow.stages.contains(stage) && access == .readProject && databases?.isConnected(project.id) == true
        if mayLook, let link = try databases?.link(of: project.id) { try addDatabase(link, to: &folders, &rules, isChat: false) }

        let mode = conversation ?? (stage == .sort ? .oneOff : .new(newID()))
        var sessionID: RowID?
        switch mode {
        case .oneOff: break
        case .new(let external):
            let session = EngineSession(id: newID(), ownerID: request.id, engine: engine, externalID: external,
                                        purpose: Self.purpose(of: stage), workingFolder: folders[0], createdAt: Date())
            try store.insert(session)
            sessionID = session.id
        case .resume(let external):
            sessionID = try store.sessions(of: request.id).last { $0.externalID == external }?.id
        }
        let images = try store.sources(of: request.id).filter { $0.kind == .image }.compactMap(\.readablePath)
            .map { paths.absolute($0).path }
        var spec = RunSpec(
            access: access, conversation: mode, workingFolder: folders[0], extraFolders: Array(folders.dropFirst()),
            prompt: prompt, rebuildPrompt: rebuild, rules: rules, schema: schema,
            model: stage == .sort && engine == .claudeCode ? "haiku" : nil, maxTurns: limits.turns,
            timeout: limits.minutes * 60, blockedFiles: project.blockedFiles,
            images: stage == .gather || stage == .investigate ? images : [])
        if mayLook { spec.lookupRoundsLeft = DatabaseFlow.mostRounds }
        try store.insert(Run(
            id: newID(), requestID: request.id, projectID: project.id, sessionID: sessionID, engine: engine,
            stage: stage, attempt: 1, state: .queued, priority: priority, spec: spec, queuedAt: Date()))
    }

    /// Lets a run read the list of tables, and tells it how to ask for look-ups.
    func addDatabase(_ link: DatabaseLink, to folders: inout [String], _ rules: inout String, isChat: Bool) throws {
        let tables = paths.tables(of: link.projectID)
        if FileManager.default.fileExists(atPath: tables.path) { folders.append(tables.path) }
        rules += "\n\n" + prompts.databaseRules(link.projectID, link.kind, isChat: isChat)
    }

    /// The form of a step's answer. `mayLook` is false in the last round of look-ups.
    private func schema(for stage: Stage, _ request: RowID, _ project: RowID, mayAnswer: Bool = false, mayLook: Bool = true) throws -> String {
        let isConnected = databases?.isConnected(project) == true, left = try questionsLeft(request)
        let withLookups = try isConnected || !store.lookups(of: request).isEmpty
        return switch stage {
        case .gather: Schemas.gather(questionsLeft: left, mayLook: isConnected && mayLook)
        case .check: Schemas.checking(withLookups: withLookups, mayLook: isConnected && mayLook)
        default: Schemas.investigate(questionsLeft: left, mayAnswer: mayAnswer, withLookups: withLookups, mayLook: isConnected && mayLook)
        }
    }

    private static func purpose(of stage: Stage) -> String {
        switch stage {
        case .gather, .brief: "prepare"
        case .check: "check"
        case .change: "change"
        default: "investigate"
        }
    }

    /// Continues the newest conversation for a purpose, if it was with the same engine and in the same folder.
    private func continuing(_ purpose: String, of request: RowID, _ project: Project) throws -> ConversationMode? {
        guard let session = try store.session(of: request, purpose: purpose), session.engine == engine(for: project),
              try workingFolders(project).first == session.workingFolder else { return nil }
        return .resume(session.externalID)
    }

    // MARK: Steps

    func start(_ id: RowID) throws {
        try store.write {
            let (request, project) = try load(id)
            guard request.state == .draft else { throw AssistantError("This request has already started.") }
            guard !(try store.sources(of: id).isEmpty) else { throw AssistantError("Paste a message or add a file first.") }
            _ = try workingFolders(project)
            try move(id, to: .preparing)
            try store.index(id)
            try prompts.keepLongMessage(of: id)
            if request.type == nil || request.title.isEmpty {
                try enqueue(.sort, for: request, project, prompt: prompts.sort(request), schema: Schemas.sort, access: .nothing)
            } else {
                try queueGather(request, project)
            }
        }
    }

    private func queueGather(_ request: Request, _ project: Project) throws {
        let left = try questionsLeft(request.id)
        try enqueue(.gather, for: request, project, prompt: prompts.gather(request, project, questionsLeft: left),
                    schema: schema(for: .gather, request.id, project.id))
    }

    private func queueBrief(_ request: Request, _ project: Project, priority: Int = 0) throws {
        let conversation = try continuing("prepare", of: request.id, project)
        let whole = try prompts.brief(request, project, continuing: false)
        try enqueue(.brief, for: request, project, conversation: conversation,
                    prompt: conversation == nil ? whole : prompts.brief(request, project, continuing: true),
                    rebuild: whole, schema: Schemas.brief, priority: priority)
    }

    private func queueInvestigation(_ request: Request, _ project: Project, brief: Brief) throws {
        let left = try questionsLeft(request.id)
        try enqueue(.investigate, for: request, project,
                    prompt: prompts.investigate(request, project, brief: brief, questionsLeft: left),
                    schema: schema(for: .investigate, request.id, project.id))
    }

    private func acceptedBrief(_ id: RowID) throws -> Brief {
        guard let brief = try store.briefs(of: id).last(where: { $0.acceptedAt != nil }) else {
            throw AssistantError("This request has no accepted brief yet.")
        }
        return brief
    }

    private func continueInvestigation(_ request: Request, _ project: Project, instruction: String, mayAnswer: Bool,
                                       priority: Int) throws {
        let brief = try acceptedBrief(request.id)
        let whole = try prompts.rebuilt(request, project, brief: brief, instruction: instruction)
        let conversation = try continuing("investigate", of: request.id, project)
        try enqueue(.investigate, for: request, project, conversation: conversation,
                    prompt: conversation == nil ? whole : instruction, rebuild: whole,
                    schema: schema(for: .investigate, request.id, project.id, mayAnswer: mayAnswer),
                    priority: priority)
    }

    /// Takes a finished report up again, now that a database is connected.
    func lookIntoDatabase(_ id: RowID) throws {
        try store.write {
            let (request, project) = try load(id)
            guard databases?.isConnected(project.id) == true else { throw AssistantError("Connect the project's database first.") }
            guard request.state == .reportReady, try !store.reports(of: id).isEmpty else { throw AssistantError("Only a report that's ready can be looked into again.") }
            try move(id, to: .investigating, note: "database connected")
            try store.closeItems(of: id, as: "resolved")
            try continueInvestigation(request, project, instruction: Prompts.join([prompts.lookIntoDatabase(), Prompts.dataTask]), mayAnswer: false, priority: 2)
        }
    }

    // MARK: What the user decides

    func answer(_ item: RowID, with replies: [RowID: (AnswerKind, String)]) throws {
        try store.write {
            guard let open = try store.item(item), open.kind == .question, let id = open.requestID else {
                throw AssistantError("These questions were already answered.")
            }
            let (request, project) = try load(id)
            for question in try store.questions(ofItem: item) {
                guard let (kind, text) = replies[question.id] else { throw AssistantError("Answer every question first.") }
                let words = kind == .youDecide ? question.suggestion : text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !words.isEmpty else { throw AssistantError("Answer every question first.") }
                if kind != .youDecide, let secret = SecretFinder.find(in: words) {
                    throw AssistantError("An answer looks like it holds \(secret). Take it out first.")
                }
                try store.answer(question.id, kind: kind, text: words)
            }
            try store.close(item)
            let back = request.resumeState ?? .preparing
            try move(id, to: back, note: "answers")
            try store.index(id)
            if back == .investigating {
                try continueInvestigation(request, project, instruction: prompts.continueAfterAnswers(request),
                                          mayAnswer: false, priority: 2)
            } else {
                try queueBrief(request, project, priority: 2)
            }
        }
    }

    func acceptBrief(_ id: RowID, edited body: BriefBody?) throws {
        try store.write {
            let (request, project) = try load(id)
            guard let latest = try store.briefs(of: id).last else { throw AssistantError("There's no brief yet.") }
            guard try store.openRun(of: id) == nil else { throw AssistantError("This request is still being worked on.") }
            if let body, body != latest.body {
                try store.addBrief(body, byUser: true, accepted: true, to: id)
            } else {
                try store.acceptBrief(latest.id)
            }
            try move(id, to: .investigating, note: body == nil || body == latest.body ? "" : "brief edited")
            try store.closeItems(of: id, as: "resolved")
            try queueInvestigation(request, project, brief: acceptedBrief(id))
        }
    }

    func decide(_ kind: DecisionKind, on id: RowID, option: Int? = nil, note: String = "", shown: String) throws {
        try store.write {
            let (request, project) = try load(id)
            guard let report = try store.reports(of: id).last else { throw AssistantError("There's no report yet.") }
            // An approval covers exactly what was on the screen.
            guard report.sha256 == shown else { throw AssistantError("The report has changed. Read the new version first.") }
            let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
            switch kind {
            case .approve:
                guard let option, report.body.options.indices.contains(option) else {
                    throw AssistantError("Choose the option you approve.")
                }
                try move(id, to: .approved, note: report.body.options[option].title)
            case .decline: try move(id, to: .declined, note: note)
            case .takeBack:
                try move(id, to: .reportReady, note: "approval taken back")
                try openReportItem(request, report)
            case .done: try move(id, to: .done)
            case .change:
                guard !note.isEmpty else { throw AssistantError("Say what should be different.") }
                try move(id, to: .investigating, note: note)
                try continueInvestigation(request, project, instruction: prompts.revise(note), mayAnswer: false, priority: 2)
            case .askMore:
                guard !note.isEmpty else { throw AssistantError("Type your question first.") }
                try move(id, to: .investigating, note: note)
                try store.addFollowUp(note, to: id)
                try continueInvestigation(request, project, instruction: prompts.askMore(note), mayAnswer: true, priority: 2)
            }
            try store.insert(Decision(id: newID(), requestID: id, reportID: report.id, kind: kind, option: option,
                                      note: note, createdAt: Date()), shown: shown)
            if kind != .takeBack { try store.closeItems(of: id, as: "resolved") }
        }
    }

    /// Marks an approved or changed request as done.
    func markDone(_ id: RowID) throws {
        try store.write {
            try move(id, to: .done)
            try store.closeItems(of: id, as: "resolved")
        }
    }

    func cancel(_ id: RowID) throws -> RowID? {
        try store.write {
            let open = try store.openRun(of: id)
            try move(id, to: .cancelled)
            try store.closeItems(of: id)
            return open?.id
        }
    }

    /// Stops the current step. The request waits until the user tries again.
    func pause(_ id: RowID, hasChecks: Bool) throws -> RowID? {
        try store.write {
            let open = try store.openRun(of: id)
            guard let request = try store.request(id), request.state.isWorking, open != nil || hasChecks else { return nil }
            try stick(request, "You stopped it. Everything found so far is saved.", failure: nil, blocks: false)
            return open?.id
        }
    }

    /// Runs the step that failed or was stopped once more.
    func retry(_ id: RowID) throws {
        try store.write {
            let (request, project) = try load(id)
            guard request.state == .stuck else { throw AssistantError("This request isn't stuck.") }
            _ = try workingFolders(project)
            guard try store.openRun(of: id) == nil else {
                throw AssistantError("The last step is still stopping. Try again in a moment.")
            }
            let back = request.resumeState ?? .preparing
            guard let last = try store.runs(of: id).last(where: { $0.stage != .change }) else {
                try move(id, to: .preparing)
                try store.closeItems(of: id, as: "resolved")
                return try queueGather(request, project)
            }
            try move(id, to: back, note: "try again")
            try store.closeItems(of: id, as: "resolved")
            if last.spec.waitsForLookups == true {
                // It was stopped while the database was being asked.
                var again = last
                again.id = newID(); again.state = .queued; again.failure = nil; again.result = nil
                again.queuedAt = Date(); again.startedAt = nil; again.endedAt = nil
                try store.insert(again)
                return try store.moveLookups(from: last.id, to: again.id)
            }
            switch last.stage {
            case .sort:
                try enqueue(.sort, for: request, project, prompt: prompts.sort(request), schema: Schemas.sort, access: .nothing)
            case .gather: try queueGather(request, project)
            case .brief: try queueBrief(request, project)
            case .check:
                if let report = try store.reports(of: id).last { try queueCheck(request, project, report) }
            default:
                let left = try questionsLeft(id), isFirst = try store.reports(of: id).isEmpty
                let whole = isFirst ? try prompts.investigate(request, project, brief: acceptedBrief(id), questionsLeft: left)
                    : last.spec.rebuildPrompt ?? last.spec.prompt
                let conversation = Self.isWorthContinuing(after: last.failure) ? try continuing("investigate", of: id, project) : nil
                try enqueue(.investigate, for: request, project, conversation: conversation,
                            prompt: conversation == nil ? whole : last.spec.promptToCarryOn, rebuild: whole,
                            schema: schema(for: .investigate, id, project.id,
                                           mayAnswer: !isFirst && store.followUps(of: id).contains { $0.answer == nil }))
            }
        }
    }

    /// After a stop or a crash, what was read so far is worth keeping. After a bad answer, a fresh start does better.
    private static func isWorthContinuing(after failure: RunFailure?) -> Bool {
        switch failure {
        case nil, .crashed, .timedOut, .serviceBusy, .turnLimit, .other: true
        default: false
        }
    }

    /// A request that should be working, with nothing running and nothing waiting on the user, can't go on by
    /// itself. That should never happen, so the user gets a button instead of a request that waits for ever.
    func settleStrays() throws {
        for id in try store.requests(states: [.preparing, .investigating, .changing], limit: 10_000).map(\.id) {
            try store.write {
                guard let request = try store.request(id), request.state.isWorking, try store.openRun(of: id) == nil,
                      try !store.attention().contains(where: { $0.requestID == id }),
                      try !store.changes(of: id).contains(where: { $0.state == .checking }) else { return }
                try stick(request, "The app was closed before the next step could start.", failure: nil)
            }
        }
    }

    func setType(_ type: RequestType, of id: RowID) throws {
        try store.write {
            guard var request = try store.request(id) else { return }
            request.type = type
            try store.updateDetails(request)
        }
    }

    // MARK: Results

    func finish(_ run: Run, _ outcome: RunOutcome) throws {
        guard let id = run.requestID else { return }
        // Files are compared before the transaction, so a slow disk never holds up the rest of the app.
        let checker = try compareFiles(of: run, outcome)
        try store.write {
            var ended = run
            ended.endedAt = Date()
            switch outcome {
            case .stopped: ended.state = .cancelled; try store.stopLookups(ofRun: run.id)
            case .failed(let failure): ended.state = .failed; ended.failure = failure; try store.stopLookups(ofRun: run.id)
            case .answer(let text): ended.state = .succeeded; ended.result = text
            }
            try store.update(ended)
            // The user may have stopped, cancelled or deleted it while it was finishing.
            guard let request = try store.request(id), request.state.isWorking else { return }
            switch outcome {
            case .stopped: break
            case .failed(let failure): try stick(request, Wording.runProblem(failure), failure: failure)
            case .answer(let text): try apply(run, text, to: request, checker)
            }
        }
    }

    private func compareFiles(of run: Run, _ outcome: RunOutcome) throws -> EvidenceChecker {
        // A statement can also be about a sheet the client sent.
        let checker = EvidenceChecker(folders: try (run.projectID.map { try store.folders(of: $0).map(\.url) } ?? [])
                                      + (run.requestID.map { [paths.material(of: $0)] } ?? []),
                                      lookups: try run.requestID.map { try store.lookups(of: $0) } ?? [])
        guard case .answer(let text) = outcome else { return checker }
        switch run.stage {
        case .investigate:
            return checker.comparing(try JSON.decode(InvestigateOutput.self, from: text).report?.claims.flatMap(\.evidence) ?? [])
        case .check: return checker.comparing(try JSON.decode(CheckOutput.self, from: text).verdicts.flatMap(\.evidence))
        default: return checker
        }
    }

    /// Checks an answer against the app's own rules. The message goes back to the AI once, so it says what to fix.
    func problem(with text: String, of run: Run) -> String? {
        do {
            let asked = try Self.lookups(in: text, of: run)
            if !asked.isEmpty {
                if (run.spec.lookupRoundsLeft ?? 0) == 0 {
                    // A result that's there as well is as good without them.
                    if try run.stage == .investigate || run.attempt < 2 && Self.isEmpty(text, of: run) { return "No look-ups are left. Finish with what you have." }
                } else {
                    return asked.contains { $0.sql.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ? "Each look-up needs its query in sql." : nil
                }
            }
            switch run.stage {
            case .sort: _ = try JSON.decode(SortOutput.self, from: text)
            case .gather:
                return Self.problem(with: try JSON.decode(GatherOutput.self, from: text).questions,
                                    left: try questionsLeft(run.requestID ?? ""))
            case .brief: _ = try JSON.decode(BriefBody.self, from: text)
            case .investigate:
                let output = try JSON.decode(InvestigateOutput.self, from: text)
                switch output.outcome {
                case .lookups: return "The outcome is lookups, but there are none."
                case .questions:
                    let questions = output.questions ?? []
                    if questions.isEmpty { return "The outcome is questions, but there are none." }
                    return Self.problem(with: questions, left: try questionsLeft(run.requestID ?? ""))
                case .answer:
                    if (output.answer ?? "").isEmpty { return "The outcome is answer, but it's empty." }
                    if try !store.followUps(of: run.requestID ?? "").contains(where: { $0.answer == nil }) {
                        return "Nothing was asked, so the outcome has to be report."
                    }
                case .report:
                    guard let report = output.report else { return "The outcome is report, but there's no report." }
                    let found = try store.lookups(of: run.requestID ?? "").filter { $0.state == .done }.map(\.label)
                    return Self.problem(with: report, lookups: found)
                }
            case .check: _ = try JSON.decode(CheckOutput.self, from: text)
            default: break
            }
            return nil
        } catch { return "It didn't fit the required form." }
    }

    private static func problem(with questions: [QuestionDraft], left: Int) -> String? {
        if questions.count > left { return "It asks \(questions.count) questions, but only \(left) are left." }
        if questions.contains(where: { $0.choices.count < 2 }) { return "Each question needs at least two choices." }
        if questions.contains(where: { $0.suggestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            return "Each question needs a suggestion."
        }
        return nil
    }

    /// What an answer asks to have looked up. Empty when it's a result.
    private static func lookups(in text: String, of run: Run) throws -> [LookupDraft] {
        switch run.stage {
        case .gather: return try JSON.decode(GatherOutput.self, from: text).lookups ?? []
        case .check: return try JSON.decode(CheckOutput.self, from: text).lookups ?? []
        case .investigate:
            let output = try JSON.decode(InvestigateOutput.self, from: text)
            return output.outcome == .lookups ? output.lookups ?? [] : []
        default: return []
        }
    }
    private static func isEmpty(_ text: String, of run: Run) throws -> Bool {
        run.stage == .check ? try JSON.decode(CheckOutput.self, from: text).verdicts.isEmpty : try JSON.decode(GatherOutput.self, from: text).places.isEmpty
    }

    private static func problem(with report: ReportBody, lookups: [String]) -> String? {
        let ids = report.claims.map(\.id)
        if Set(ids).count != ids.count { return "Two claims have the same id." }
        let used = report.today + report.changes.flatMap(\.claims) + (report.dataChange?.depends ?? [])
        if let missing = used.first(where: { !ids.contains($0) }) { return "It uses the claim id \(missing), which isn't in claims." }
        if let bare = report.claims.first(where: { $0.status == .found && $0.evidence.isEmpty }) {
            return "Claim \(bare.id) is marked found but has no quote."
        }
        if let wrong = (report.claims.flatMap(\.evidence).compactMap(\.lookup) + (report.data ?? []).map(\.lookup)).first(where: { !lookups.contains($0) }) {
            return "It names the look-up \(wrong), which brought nothing back. " + (lookups.isEmpty ? "There are none." : "There are \(lookups.joined(separator: ", ")).")
        }
        if report.options.isEmpty { return "It has no options." }
        return nil
    }

    private func apply(_ run: Run, _ text: String, to original: Request, _ checker: EvidenceChecker) throws {
        var request = original
        guard let project = try request.projectID.flatMap({ try store.project($0) }) else { return }
        if run.spec.lookupRoundsLeft ?? 0 > 0 {
            let asked = try Self.lookups(in: text, of: run)
            if !asked.isEmpty { return try look(asked, for: request, project, after: run) }
        }
        switch run.stage {
        case .sort:
            let output = try JSON.decode(SortOutput.self, from: text)
            if request.type == nil { request.type = output.type }
            if request.title.isEmpty { request.title = String(output.title.prefix(100)) }
            try store.updateDetails(request)
            try store.index(request.id)
            try queueGather(request, project)

        case .gather:
            let output = try JSON.decode(GatherOutput.self, from: text)
            request.context = output
            request.context?.lookups = nil
            try store.updateDetails(request)
            try databases?.askOnce(project.id)
            if output.questions.isEmpty {
                try queueBrief(request, project)
            } else {
                try ask(output.questions, about: request, from: run)
            }

        case .brief:
            let body = try JSON.decode(BriefBody.self, from: text)
            let skips = request.type == .question && project.skipBriefForQuestions
            try store.addBrief(body, byUser: false, accepted: skips, to: request.id)
            if skips {
                try move(request.id, to: .investigating, note: "brief skipped for a question")
                try queueInvestigation(request, project, brief: acceptedBrief(request.id))
            } else {
                let guesses = body.background.filter { $0.status == .guess }.count
                try open(.brief, request, run: run, need: "Check the brief before the investigation starts.",
                         why: guesses == 0 ? "It has no guesses." : guesses == 1
                             ? "It has one guess. A wrong guess would send the investigation the wrong way."
                             : "It has \(guesses) guesses. A wrong guess would send the investigation the wrong way.")
            }

        case .investigate:
            let output = try JSON.decode(InvestigateOutput.self, from: text)
            if let line = output.guideLine?.trimmingCharacters(in: .whitespacesAndNewlines), !line.isEmpty {
                try suggest(line, for: project)
            }
            switch output.outcome {
            case .lookups: throw AssistantError("No look-ups are left.")
            case .questions: try ask(output.questions ?? [], about: request, from: run)
            case .answer:
                try store.answerFollowUps(output.answer ?? "", of: request.id)
                try move(request.id, to: .reportReady, note: "question answered")
                if let report = try store.reports(of: request.id).last { try openReportItem(request, report, answered: true) }
            case .report:
                guard let body = output.report else { return }
                if let answer = output.answer, !answer.isEmpty { try store.answerFollowUps(answer, of: request.id) }
                try save(body, for: request, project, run: run, checker)
            }

        case .check:
            let output = try JSON.decode(CheckOutput.self, from: text)
            guard let report = try store.reports(of: request.id).last else { return }
            for claim in try store.claims(of: report.id) {
                try store.update(checker.judge(claim, with: output.verdicts.first { $0.claimID == claim.key }))
            }
            try store.markChecked(report.id)
            try move(request.id, to: .reportReady)
            try openReportItem(request, report)

        default: break
        }
    }

    /// Saves what a step wants to know from the database, and the run that goes on with it. The run asks the database when
    /// its turn comes, so a restart in between loses nothing.
    private func look(_ asked: [LookupDraft], for request: Request, _ project: Project, after run: Run) throws {
        let left = (run.spec.lookupRoundsLeft ?? 1) - 1
        let mayAnswer = try store.followUps(of: request.id).contains { $0.answer == nil }
        let schema = try schema(for: run.stage, request.id, project.id, mayAnswer: mayAnswer, mayLook: left > 0)
        let next = try goingOn(run, schema: schema, left: left)
        try store.insert(next)
        try store.insert(Array(asked.prefix(DatabaseFlow.mostInARound)), for: next, project: project.id)
    }

    /// The same conversation, once more. What it's told is filled in when the look-ups are done.
    func goingOn(_ run: Run, schema: String?, left: Int, soFar: String = "") throws -> Run {
        guard let session = try run.sessionID.flatMap({ try store.session($0) }) else { throw AssistantError("The conversation couldn't be continued.") }
        var next = run
        next.id = newID(); next.attempt = 1; next.state = .queued; next.priority = run.priority + 1
        next.result = nil; next.failure = nil; next.pid = nil; next.pidStartedAt = nil
        next.queuedAt = Date(); next.startedAt = nil; next.endedAt = nil
        next.spec.conversation = .resume(session.externalID)
        next.spec.rebuildPrompt = Prompts.join([run.spec.rebuildPrompt ?? run.spec.prompt, soFar])
        next.spec.prompt = ""
        next.spec.schema = schema
        next.spec.images = []
        next.spec.lookupRoundsLeft = left
        next.spec.waitsForLookups = true
        return next
    }

    private func save(_ body: ReportBody, for request: Request, _ project: Project, run: Run, _ checker: EvidenceChecker) throws {
        let report = Report(
            id: newID(), requestID: request.id, briefID: try acceptedBrief(request.id).id,
            version: (try store.reports(of: request.id).last?.version ?? 0) + 1, body: body,
            sha256: sha256(Data(try JSON.encode(body).utf8)), codeState: run.codeState, createdAt: Date())
        let claims = body.claims.map { draft in
            checker.checked(Claim(
                id: newID(), reportID: report.id, key: draft.id, text: draft.text, status: draft.status,
                verdict: .unchecked, note: "",
                evidence: draft.evidence.map { Evidence(file: $0.place, line: $0.line, quote: $0.quote, fromCheck: false) }))
        }
        try store.insert(report, claims: claims)
        // A new report that came from "Ask more" without an answer still settles the question.
        try store.answerFollowUps("The report was updated to answer this.", of: request.id)
        try store.index(request.id)
        try queueCheck(request, project, report)
    }

    private func queueCheck(_ request: Request, _ project: Project, _ report: Report) throws {
        let claims = try store.claims(of: report.id).filter { $0.status == .found }
        guard !claims.isEmpty else {
            let checker = EvidenceChecker(folders: [])
            for claim in try store.claims(of: report.id) { try store.update(checker.judge(claim, with: nil)) }
            try store.markChecked(report.id)
            try move(request.id, to: .reportReady)
            return try openReportItem(request, report)
        }
        try enqueue(.check, for: request, project, prompt: try prompts.check(claims, project, request: request.id),
                    schema: schema(for: .check, request.id, project.id), priority: 1)
    }

    // MARK: Attention

    private func ask(_ drafts: [QuestionDraft], about request: Request, from run: Run) throws {
        let first = drafts[0]
        let need = drafts.count == 1 ? first.text : "\(drafts.count == 2 ? "Two" : "Three") questions, starting with: \(first.text)"
        let item = try open(.question, request, run: run, need: need, why: first.depends)
        let asked = try store.questions(of: request.id).count
        for (index, draft) in drafts.enumerated() {
            try store.insert(Question(
                id: newID(), itemID: item, requestID: request.id, number: asked + index + 1, text: draft.text,
                depends: draft.depends, choices: draft.choices, suggestion: draft.suggestion))
        }
        try move(request.id, to: .needsAnswers, resume: request.state, note: need)
    }

    private func openReportItem(_ request: Request, _ report: Report, answered: Bool = false) throws {
        let unsure = try store.claims(of: report.id).filter { $0.verdict != .confirmed && $0.status == .found }.count
        try open(.report, request, run: nil,
                 need: answered ? "Your question is answered. The report is the same." : report.body.oneLine,
                 why: unsure == 0 ? "Every statement was confirmed." : unsure == 1
                     ? "One statement is not confirmed." : "\(unsure) statements are not confirmed.")
    }

    @discardableResult
    func open(_ kind: AttentionKind, _ request: Request, run: Run?, need: String, why: String, payload: String = "{}",
              blocks: Bool? = nil, key: String? = nil) throws -> RowID {
        try store.open(AttentionItem(
            id: newID(), requestID: request.id, projectID: request.projectID, runID: run?.id, kind: kind, need: need,
            why: why, blocksWork: blocks ?? kind.blocksWork, payload: payload,
            dedupeKey: key ?? "\(kind.rawValue):\(request.id)", createdAt: Date()))
    }

    func stick(_ request: Request, _ words: String, failure: RunFailure?, blocks: Bool = true) throws {
        try move(request.id, to: .stuck, resume: request.state, note: words)
        try open(.stuck, request, run: nil, need: words, why: "What was found so far is saved.",
                 payload: failure.map { (try? JSON.encode($0)) ?? "{}" } ?? "{}", blocks: blocks)
    }

    /// A correction that could help every later request (SET-8). The user decides whether it goes in.
    private func suggest(_ line: String, for project: Project) throws {
        try store.open(AttentionItem(
            id: newID(), projectID: project.id, kind: .guide, need: "Add this line to the guide of \(project.name)?",
            why: line, blocksWork: false, payload: try JSON.encode(["line": line]),
            dedupeKey: "guide-line:\(project.id):\(sha256(Data(line.utf8)).prefix(12))", createdAt: Date()))
    }
}
