import Foundation

/// A command the change needs, waiting for the user. The approval covers these exact words (ATT-8).
public struct CommandRequest: Codable, Sendable, Hashable {
    public var changeID: RowID
    public var command: String
    public var why: String
    public var folder: String
}

/// Another open request that touches the same files, or an earlier "no" that reads like this one (CHG-5).
public struct Clash: Sendable, Hashable, Identifiable {
    public var requestID: RowID
    public var title: String
    public var files: [String]
    public var wasDeclined: Bool
    public var id: RowID { requestID }
}

/// Makes an approved change on its own branch, in its own working copy. The AI only edits files there. Every
/// command is run by the app, and only the ones the user approved.
struct ChangeFlow: Sendable {
    let store: Store
    let paths: AppPaths
    let flow: RequestFlow
    let center: RunCenter
    let live: LiveBoard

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
              let option = try store.decisions(of: id).last(where: { $0.kind == .approve })?.option,
              report.body.options.indices.contains(option) else { throw AssistantError("Approve an option first.") }
        let folder = try await repository(for: report, project)
        let changeID = newID()
        let branch = "assistant/\(Self.slug(request.title))-\(changeID.prefix(4))"
        let worktree = paths.worktrees.appendingPathComponent(changeID, isDirectory: true)
        let head = try await Git.run(["rev-parse", "HEAD"], in: folder)
        guard head.succeeded else { throw AssistantError("\(folder.lastPathComponent) has no commits yet, so there's nothing to branch from.") }
        let base = head.output.trimmingCharacters(in: .whitespacesAndNewlines)
        let made = try await Git.run(["worktree", "add", "-b", branch, worktree.path, base], in: folder, timeout: 180)
        guard made.succeeded else { throw AssistantError("Git couldn't make a working copy. \(made.errors.suffix(300))") }

