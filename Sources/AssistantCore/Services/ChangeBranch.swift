import Foundation

/// The Git side of a change: its working copy, its commit, what it changed and the pull request.
extension ChangeFlow {
    func url(_ path: String) -> URL { URL(fileURLWithPath: path, isDirectory: true) }

    func commitCount(_ change: CodeChange) async -> Int? {
        guard let count = try? await Git.run(["rev-list", "--count", "\(change.baseCommit)..\(change.branch)"], in: url(change.folder)),
              count.succeeded else { return nil }
        return Int(count.output.trimmingCharacters(in: .whitespacesAndNewlines))
    }
    func holdsWork(_ change: CodeChange) async -> Bool {
        if (await commitCount(change) ?? 0) > 0 { return true }
        return (try? await Git.run(["status", "--porcelain"], in: url(change.worktree)))?.output.isEmpty == false
    }

    /// One commit for each change, made again after a fix unless the branch was already pushed.
    func commit(_ change: CodeChange, mustHoldSomething: Bool) async throws {
        let folder = url(change.worktree)
        let added = try await Git.run(["add", "-A"], in: folder)
        guard added.succeeded else { throw AssistantError("Git couldn't save the change. \(added.errors.suffix(300))") }
        // 0: nothing to save. 1: something.
        let staged = try await Git.run(["diff", "--cached", "--quiet"], in: folder)
        let commits = await commitCount(change) ?? 0
        if staged.succeeded {
            if commits > 0 || !mustHoldSomething { return }
            throw AssistantError("The run finished without changing any file.")
        }
        let isPushed = try await Git.run(["rev-parse", "--verify", "--quiet", "refs/remotes/origin/\(change.branch)"], in: folder).succeeded
        let title = change.summary?.pullRequestTitle.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        // Signing could ask for a passphrase, and nobody is there to type it.
        var arguments = ["commit", "--no-gpg-sign", "-m", title.isEmpty ? "Change from Person Assistant" : title,
                         "-m", change.summary?.summary ?? ""]
        if commits == 1 && !isPushed { arguments.append("--amend") }
        let made = try await Git.run(arguments, in: folder)
        guard made.succeeded else { throw AssistantError("Git couldn't save the change. \((made.errors + made.output).suffix(300))") }
    }

    /// Puts the working copy back to what was saved, without the files the checks left. Ignored ones, such as
    /// installed packages, stay.
    func tidy(_ change: CodeChange) async throws {
        _ = try await Git.run(["reset", "--hard", "--quiet"], in: url(change.worktree))
        _ = try await Git.run(["clean", "-fdq"], in: url(change.worktree))
    }

    func diff(_ change: CodeChange) async throws -> [FileDiff] {
        guard change.state != .dropped else { throw AssistantError("This change was thrown away.") }
        // Once it's saved, the branch is what counts. It's also still there when the working copy is gone.
        let isSaved = change.state == .ready || change.state == .pushed || change.state == .merged
        let result = try await Git.run(
            ["-c", "core.quotePath=false", "diff", "--no-color", "--no-ext-diff", "--no-textconv", "--find-renames",
             "--src-prefix=a/", "--dst-prefix=b/", change.baseCommit] + (isSaved ? [change.branch, "--"] : ["--"]),
            in: url(isSaved ? change.folder : change.worktree))
        guard result.succeeded else { throw AssistantError("The changes couldn't be read. \(result.errors.suffix(300))") }
        return FileDiff.parse(result.output)
    }

    /// Pushes the branch and opens a pull request with the user's own GitHub sign-in. Never merges.
    func openPullRequest(_ id: RowID) async throws -> URL {
        var change = try latest(id).0
        guard change.state == .ready || change.state == .pushed else { throw AssistantError("The change isn't ready yet.") }
        let folder = url(change.worktree)
        let remote = try await Git.run(["remote", "get-url", "origin"], in: folder)
        guard remote.succeeded else { throw AssistantError("This repository has no remote named origin, so there's nowhere to push the branch.") }
        let pushed = try await Git.run(["push", "--set-upstream", "origin", change.branch], in: folder, timeout: 300, usesAgent: true)
        guard pushed.succeeded else { throw AssistantError("Git couldn't push the branch. \(pushed.errors.suffix(400))") }
        change.state = .pushed
        try store.save(change)

        var link: String?
        if let gh = await ShellPath.find("gh") {
            let made = try? await Command.run(
                gh.path, ["pr", "create", "--head", change.branch, "--title", change.summary?.pullRequestTitle ?? change.branch,
                          "--body", change.summary?.pullRequestBody ?? ""],
                folder: folder, environment: RunEnvironment.base(program: gh), timeout: 120)
            // Its error for a pull request that's already open names it too.
            link = made.flatMap { Self.pullRequestLink(in: $0.output + "\n" + $0.errors) }
        }
        link = link ?? Self.compareLink(remote: remote.output.trimmingCharacters(in: .whitespacesAndNewlines), branch: change.branch)
        guard let link, let url = URL(string: link) else {
            throw AssistantError("The branch \(change.branch) is pushed. Open the pull request on your Git host.")
        }
        change.pullRequestURL = link
        try store.save(change)
        return url
    }

    static func pullRequestLink(in text: String) -> String? {
        text.firstMatch(of: /https:\/\/[^\s\/]+\/[^\s]+\/pull\/\d+/).map { String($0.0) }
    }

    /// The page where the user can open the pull request by hand, without the gh program.
    static func compareLink(remote: String, branch: String) -> String? {
        var path = remote.hasSuffix(".git") ? String(remote.dropLast(4)) : remote
        if !path.contains("://"), let at = path.firstIndex(of: "@"), let colon = path[at...].firstIndex(of: ":") {
            path = "https://" + path[path.index(after: at)..<colon] + "/" + path[path.index(after: colon)...]
        }
        guard var parts = URLComponents(string: path), let scheme = parts.scheme, let host = parts.host else { return nil }
        if scheme == "ssh" { parts.scheme = "https"; parts.port = nil }
        guard parts.scheme == "https" else { return nil }
        parts.user = nil; parts.password = nil
        if host.contains("gitlab") {
            parts.path += "/-/merge_requests/new"
            parts.queryItems = [URLQueryItem(name: "merge_request[source_branch]", value: branch)]
        } else if host.contains("bitbucket") {
            parts.path += "/pull-requests/new"
            parts.queryItems = [URLQueryItem(name: "source", value: branch)]
        } else {
            parts.path += "/compare/\(branch)"
        }
        return parts.string
    }

    /// Only ever takes away a folder the app made itself.
    func removeWorktree(_ change: CodeChange, deletingBranch: Bool) async {
        let folder = url(change.folder)
        let own = paths.worktrees.resolvingSymlinksInPath().path + "/"
        guard url(change.worktree).resolvingSymlinksInPath().path.hasPrefix(own) else { return }
        _ = try? await Git.run(["worktree", "remove", "--force", change.worktree], in: folder)
        try? FileManager.default.removeItem(at: url(change.worktree))
        _ = try? await Git.run(["worktree", "prune"], in: folder)
        if deletingBranch { _ = try? await Git.run(["branch", "-D", change.branch], in: folder) }
    }
}
