import Foundation

/// A command the change needs, waiting for the user. The approval covers these exact words (ATT-8).
public struct CommandRequest: Codable, Sendable, Hashable {
    public var changeID: RowID
    public var command: String
    public var why: String
    public var folder: String
}

/// Makes an approved change on its own branch, in its own working copy. The AI only edits files there. Every
/// command is run by the app, and only the ones the user approved.
struct ChangeFlow: Sendable {
    static func allPassed(_ count: Int) -> String {
        switch count {
        case 1: "The check passed."
        case 2: "Both checks passed."
        default: "All \(count) checks passed."
        }
    }

    let store: Store
    let paths: AppPaths
    let flow: RequestFlow
    let center: RunCenter
    let live: LiveBoard
    let checks = CheckRunner()

    // MARK: Starting

    func start(_ id: RowID) async throws {
        guard let request = try store.request(id), let project = try request.projectID.flatMap({ try store.project($0) }) else {
            throw AssistantError("That request no longer exists.")
        }
        guard request.state == .approved else { throw AssistantError("Approve an option first.") }
        guard flow.engine(for: project) == .claudeCode else {
            throw AssistantError("Changes run with Claude Code for now, because Codex can't be kept from running commands. "
                                 + "Set this project to Claude to make the change here.")
        }
        guard let report = try store.reports(of: id).last,
              let approval = try store.decisions(of: id).last(where: { $0.kind == .approve }), approval.reportID == report.id,
              let option = approval.option, report.body.options.indices.contains(option) else {
            throw AssistantError("Approve an option first.")
        }
        let folder = try await repository(for: report, project)
        let changeID = newID()
        let branch = "assistant/\(Self.slug(request.title))-\(changeID.prefix(4))"
        let worktree = paths.worktrees.appendingPathComponent(changeID, isDirectory: true)
        let head = try await Git.run(["rev-parse", "HEAD"], in: folder)
        guard head.succeeded else { throw AssistantError("\(folder.lastPathComponent) has no commits yet, so there's nothing to branch from.") }
        let base = head.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let change = CodeChange(id: changeID, requestID: id, folder: folder.path, branch: branch, worktree: worktree.path,
                                baseCommit: base, state: .editing, checks: [], createdAt: Date(), updatedAt: Date())
        let made = try await Git.run(["worktree", "add", "-b", branch, worktree.path, base], in: folder, timeout: 900)
        guard made.succeeded else {
            await removeWorktree(change, deletingBranch: true)
            throw AssistantError("Git couldn't make a working copy. \(made.errors.suffix(300))")
        }
        do {
            try store.write {
                try store.save(change)
                try flow.move(id, to: .changing, note: branch)
                try flow.enqueue(.change, for: request, project,
                                 prompt: flow.prompts.change(request, project, report: report, option: report.body.options[option]),
                                 rules: Prompts.changeRules, schema: Schemas.change, access: .editCopy, folder: worktree.path)
            }
        } catch {
            await removeWorktree(change, deletingBranch: true)
            throw error
        }
        await center.kick()
    }

    /// The repository most of the report's evidence is in, or the project's main one.
    private func repository(for report: Report, _ project: Project) async throws -> URL {
        let folders = try flow.workingFolders(project).map { URL(fileURLWithPath: $0, isDirectory: true) }
        let files = report.body.claims.flatMap(\.evidence).map(\.file)
        let ranked = folders.enumerated().map { index, folder in
            let checker = EvidenceChecker(folders: [folder])
            return (folder, files.filter { checker.resolve($0) != nil }.count, index)
        }.sorted { ($0.1, -$0.2) > ($1.1, -$1.2) }
        for (folder, _, _) in ranked {
            if let top = try? await Git.run(["rev-parse", "--show-toplevel"], in: folder), top.succeeded {
                return URL(fileURLWithPath: top.output.trimmingCharacters(in: .whitespacesAndNewlines), isDirectory: true)
            }
        }
        throw AssistantError("\(project.name) isn't a Git repository, so the app can't make the change on a branch.")
    }