        let change = CodeChange(id: changeID, requestID: id, folder: folder.path, branch: branch, worktree: worktree.path,
                                baseCommit: base, state: .editing, checks: [], createdAt: Date(), updatedAt: Date())
        do {
            try store.write {
                try store.save(change)
                try flow.move(id, to: .changing, note: branch)
                try flow.enqueue(.change, for: request, project,
                                 prompt: flow.prompts.change(request, project, report: report, option: report.body.options[option]),
                                 rules: Prompts.changeRules, schema: Schemas.change, access: .editCopy, folder: worktree.path)
            }
        } catch {
            await Self.removeWorktree(change)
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

    func finish(_ run: Run, _ outcome: RunOutcome) async throws {
        guard let id = run.requestID, let change = try store.changes(of: id).last, change.state == .editing else {
            return try flow.finish(run, outcome)
        }
        guard case .answer(let text) = outcome else { return try flow.finish(run, outcome) }
        let output = try JSON.decode(ChangeOutput.self, from: text)
        let waiting = try store.write { () -> Bool in
            var ended = run
            ended.state = .succeeded; ended.result = text; ended.endedAt = Date()
            try store.update(ended)
            guard let request = try store.request(id), request.state == .changing else { return true }
            var updated = change
            updated.summary = output
            try store.save(updated)
            let undecided = try output.commandsNeeded.filter { try store.isAllowed($0.command, in: change.id) == nil }
            for command in undecided {
                let payload = CommandRequest(changeID: change.id, command: command.command, why: command.why, folder: change.worktree)
                try flow.open(.permission, request, run: run, need: "Run this command in the separate copy: \(command.command)",
                              why: command.why, payload: try JSON.encode(payload),
                              key: "command:\(change.id):\(sha256(Data(command.command.utf8)))")
            }
            return !undecided.isEmpty
        }
        if !waiting { await runCommands(change.id) }
    }

    /// Records the answer for one exact command, then goes on once every command has one.
    func decide(_ item: RowID, allow: Bool) async throws {
        guard let open = try store.item(item), open.kind == .permission else { throw AssistantError("That was already decided.") }
        let asked = try JSON.decode(CommandRequest.self, from: open.payload)
        try store.write {
            try store.allow(asked.command, allow, in: asked.changeID)
            try store.close(item)
        }
        guard let change = try store.change(asked.changeID), change.state == .editing else { return }
        let commands = change.summary?.commandsNeeded ?? []
        if try commands.allSatisfy({ try store.isAllowed($0.command, in: change.id) != nil }) { await runCommands(change.id) }
    }

    /// Runs the approved commands, then the project's own checks. Tells the AI once when something failed.
    private func runCommands(_ id: RowID) async {
        do {
            guard var change = try store.change(id), let request = try store.request(change.requestID),
                  request.state == .changing, let project = try request.projectID.flatMap({ try store.project($0) }) else { return }
            let commands = try (change.summary?.commandsNeeded ?? []).filter { try store.isAllowed($0.command, in: id) == true }.map(\.command)
            let refused = try (change.summary?.commandsNeeded ?? []).filter { try store.isAllowed($0.command, in: id) == false }.map(\.command)
            change.state = .checking
            change.checks = []
            try store.save(change)
            live.begin(id)
            defer { live.end(id) }
            for command in commands + project.checkCommands where !change.checks.contains(where: { $0.command == command }) {
                live.activity("Running \(command)", of: id)
                let result = try await Self.shell(command, in: change.worktree)
                change.checks.append(result)
                try store.save(change)
                guard try store.request(request.id)?.state == .changing else { return }
            }
            let failed = change.checks.filter { !$0.passed }
            let fixes = try store.runs(of: request.id).filter { $0.stage == .change && $0.state == .succeeded }.count
            if fixes < 2, !failed.isEmpty || !refused.isEmpty {
                var note = failed.map { "`\($0.command)` failed with code \($0.exitCode):\n\n\(Prompts.marked("output", String($0.output.suffix(6000))))" }
                note += refused.map { "The developer did not allow `\($0)`. Finish without it." }
                return try await again(change, request, project, note: "The app ran the project's checks.\n\n" + note.joined(separator: "\n\n")
                                       + "\n\nFix what your change caused. If a failure was there before, say so in notes and leave it.")
            }
            try await commit(change)
            try store.write {
                change.state = .ready
                try store.save(change)
                try flow.move(request.id, to: .changeReady)
                try flow.open(.change, request, run: nil, need: "The change is ready on its own branch.",
                              why: change.checks.isEmpty ? "No checks are set up for this project, so nothing was tested."
                                  : failed.isEmpty ? "All \(change.checks.count) checks passed."
                                  : "\(failed.count) of \(change.checks.count) checks failed.")
            }
        } catch {
            if let change = try? store.change(id), let request = try? store.request(change.requestID), request.state == .changing {
                try? store.write { try flow.stick(request, error.localizedDescription, failure: nil) }
            }
        }
    }

    /// A login shell, because projects need the user's own node, python and so on. Keys in the app's
    /// environment never reach it.
    private static func shell(_ command: String, in folder: String) async throws -> CheckResult {
        let result = try await Command.run("/bin/zsh", ["-lc", command + " 2>&1"], folder: URL(fileURLWithPath: folder), timeout: 1800)
        return CheckResult(command: command, exitCode: result.exitCode,
                           output: String((result.output + result.errors).suffix(60_000)), seconds: result.seconds)
    }

    private func again(_ change: CodeChange, _ request: Request, _ project: Project, note: String) async throws {
        try store.write {
            var editing = change
            editing.state = .editing
            try store.save(editing)
            guard let session = try store.session(of: request.id, purpose: "change"),
                  let first = try store.runs(of: request.id).first(where: { $0.stage == .change && $0.spec.workingFolder == change.worktree }) else {
                throw AssistantError("The conversation for this change is gone.")
            }
            let whole = (first.spec.rebuildPrompt ?? first.spec.prompt) + "\n\n# Already done in this working copy\n"
                + (change.summary?.summary ?? "") + "\n\n# What's needed now\n" + note
            try flow.enqueue(.change, for: request, project, conversation: .resume(session.externalID),
                             prompt: "# What's needed now\n\(note)\n\nThen return the complete result again.", rebuild: whole,
                             rules: Prompts.changeRules, schema: Schemas.change, access: .editCopy, folder: change.worktree, priority: 2)
        }
        await center.kick()
    }

    // MARK: What the user decides

    func askForFix(_ id: RowID, note: String) async throws {
        let note = note.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !note.isEmpty else { throw AssistantError("Say what should be different.") }
        guard let request = try store.request(id), let project = try request.projectID.flatMap({ try store.project($0) }),
              let change = try store.changes(of: id).last else { throw AssistantError("There's no change to fix.") }
        try store.write {
            try flow.move(id, to: .changing, note: note)
            try store.closeItems(of: id, as: "resolved")
        }
        try await again(change, request, project, note: note)
    }

    func retry(_ id: RowID) async throws {
        guard let request = try store.request(id), let project = try request.projectID.flatMap({ try store.project($0) }),
              let change = try store.changes(of: id).last else { throw AssistantError("There's no change to continue.") }
        try store.write {
            try flow.move(id, to: .changing, note: "try again")
            try store.closeItems(of: id, as: "resolved")
        }
        try await again(change, request, project, note: "Carry on from where you stopped and finish the approved change.")
    }

    /// Throws the branch and its working copy away. The approval stays.
    func drop(_ id: RowID) async throws {
        guard var change = try store.changes(of: id).last, let request = try store.request(id) else { return }
        if let run = try store.openRun(of: id) { await center.stop(run.id) }
        await Self.removeWorktree(change, deletingBranch: true)
        try store.write {
            change.state = .dropped
            try store.save(change)
            try store.closeItems(of: id, as: "resolved")
            if request.state == .stuck { try flow.move(id, to: .changing) }
            try flow.move(id, to: .approved, note: "change dropped")
        }
    }

    func markMerged(_ id: RowID) async throws {
        guard var change = try store.changes(of: id).last else { return }
        await Self.removeWorktree(change)
        change.state = .merged
        try store.save(change)
        try flow.markDone(id)
    }

    // MARK: The branch

    private func commit(_ change: CodeChange) async throws {
        let folder = URL(fileURLWithPath: change.worktree, isDirectory: true)
        _ = try await Git.run(["add", "-A"], in: folder)
        let status = try await Git.run(["status", "--porcelain"], in: folder)
        guard !status.output.isEmpty else {
            let ahead = try await Git.run(["rev-list", "--count", "\(change.baseCommit)..HEAD"], in: folder)
            if ahead.output.trimmingCharacters(in: .whitespacesAndNewlines) != "0" { return }
            throw AssistantError("The run finished without changing any file.")
        }
        let title = change.summary?.pullRequestTitle ?? "Change from Person Assistant"
        let made = try await Git.run(["commit", "-m", title, "-m", change.summary?.summary ?? ""], in: folder)
        guard made.succeeded else { throw AssistantError("Git couldn't save the change. \((made.errors + made.output).suffix(300))") }
    }

    func diff(_ change: CodeChange) async throws -> [FileDiff] {
        let folder = URL(fileURLWithPath: change.worktree, isDirectory: true)
        let result = try await Git.run(["diff", "--no-color", "--no-ext-diff", "--find-renames", change.baseCommit], in: folder)
        guard result.succeeded else { throw AssistantError("The changes couldn't be read. \(result.errors.suffix(300))") }
        return FileDiff.parse(result.output)
    }

    /// Pushes the branch and opens a pull request with the user's own GitHub sign-in. Never merges.
    func openPullRequest(_ id: RowID) async throws -> URL {
        guard var change = try store.changes(of: id).last, change.state == .ready || change.state == .pushed else {
            throw AssistantError("The change isn't ready yet.")
        }
        let folder = URL(fileURLWithPath: change.worktree, isDirectory: true)
        let remote = try await Git.run(["remote", "get-url", "origin"], in: folder)
        guard remote.succeeded else { throw AssistantError("This repository has no remote named origin, so there's nowhere to push the branch.") }
        let pushed = try await Git.run(["push", "--set-upstream", "origin", change.branch], in: folder, timeout: 300)
        guard pushed.succeeded else { throw AssistantError("Git couldn't push the branch. \(pushed.errors.suffix(400))") }
        change.state = .pushed
        try store.save(change)

        var link: String?
        if let gh = await ShellPath.find("gh") {
            let made = try await Command.run(
                gh.path, ["pr", "create", "--head", change.branch, "--title", change.summary?.pullRequestTitle ?? change.branch,
                          "--body", change.summary?.pullRequestBody ?? ""],
                folder: folder, environment: RunEnvironment.base(program: gh), timeout: 120)
            link = (made.output + made.errors).split(whereSeparator: \.isWhitespace).map(String.init).first { $0.hasPrefix("https://") }
        }
        link = link ?? Self.compareLink(remote: remote.output.trimmingCharacters(in: .whitespacesAndNewlines), branch: change.branch)
        guard let link, let url = URL(string: link) else {
            throw AssistantError("The branch \(change.branch) is pushed. Open the pull request on your Git host.")
        }
        change.pullRequestURL = link
        try store.save(change)
        return url
    }

    /// The page where the user can open the pull request by hand, without the gh program.
    static func compareLink(remote: String, branch: String) -> String? {
        var path = remote.hasSuffix(".git") ? String(remote.dropLast(4)) : remote
        if path.hasPrefix("git@"), let colon = path.firstIndex(of: ":") {
            path = "https://" + path[path.index(path.startIndex, offsetBy: 4)..<colon] + "/" + path[path.index(after: colon)...]
        }
        guard var parts = URLComponents(string: path), parts.scheme == "https", let host = parts.host else { return nil }
        parts.user = nil; parts.password = nil
        parts.path += host.contains("gitlab") ? "/-/merge_requests/new" : "/compare/\(branch)"
        if host.contains("gitlab") { parts.queryItems = [URLQueryItem(name: "merge_request[source_branch]", value: branch)] }
        return parts.string
    }

    static func removeWorktree(_ change: CodeChange, deletingBranch: Bool = false) async {
        let folder = URL(fileURLWithPath: change.folder, isDirectory: true)
        _ = try? await Git.run(["worktree", "remove", "--force", change.worktree], in: folder)
        if deletingBranch { _ = try? await Git.run(["branch", "-D", change.branch], in: folder) }
    }

    // MARK: Clashes

    func clashes(of id: RowID) throws -> [Clash] {
        guard let request = try store.request(id), let project = request.projectID else { return [] }
        let files = try touchedFiles(by: id)
        let open = try store.requests(in: project, states: [.reportReady, .approved, .changing, .changeReady]).filter { $0.id != id }
        var result = try open.compactMap { other -> Clash? in
            let shared = files.intersection(try touchedFiles(by: other.id))
            return shared.isEmpty ? nil : Clash(requestID: other.id, title: other.title, files: shared.sorted(), wasDeclined: false)
        }
        result += try store.similar(to: request.title, project: project, excluding: id).prefix(3)
            .filter { $0.state == .declined }.map { Clash(requestID: $0.id, title: $0.title, files: [], wasDeclined: true) }
        return result
    }
    private func touchedFiles(by id: RowID) throws -> Set<String> {
        guard let report = try store.reports(of: id).last else { return [] }
        let claims = Dictionary(report.body.claims.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Only files the report says would change, not everything it read.
        return Set(report.body.changes.flatMap(\.claims).compactMap { claims[$0] }.flatMap(\.evidence).map(\.file))
    }
}

public struct FileDiff: Sendable, Hashable, Identifiable {
    public struct Line: Sendable, Hashable, Identifiable {
        public enum Kind: Sendable { case added, removed, same, heading }
        public var id: Int
        public var kind: Kind
        public var text: String
        public var number: Int?
    }
    public var path: String
    public var added: Int
    public var removed: Int
    public var lines: [Line]
    public var id: String { path }

    static func parse(_ text: String) -> [FileDiff] {
        var files: [FileDiff] = [], number = 0, old = 0, isInHunk = false
        for line in text.components(separatedBy: "\n") {
            if line.hasPrefix("diff --git ") {
                let path = line.components(separatedBy: " b/").last ?? line
                files.append(FileDiff(path: path, added: 0, removed: 0, lines: []))
                isInHunk = false
                continue
            }
            guard let index = files.indices.last else { continue }
            func add(_ kind: Line.Kind, _ text: String, _ number: Int?) {
                files[index].lines.append(Line(id: files[index].lines.count, kind: kind, text: text, number: number))
            }
            if line.hasPrefix("@@"), let match = line.firstMatch(of: /@@ -(\d+)(?:,\d+)? \+(\d+)/) {
                old = Int(match.1) ?? 0; number = Int(match.2) ?? 0
                isInHunk = true
                add(.heading, line, nil)
            } else if !isInHunk {
                if line.hasPrefix("Binary files") { add(.heading, "Binary file", nil) }
            } else if line.hasPrefix("+") {
                files[index].added += 1
                add(.added, String(line.dropFirst()), number); number += 1
            } else if line.hasPrefix("-") {
                files[index].removed += 1
                add(.removed, String(line.dropFirst()), old); old += 1
            } else if line.hasPrefix(" ") {
                add(.same, String(line.dropFirst()), number); number += 1; old += 1
            }
        }
        return files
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