    static func slug(_ title: String) -> String {
        let words = title.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "-" }
        let slug = String(words).split(separator: "-").prefix(6).joined(separator: "-")
        return slug.isEmpty ? "change" : slug
    }

    // MARK: Results

    /// The user decides on a command by reading it, so it has to be all there to read: one line, with no invisible
    /// letters that hide or turn around a part of it.
    static func problem(with commands: [ChangeOutput.Command]) -> String? {
        let isPlain = commands.allSatisfy { item in
            !item.command.trimmingCharacters(in: .whitespaces).isEmpty && item.command.count <= 500 && item.command.unicodeScalars.allSatisfy {
                switch $0.properties.generalCategory {
                case .control, .format, .lineSeparator, .paragraphSeparator, .privateUse, .unassigned: false
                default: true
                }
            }
        }
        return isPlain ? nil : "Each command has to be one line of at most 500 plain characters."
    }

    func finish(_ run: Run, _ outcome: RunOutcome) throws {
        guard case .answer(let text) = outcome, let id = run.requestID, let change = try store.changes(of: id).last,
              change.state == .editing, change.worktree == run.spec.workingFolder else { return try flow.finish(run, outcome) }
        let output = try JSON.decode(ChangeOutput.self, from: text)
        try store.write {
            var ended = run
            ended.state = .succeeded; ended.result = text; ended.endedAt = Date()
            try store.update(ended)
            var updated = change
            updated.summary = output
            try store.save(updated)
            guard let request = try store.request(id), request.state == .changing else { return }
            try askAboutCommands(updated, request, run: run)
        }
        try runChecksIfReady(change.id)
    }

    /// One item for each command nobody has decided on yet.
    private func askAboutCommands(_ change: CodeChange, _ request: Request, run: Run?) throws {
        for command in change.summary?.commandsNeeded ?? [] where try store.isAllowed(command.command, in: change.id) == nil {
            let payload = CommandRequest(changeID: change.id, command: command.command, why: command.why, folder: change.worktree)
            try flow.open(.permission, request, run: run, need: "Run this command in the separate copy: \(command.command)",
                          why: command.why, payload: try JSON.encode(payload),
                          key: "command:\(change.id):\(sha256(Data(command.command.utf8)))")
        }
    }

    /// Records the answer for one exact command, then goes on once every command has one.
    func decide(_ item: RowID, allow: Bool) throws {
        let id = try store.write { () -> RowID in
            guard let open = try store.item(item), open.kind == .permission else { throw AssistantError("That was already decided.") }
            let asked = try JSON.decode(CommandRequest.self, from: open.payload)
            try store.allow(asked.command, allow, in: asked.changeID)
            try store.close(item)
            return asked.changeID
        }
        try runChecksIfReady(id)
    }

    /// Goes on with what a clean quit left waiting.
    func resumeAtLaunch() {
        for change in (try? store.changes(in: .editing)) ?? [] { try? runChecksIfReady(change.id) }
    }

    /// Starts the commands and checks once every command has an answer. The move from editing to checking is
    /// saved in the same step as the test for it, so two answers at once can't start them twice.
    private func runChecksIfReady(_ id: RowID) throws {
        let isReady = try store.write { () -> Bool in
            guard checks.takesWork, var change = try store.change(id), change.state == .editing, let summary = change.summary,
                  try store.request(change.requestID)?.state == .changing, try store.openRun(of: change.requestID) == nil,
                  try summary.commandsNeeded.allSatisfy({ try store.isAllowed($0.command, in: id) != nil }) else { return false }
            change.state = .checking
            change.checks = []
            try store.save(change)
            return true
        }
        if isReady, !checks.start(id, { await runCommands(id) }) { try? leaveChecking(id) }
    }

    private func leaveChecking(_ id: RowID) throws {
        try store.write {
            guard var change = try store.change(id), change.state == .checking else { return }
            change.state = .editing
            try store.save(change)
        }
    }

    /// Runs the approved commands, saves the change, then runs the project's own checks. Tells the AI once when
    /// something failed.
    private func runCommands(_ id: RowID) async {
        live.begin(id)
        defer { live.end(id) }
        do {
            guard var change = try store.change(id), let request = try store.request(change.requestID),
                  request.state == .changing, let project = try request.projectID.flatMap({ try store.project($0) }) else {
                return try leaveChecking(id)
            }
            // Stops here when the copy isn't what it was, before any command runs in it.
            _ = try await gitInCopy(["rev-parse", "HEAD"], change)
            let asked = (change.summary?.commandsNeeded ?? []).map(\.command)
            let refused = try asked.filter { try store.isAllowed($0, in: id) == false }
            for command in try asked.filter({ try store.isAllowed($0, in: id) == true }) { try await run(command, for: &change) }
            // Saved before the checks, so files that a test run leaves behind don't end up in the change.
            try await commit(change, mustHoldSomething: refused.isEmpty && change.checks.allSatisfy(\.passed))
            for command in project.checkCommands { try await run(command, for: &change) }
            try await tidy(change)

            let failed = change.checks.filter { !$0.passed }
            if !failed.isEmpty || !refused.isEmpty, try triesSinceAsked(request.id) < 2 {
                let note = failed.map { "`\($0.command)` failed with code \($0.exitCode):\n\n\(Prompts.marked("output", String($0.output.suffix(6000))))" }
                    + refused.map { "The developer did not allow `\($0)`. Finish without it." }
                try queueAgain(change, request, project, note: "The app ran the project's checks.\n\n" + note.joined(separator: "\n\n")
                               + "\n\nFix what your change caused. If a failure was there before, say so in notes and leave it.")
                return await center.kick()
            }
            guard await commitCount(change) != 0 else { throw AssistantError("The run finished without changing any file.") }
            try store.write {
                try flow.move(request.id, to: .changeReady)
                change.state = .ready
                try store.save(change)
                try flow.open(.change, request, run: nil, need: "The change is ready on its own branch.",
                              why: change.checks.isEmpty ? "No checks are set up for this project, so nothing was tested."
                                  : failed.isEmpty ? Self.allPassed(change.checks.count)
                                  : "\(failed.count) of \(change.checks.count) checks failed.")
            }
        } catch {
            try? leaveChecking(id)
            // Stopped by the user or by a quit. Whoever stopped it has said what happens next.
            if Task.isCancelled || error is CancellationError { return }
            try? store.write {
                guard let change = try store.change(id), let request = try store.request(change.requestID),
                      request.state == .changing else { return }
                try flow.stick(request, error.localizedDescription, failure: nil)
            }
        }
    }

    private func run(_ command: String, for change: inout CodeChange) async throws {
        if change.checks.contains(where: { $0.command == command }) { return }
        try Task.checkCancellation()
        live.activity("Running \(command)", of: change.id)
        // A login shell, because projects need the user's own node, python and so on. nvm and its like are often set up
        // only for interactive shells, so the folders to look in come from one of those. Keys in the app's environment
        // never reach it. The command is passed exactly as it was approved.
        var environment = RunEnvironment.base(), script = command
        if let folders = await ShellPath.folders() {
            environment["PA_FOLDERS"] = folders
            script = "PATH=\"$PA_FOLDERS\"; unset PA_FOLDERS\n" + command
        }
        let result = try await Command.run("/bin/zsh", ["-lc", script], folder: URL(fileURLWithPath: change.worktree),
                                           environment: environment, timeout: 1800, joinsErrors: true, endsLeftovers: true)
        try Task.checkCancellation()
        change.checks.append(CheckResult(command: command, exitCode: result.exitCode, output: String(result.output.suffix(60_000)),
                                         seconds: result.seconds))
        try store.save(change)
    }

    /// How many times the AI has finished since the user last asked for something.
    private func triesSinceAsked(_ id: RowID) throws -> Int {
        let asked = try store.timeline(of: id).last { $0.kind == RequestState.changing.rawValue }?.createdAt ?? .distantPast
        return try store.runs(of: id).filter { $0.stage == .change && $0.state == .succeeded && $0.queuedAt >= asked }.count
    }

    private func queueAgain(_ change: CodeChange, _ request: Request, _ project: Project, note: String) throws {
        try store.write {
            var editing = change
            editing.state = .editing
            try store.save(editing)
            let session = try store.session(of: request.id, purpose: "change")
            let first = try store.runs(of: request.id).first { $0.stage == .change && $0.spec.workingFolder == change.worktree }
            let task = first.map { $0.spec.rebuildPrompt ?? $0.spec.prompt }
            let whole = Prompts.join([
                task, Prompts.section("Already done in this working copy", change.summary?.summary ?? ""),
                Prompts.section("What's needed now", note)])
            let isSame = session?.workingFolder == change.worktree
            try flow.enqueue(.change, for: request, project, conversation: isSame ? session.map { .resume($0.externalID) } : nil,
                             prompt: isSame ? "# What's needed now\n\(note)\n\nThen return the complete result again." : whole, rebuild: whole,
                             rules: Prompts.changeRules, schema: Schemas.change, access: .editCopy, folder: change.worktree, priority: 2)
        }
    }

    // MARK: What the user decides

    func latest(_ id: RowID) throws -> (CodeChange, Request, Project) {
        guard let request = try store.request(id), let project = try request.projectID.flatMap({ try store.project($0) }),
              let change = try store.changes(of: id).last, change.state != .dropped, change.state != .merged else {
            throw AssistantError("This request has no change to work on.")
        }
        return (change, request, project)
    }

    func askForFix(_ id: RowID, note: String) async throws {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { throw AssistantError("Say what should be different.") }
        try store.write {
            let (change, request, project) = try latest(id)
            try flow.move(id, to: .changing, note: note)
            try store.closeItems(of: id, as: "resolved")
            try queueAgain(change, request, project, note: note)
        }
        await center.kick()
    }

    /// Goes on from the step that stopped: the checks when the AI was done, or else the editing.
    func retry(_ id: RowID) async throws {
        let (found, _, _) = try latest(id)
        await checks.stop(found.id)
        let hasWork = await holdsWork(found)
        try store.write {
            let (current, request, project) = try latest(id)
            var change = current
            guard try store.openRun(of: id) == nil else { throw AssistantError("The last step is still stopping. Try again in a moment.") }
            try flow.move(id, to: .changing, note: "try again")
            try store.closeItems(of: id, as: "resolved")
            let lastRun = try store.runs(of: id).last { $0.stage == .change }
            let isDone = change.summary != nil && lastRun?.state == .succeeded
            guard hasWork, isDone else {
                return try queueAgain(change, request, project, note: "Carry on from where you stopped and finish the approved change.")
            }
            change.state = .editing
            try store.save(change)
            try askAboutCommands(change, request, run: nil)
        }
        try runChecksIfReady(found.id)
        await center.kick()
    }

    /// Throws the branch and its working copy away. The approval stays.
    func drop(_ id: RowID) async throws {
        let (found, _, _) = try latest(id)
        await stopWork(on: id)
        await removeWorktree(found, deletingBranch: true)
        try store.write {
            let (current, request, _) = try latest(id)
            var change = current
            change.state = .dropped
            try store.save(change)
            try store.closeItems(of: id, as: "resolved")
            if request.state == .stuck, request.resumeState == .changing { try flow.move(id, to: .changing) }
            if try store.request(id).map({ $0.state == .changing || $0.state == .changeReady }) == true {
                try flow.move(id, to: .approved, note: "change dropped")
            }
        }
    }

    func markMerged(_ id: RowID) async throws {
        let merged = try store.write { () -> CodeChange in
            var change = try latest(id).0
            guard change.state == .ready || change.state == .pushed else { throw AssistantError("The change isn't ready yet.") }
            change.state = .merged
            try store.save(change)
            try flow.markDone(id)
            return change
        }
        await removeWorktree(merged, deletingBranch: false)
    }

    func isChecking(_ id: RowID) -> Bool { ((try? store.changes(of: id)) ?? []).contains { checks.isRunning($0.id) } }
    func stopChecks(of id: RowID) async { for change in (try? store.changes(of: id)) ?? [] { await checks.stop(change.id) } }

    /// Stops the run and the checks of a request, and waits until neither can touch the working copy.
    func stopWork(on id: RowID) async {
        if let run = (try? store.openRun(of: id)) ?? nil { await center.stopAndWait(run.id) }
        await stopChecks(of: id)
    }

    /// Takes the working copies of a closed request away. A branch that holds work stays in the repository.
    func clearAway(_ id: RowID, dropping: Bool) async {
        await stopWork(on: id)
        for var change in (try? store.changes(of: id)) ?? [] where change.state != .dropped && change.state != .merged {
            let commits = await commitCount(change)
            await removeWorktree(change, deletingBranch: commits == 0)
            guard dropping else { continue }
            change.state = .dropped
            try? store.save(change)
        }
    }
}

extension Store {
    public func changes(of request: RowID) throws -> [CodeChange] {
        try database.query("SELECT * FROM code_change WHERE request_id = ? ORDER BY created_at, rowid", [.text(request)]).map(Self.change)
    }
    func change(_ id: RowID) throws -> CodeChange? {
        try database.query("SELECT * FROM code_change WHERE id = ?", [.text(id)]).first.map(Self.change)
    }
    func changes(in state: CodeChange.State) throws -> [CodeChange] {
        try database.query("SELECT * FROM code_change WHERE state = ?", [.text(state.rawValue)]).map(Self.change)
    }
    func save(_ change: CodeChange) throws {
        try write {
            try database.run("""
                INSERT INTO code_change (id, request_id, folder, branch, worktree, base_commit, state, summary_json, checks_json,
                  pull_request_url, created_at, updated_at) VALUES (?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT (id) DO UPDATE SET state = excluded.state, summary_json = excluded.summary_json,
                  checks_json = excluded.checks_json, pull_request_url = excluded.pull_request_url, updated_at = excluded.updated_at
                """, [
                .text(change.id), .text(change.requestID), .text(change.folder), .text(change.branch), .text(change.worktree),
                .text(change.baseCommit), .text(change.state.rawValue), DBValue(try change.summary.map(JSON.encode)),
                .text(try JSON.encode(change.checks)), DBValue(change.pullRequestURL), DBValue(change.createdAt), DBValue(Date())
            ])
        }
    }
    private static func change(_ row: DBRow) throws -> CodeChange {
        CodeChange(
            id: try row.text("id"), requestID: try row.text("request_id"), folder: try row.text("folder"),
            branch: try row.text("branch"), worktree: try row.text("worktree"), baseCommit: try row.text("base_commit"),
            state: try row.required("state"), summary: try row.json("summary_json"), checks: try row.json("checks_json") ?? [],
            pullRequestURL: row.string("pull_request_url"), createdAt: row.date("created_at") ?? Date(),
            updatedAt: row.date("updated_at") ?? Date())
    }

    /// Nil when the user hasn't decided on these exact words yet.
    func isAllowed(_ command: String, in change: RowID) throws -> Bool? {
        try database.query("SELECT allowed FROM command_approval WHERE change_id = ? AND sha256 = ? ORDER BY created_at DESC, rowid DESC LIMIT 1",
                           [.text(change), .text(sha256(Data(command.utf8)))]).first.map { $0.bool("allowed") }
    }
    func allow(_ command: String, _ allowed: Bool, in change: RowID) throws {
        try database.run("INSERT INTO command_approval (id, change_id, command, sha256, allowed, created_at) VALUES (?,?,?,?,?,?)",
                         [.text(newID()), .text(change), .text(command), .text(sha256(Data(command.utf8))), DBValue(allowed), DBValue(Date())])
    }
}
