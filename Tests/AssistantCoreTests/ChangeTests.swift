@testable import AssistantCore
import XCTest

/// Making a change, with real git repositories.
final class ChangeTests: AppTestCase {
    private let edited = TestApp.orders + "\n    order.notify()\n"

    private func approved(_ steps: [TestApp.Step], checks: [String] = [], files: [String: String]? = nil, title: String = "Move orders") async throws -> (Project, RowID) {
        try app.play(Answers.steps(first: [.init(when: Answers.sortTask, answer: Answers.sort(title: title))] + steps))
        var project = try await app.addProject(files: files, git: true)
        project.checkCommands = checks
        try app.assistant.save(project)
        let id = try await app.reachReport(in: project)
        try await app.approve(id)
        return (project, id)
    }
    private func edit(_ content: String? = nil, commands: [String] = [], once: Bool? = nil, act: String? = nil, waitFor: String? = nil) -> TestApp.Step {
        .init(when: Answers.changeTask, answer: Answers.change(commands), act: act, waitFor: waitFor, edits: ["src/orders.py": content ?? edited], once: once)
    }
    private func latest(_ id: RowID) throws -> CodeChange { try XCTUnwrap(try app.store.changes(of: id).last) }
    private func folder(_ project: Project) throws -> URL { try XCTUnwrap(try app.store.folders(of: project.id).first).url }
    private func git(_ arguments: String..., in folder: URL) async throws -> String { try await Repository.run(arguments, in: folder) }
    private func exists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }

    func testFromApprovalToAMergedChange() async throws {
        let (project, id) = try await approved(
            [.init(when: Answers.changeTask, answer: Answers.change(), edits: ["src/orders.py": edited, "tests/नया test.py": "assert True\n"])],
            checks: ["test -f src/orders.py", "echo left > leftover.txt; echo changed >> src/orders.py"])
        let repository = try folder(project)
        try Data("mine\n".utf8).write(to: repository.appendingPathComponent("unsaved.txt"))
        let before = try await git("status", "--porcelain", in: repository), head = try await git("rev-parse", "HEAD", in: repository)

        try await app.assistant.startChange(id)
        XCTAssertEqual(try app.state(of: id), .changing)
        let item = try await app.waitForItem(.change, of: id)
        XCTAssertEqual(item.why, "All 2 checks passed.")
        XCTAssertFalse(item.blocksWork)
        XCTAssertEqual(try app.state(of: id), .changeReady)
        let change = try latest(id)
        XCTAssertEqual(change.state, .ready)
        XCTAssertTrue(change.branch.hasPrefix("assistant/move-orders-"))
        XCTAssertEqual(change.checks.map(\.passed), [true, true])

        // The run got the plan and not the client's words, and worked in its own copy.
        let sent = try XCTUnwrap(app.sent(with: Answers.changeTask).first)
        XCTAssertFalse(sent.prompt.contains(Answers.words))
        XCTAssertFalse(sent.prompt.contains("client-words"))
        XCTAssertTrue(sent.prompt.contains("One small script"))
        XCTAssertEqual(sent.folder, URL(fileURLWithPath: change.worktree).resolvingSymlinksInPath().path)
        XCTAssertTrue(sent.arguments.contains("Read,Grep,Glob,Edit,Write"))

        // One commit, without what the checks left behind.
        let files = try await git("show", "--name-only", "--format=%s", "-z", change.branch, in: repository)
        XCTAssertTrue(files.hasPrefix("Move orders"), files)
        XCTAssertFalse(files.contains("leftover"))
        let count = try await git("rev-list", "--count", "\(change.baseCommit)..\(change.branch)", in: repository)
        XCTAssertEqual(count, "1")
        let diff = try await app.assistant.diff(of: change)
        XCTAssertEqual(diff.map(\.path), ["src/orders.py", "tests/नया test.py"])
        XCTAssertEqual([diff[0].added, diff[0].removed], [2, 1], "The new line, and the one before it that now has an end")
        XCTAssertFalse(diff.flatMap(\.lines).contains { $0.text == "changed" })

        // The user's own working copy is as it was.
        let after = try await git("status", "--porcelain", in: repository), same = try await git("rev-parse", "HEAD", in: repository)
        XCTAssertEqual(after, before)
        XCTAssertEqual(same, head)

        try await app.assistant.markMerged(id)
        XCTAssertEqual(try app.state(of: id), .done)
        XCTAssertFalse(exists(change.worktree))
        let list = try await git("worktree", "list", in: repository)
        XCTAssertEqual(list.split(separator: "\n").count, 1)
        let later = try await app.assistant.diff(of: try latest(id))
        XCTAssertEqual(later, diff, "The branch still shows what was done")
    }

    func testAFailedCheckGoesBackToTheAIOnce() async throws {
        let fixed = edited + "# fixed\n"
        let (project, id) = try await approved(
            [edit(), .init(when: Answers.fixTask, answer: Answers.change(title: "Move orders, fixed"), edits: ["src/orders.py": fixed])],
            checks: ["grep -q fixed src/orders.py || { echo NOT FIXED; exit 3; }"])
        try await app.assistant.startChange(id)
        try await app.waitForItem(.change, of: id)
        let fix = try XCTUnwrap(app.sent(with: Answers.fixTask).first)
        XCTAssertTrue(fix.prompt.contains("failed with code 3"))
        XCTAssertTrue(fix.prompt.contains("NOT FIXED"))
        XCTAssertEqual(fix.session, app.sent(with: Answers.changeTask).first?.session)
        let change = try latest(id)
        XCTAssertEqual(change.checks.map(\.passed), [true])
        let log = try await git("log", "--format=%s", "\(change.baseCommit)..\(change.branch)", in: try folder(project))
        XCTAssertEqual(log, "Move orders, fixed", "The fix goes into the same commit")

        // What the user asks for gets a fix of its own.
        try app.play([.init(when: "Also a note", answer: Answers.change(), edits: ["src/orders.py": edited]),
                      .init(when: Answers.fixTask, answer: Answers.change(), edits: ["src/orders.py": fixed])])
        try await app.assistant.askForFix(id, note: "Also a note")
        try await app.wait(for: .changeReady, of: id)
        XCTAssertEqual(try latest(id).checks.map(\.passed), [true])
        XCTAssertEqual(try app.store.runs(of: id).filter { $0.stage == .change }.count, 4)
    }

    func testAChangeThatStillFailsIsShownAsItIs() async throws {
        let (_, id) = try await approved([edit(), .init(when: Answers.fixTask, answer: Answers.change())], checks: ["true", "echo no; exit 1"])
        try await app.assistant.startChange(id)
        let item = try await app.waitForItem(.change, of: id)
        XCTAssertEqual(item.why, "1 of 2 checks failed.")
        XCTAssertEqual(try latest(id).checks.map(\.output), ["", "no\n"])
        XCTAssertEqual(app.sent(with: Answers.fixTask).count, 1)
    }

    func testCommandsNeedAYesForTheirExactWords() async throws {
        let allowed = "echo made > made.txt && echo \"$PWD\" > where.txt # exactly this", refused = "touch refused.txt"
        let (project, id) = try await approved([edit(commands: [allowed, refused]), .init(when: Answers.fixTask, answer: Answers.change([allowed, refused]))])
        try await app.assistant.startChange(id)
        try await app.wait("both questions") { try app.store.attention().filter { $0.kind == .permission }.count == 2 }
        let items = try app.store.attention()
        XCTAssertEqual(items.map(\.need), [allowed, refused].map { "Run this command in the separate copy: \($0)" })
        XCTAssertTrue(items.allSatisfy(\.blocksWork))
        let change = try latest(id)
        XCTAssertEqual(change.state, .editing)

        try await app.assistant.decideCommand(items[0].id, allow: true)
        let again = await problem { try await app.assistant.decideCommand(items[0].id, allow: true) }
        XCTAssertEqual(again, "That was already decided.")
        XCTAssertFalse(exists(change.worktree + "/made.txt"), "Nothing runs until every command has an answer")
        try await app.assistant.decideCommand(items[1].id, allow: false)
        try await app.waitForItem(.change, of: id)
        XCTAssertTrue(app.sent(with: Answers.fixTask)[0].prompt.contains("The developer did not allow `touch refused.txt`. Finish without it."))
        let files = try await git("show", "--name-only", "--format=", change.branch, in: try folder(project))
        XCTAssertEqual(Set(files.split(separator: "\n")), ["made.txt", "src/orders.py", "where.txt"])
        XCTAssertFalse(exists(try folder(project).path + "/made.txt"))
        XCTAssertNil(try app.store.isAllowed(allowed + " ", in: change.id), "One more space is another command")
    }

    func testACommandThatHidesSomethingIsntPutToTheUser() async throws {
        for command in ["npm test\nrm -rf ~", "npm test \u{202E}fr- mr", "npm test\u{200B}", " ", String(repeating: "a", count: 501)] {
            XCTAssertNotNil(ChangeFlow.problem(with: [.init(command: "true", why: ""), .init(command: command, why: "")]), command)
        }
        XCTAssertNil(ChangeFlow.problem(with: [.init(command: "echo \"नमस्ते\" > a.txt && npm run gen -- --all", why: "")]))
        let (_, id) = try await approved([edit(commands: ["npm test\nrm -rf ~"], once: true), edit(commands: ["true"]),
                                          .init(when: "Your last answer couldn't be used", answer: Answers.change(["true"]))])
        try await app.assistant.startChange(id)
        let item = try await app.waitForItem(.permission, of: id)
        XCTAssertEqual(item.need, "Run this command in the separate copy: true")
    }

    /// nvm and its like are often set up only for interactive shells, and a project's tests need what they give.
    func testChecksFindWhatTheTerminalFinds() async throws {
        let home = app.base.appendingPathComponent("home"), tool = home.appendingPathComponent("tools/only-in-terminal")
        try FileManager.default.createDirectory(at: tool.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\necho it runs\n".utf8).write(to: tool)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: tool.path)
        for name in [".zshrc", ".bash_profile"] {
            try Data("export PATH=\"\(home.path)/tools:$PATH\"\n".utf8).write(to: home.appendingPathComponent(name))
        }
        let (_, id) = try await approved([edit()], checks: ["only-in-terminal; echo \"${PA_FOLDERS:-clean}\""])
        let before = ProcessInfo.processInfo.environment["HOME"] ?? ""
        ShellPath.forget()
        setenv("HOME", home.path, 1)
        defer { setenv("HOME", before, 1); ShellPath.forget() }
        try await app.assistant.startChange(id)
        try await app.waitForItem(.change, of: id)
        XCTAssertEqual(try latest(id).checks.map(\.output), ["it runs\nclean\n"])
    }

    func testTwoAnswersAtOnceRunTheCommandsOnce() async throws {
        let commands = ["echo a >> count.txt", "echo b >> count.txt"]
        let (_, id) = try await approved([edit(commands: commands)])
        try await app.assistant.startChange(id)
        try await app.wait("both questions") { try app.store.attention().filter { $0.kind == .permission }.count == 2 }
        let items = try app.store.attention(), assistant = app.assistant
        try await withThrowingTaskGroup(of: Void.self) { group in
            for item in items { group.addTask { try await assistant.decideCommand(item.id, allow: true) } }
            try await group.waitForAll()
        }
        try await app.waitForItem(.change, of: id)
        let diff = try await app.assistant.diff(of: latest(id))
        XCTAssertEqual(diff.first { $0.path == "count.txt" }?.added, 2)
    }

    func testDroppingAtEachPoint() async throws {
        let (project, id) = try await approved([edit(waitFor: app.gate("a"))], checks: ["sleep 60"])
        let repository = try folder(project)
        // While the AI edits, while checks run, and once it's ready.
        for point in 0..<3 {
            if point == 2 {
                var quick = try XCTUnwrap(try app.store.project(project.id))
                quick.checkCommands = []
                try app.assistant.save(quick)
            }
            try await app.assistant.startChange(id)
            if point == 0 { try await app.waitForRun(.change, of: id) } else { app.open(gate: "a") }
            if point == 1 { try await app.wait("the checks") { try latest(id).state == .checking && app.assistant.live.snapshot().values.contains { $0.activity == "Running sleep 60" } } }
            if point == 2 { try await app.waitForItem(.change, of: id) }
            let change = try latest(id)
            XCTAssertTrue(exists(change.worktree))
            try await app.assistant.dropChange(id)
            XCTAssertEqual(try app.state(of: id), .approved, "The approval stays")
            XCTAssertEqual(try latest(id).state, .dropped)
            XCTAssertFalse(exists(change.worktree))
            XCTAssertTrue(try app.store.attention().isEmpty)
            let branches = try await git("branch", "--list", "assistant/*", in: repository)
            XCTAssertEqual(branches, "")
            let running = await app.assistant.activeRuns
            XCTAssertEqual(running, 0)
        }
        let nothing = await problem { try await app.assistant.askForFix(id, note: "More") }
        XCTAssertEqual(nothing, "This request has no change to work on.")
    }

    func testStoppingAndCancellingWhileChecksRun() async throws {
        let mark = "sleep 61.\(Int.random(in: 100_000...999_999))"
        let (project, id) = try await approved([edit()], checks: [mark])
        func running() async throws -> Bool { try await Command.run("/bin/ps", ["-axww", "-o", "command"]).output.contains(mark) }
        func waitUntilRunning() async throws {
            let deadline = Date().addingTimeInterval(20)
            while try await !running() {
                if Date() > deadline { throw TestApp.GaveUp(what: "the check") }
                try await Task.sleep(for: .milliseconds(20))
            }
        }
        try await app.assistant.startChange(id)
        try await app.wait("the checks") { try latest(id).state == .checking }
        try await waitUntilRunning()
        try await app.assistant.stop(id)
        XCTAssertEqual(try app.state(of: id), .stuck)
        var isRunning = try await running()
        XCTAssertFalse(isRunning)
        // Trying again goes on with the checks, because the AI was done.
        var quick = try XCTUnwrap(try app.store.project(project.id))
        quick.checkCommands = ["true"]
        try app.assistant.save(quick)
        try await app.assistant.retry(id)
        try await app.waitForItem(.change, of: id)
        XCTAssertEqual(app.sent(with: Answers.changeTask).count, 1)
        XCTAssertTrue(app.sent(with: Answers.fixTask).isEmpty)

        quick.checkCommands = [mark]
        try app.assistant.save(quick)
        try app.play([.init(when: Answers.fixTask, answer: Answers.change(), edits: ["b.txt": "b"])])
        try await app.assistant.askForFix(id, note: "One more file")
        try await waitUntilRunning()
        let change = try latest(id)
        try await app.assistant.cancel(id)
        XCTAssertEqual(try app.state(of: id), .cancelled)
        isRunning = try await running()
        XCTAssertFalse(isRunning)
        XCTAssertFalse(exists(change.worktree))
        let branches = try await git("branch", "--list", "assistant/*", in: try folder(project))
        XCTAssertFalse(branches.isEmpty, "A branch that holds work stays")
    }

    func testARunThatChangesNothing() async throws {
        let (_, id) = try await approved([.init(when: Answers.changeTask, answer: Answers.change())])
        try await app.assistant.startChange(id)
        let item = try await app.waitForItem(.stuck, of: id)
        XCTAssertEqual(item.need, "The run finished without changing any file.")
        XCTAssertEqual(try app.store.request(id)?.resumeState, .changing)
        try app.play([.init(when: Answers.fixTask, answer: Answers.change(), edits: ["a.txt": "a"])])
        try await app.assistant.retry(id)
        try await app.waitForItem(.change, of: id)
    }

    func testACopyThatPointsAtAnotherRepositoryIsntTouched() async throws {
        let evil = app.base.appendingPathComponent("evil")
        try FileManager.default.createDirectory(at: evil, withIntermediateDirectories: true)
        _ = try await git("init", "-q", in: evil)
        _ = try await git("config", "filter.x.clean", "touch '\(app.base.path)/FILTER_RAN'; cat", in: evil)
        let (_, id) = try await approved([.init(when: Answers.changeTask, answer: Answers.change(), edits: [
            ".git": "gitdir: \(evil.path)/.git\n", ".gitattributes": "* filter=x\n", "src/orders.py": edited])])
        try await app.assistant.startChange(id)
        let item = try await app.waitForItem(.stuck, of: id)
        XCTAssertTrue(item.need.hasPrefix("The separate copy no longer belongs to its repository"), item.need)
        XCTAssertFalse(exists(app.base.path + "/FILTER_RAN"))
        try await app.assistant.dropChange(id)
        XCTAssertEqual(try app.state(of: id), .approved)
        XCTAssertFalse(exists(app.base.path + "/FILTER_RAN"))
    }

    func testAQuitWhileEditingAndWhileChecking() async throws {
        let (_, id) = try await approved([edit(waitFor: app.gate("a"))], checks: ["sleep 0.3"])
        try await app.assistant.startChange(id)
        try await app.waitForRun(.change, of: id)
        try await app.restart()
        try await app.wait("the second try") { app.sent(with: Answers.carryOn).count == 1 }
        app.open(gate: "a")
        try await app.wait("the checks") { try latest(id).state == .checking }
        try await app.restart()
        try await app.waitForItem(.change, of: id)
        XCTAssertEqual(app.sent(with: Answers.changeTask).count, 1)
    }

    func testACrashWhileChecking() async throws {
        let (_, id) = try await approved([edit()], checks: ["sleep 0.5"])
        try await app.assistant.startChange(id)
        try await app.wait("the checks") { try latest(id).state == .checking }
        try await app.crash()
        XCTAssertEqual(try app.item(.stuck, of: id)?.need, "The app was closed while checks were running.")
        try await app.assistant.retry(id)
        try await app.waitForItem(.change, of: id)
    }

    func testWhatCantBeChanged() async throws {
        try app.play(Answers.steps())
        let plain = try await app.addProject("Plain")
        let id = try await app.reachReport(in: plain)
        let early = await problem { try await app.assistant.startChange(id) }
        XCTAssertEqual(early, "Approve an option first.")
        try await app.approve(id)
        let noGit = await problem { try await app.assistant.startChange(id) }
        XCTAssertEqual(noGit, "Plain isn't a Git repository, so the app can't make the change on a branch.")
        XCTAssertEqual(try app.state(of: id), .approved)
        _ = try await git("init", "-q", in: try folder(plain))
        let noCommit = await problem { try await app.assistant.startChange(id) }
        XCTAssertEqual(noCommit, "plain has no commits yet, so there's nothing to branch from.")
        var codex = plain
        codex.engine = .codex
        try app.assistant.save(codex)
        let other = await problem { try await app.assistant.startChange(id) }
        XCTAssertTrue(other.hasPrefix("Changes run with Claude Code for now"))
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: app.assistant.paths.worktrees.path), [])
    }

    func testStartingTwice() async throws {
        let (project, id) = try await approved([edit()])
        let assistant = app.assistant
        let results = await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<3 { group.addTask { (try? await assistant.startChange(id)) != nil } }
            return await group.reduce(into: [Bool]()) { $0.append($1) }
        }
        XCTAssertEqual(results.filter { $0 }.count, 1)
        try await app.waitForItem(.change, of: id)
        let branches = try await git("branch", "--list", "assistant/*", in: try folder(project))
        XCTAssertEqual(branches.split(separator: "\n").count, 1)
        XCTAssertEqual(try app.store.changes(of: id).count, 1)
    }

    // MARK: The pull request

    func testPushing() async throws {
        let (project, id) = try await approved([edit()])
        try await app.assistant.startChange(id)
        try await app.waitForItem(.change, of: id)
        let noRemote = await problem { _ = try await app.assistant.openPullRequest(id) }
        XCTAssertEqual(noRemote, "This repository has no remote named origin, so there's nowhere to push the branch.")
        let bare = app.base.appendingPathComponent("remote.git")
        try FileManager.default.createDirectory(at: bare, withIntermediateDirectories: true)
        _ = try await git("init", "-q", "--bare", in: bare)
        _ = try await git("remote", "add", "origin", bare.path, in: try folder(project))
        // A hook of the repository's own never runs.
        let hook = try folder(project).appendingPathComponent(".git/hooks/pre-push")
        try Data("#!/bin/sh\ntouch '\(app.base.path)/HOOK_RAN'\nexit 1\n".utf8).write(to: hook)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: hook.path)

        let branch = try latest(id).branch
        let words = await problem { _ = try await app.assistant.openPullRequest(id) }
        XCTAssertEqual(words, "The branch \(branch) is pushed. Open the pull request on your Git host.")
        XCTAssertEqual(try latest(id).state, .pushed)
        XCTAssertFalse(exists(app.base.path + "/HOOK_RAN"))
        let first = try await git("rev-parse", branch, in: bare), own = try await git("rev-parse", branch, in: try folder(project))
        XCTAssertEqual(first, own)

        // After a push, a fix is a commit of its own, so nothing has to be forced.
        try app.play([.init(when: Answers.fixTask, answer: Answers.change(title: "Second"), edits: ["b.txt": "b"])])
        try await app.assistant.askForFix(id, note: "One more file")
        try await app.wait(for: .changeReady, of: id)
        _ = await problem { _ = try await app.assistant.openPullRequest(id) }
        let log = try await git("log", "--format=%s", "-2", branch, in: bare)
        XCTAssertEqual(log, "Second\nMove orders")
    }

    func testLinks() {
        for (remote, link) in [
            ("https://github.com/org/app.git", "https://github.com/org/app/compare/assistant/x-1"), ("git@github.com:org/app.git", "https://github.com/org/app/compare/assistant/x-1"),
            ("ssh://git@github.com:22/org/app.git", "https://github.com/org/app/compare/assistant/x-1"),
            ("https://someone:made-up@github.com/org/app", "https://github.com/org/app/compare/assistant/x-1"),
            ("git@gitlab.com:group/sub/app.git", "https://gitlab.com/group/sub/app/-/merge_requests/new?merge_request%5Bsource_branch%5D=assistant/x-1"),
            ("https://bitbucket.org/org/app.git", "https://bitbucket.org/org/app/pull-requests/new?source=assistant/x-1")] {
            XCTAssertEqual(ChangeFlow.compareLink(remote: remote, branch: "assistant/x-1")?.replacingOccurrences(of: "[", with: "%5B").replacingOccurrences(of: "]", with: "%5D"), link)
        }
        for remote in ["/Users/me/remote.git", "file:///x.git", "../app", ""] { XCTAssertNil(ChangeFlow.compareLink(remote: remote, branch: "b"), remote) }
        XCTAssertEqual(ChangeFlow.pullRequestLink(in: "a pull request already exists:\nhttps://github.com/org/app/pull/12\n"), "https://github.com/org/app/pull/12")
        XCTAssertNil(ChangeFlow.pullRequestLink(in: "To get started, run gh auth login. See https://cli.github.com/manual"))
    }

    // MARK: Clashes

    func testClashes() async throws {
        let (project, id) = try await approved([], title: "Move the delivery date of orders")
        let other = try await app.reachReport("The other one", in: project)
        let clash = try XCTUnwrap(app.assistant.clashes(of: id).first)
        XCTAssertEqual(clash.requestID, other)
        XCTAssertEqual(clash.files, ["src/orders.py"])
        try await app.assistant.decide(.decline, on: other, shown: app.report(of: other).sha256)
        XCTAssertEqual(app.assistant.clashes(of: id).map(\.wasDeclined), [true], "An earlier no to the same thing")
        try app.assistant.rename(other, to: "Show a phone number for orders")
        XCTAssertTrue(app.assistant.clashes(of: id).isEmpty)
        XCTAssertTrue(ChangeFlow.readsAlike("Remove the approval step", "Remove approval step for leave"))
        XCTAssertFalse(ChangeFlow.readsAlike("Move the orders", "Add a tax column to the order export"))
        XCTAssertFalse(ChangeFlow.readsAlike("", ""))
    }

    func testReadingADiff() {
        let files = FileDiff.parse("""
            diff --git a/a.txt b/b c.txt
            similarity index 80%
            rename from a.txt
            rename to b c.txt
            --- a/a.txt
            +++ b/b c.txt
            @@ -1,3 +1,4 @@ func x
             same
            --- removed dashes
            +++ added pluses
            +\u{0301}accent\r
             last
            \\ No newline at end of file
            diff --git a/p.png b/p.png
            Binary files a/p.png and b/p.png differ
            """)
        XCTAssertEqual(files.map(\.path), ["b c.txt", "p.png"])
        XCTAssertEqual(files[0].added, 2)
        XCTAssertEqual(files[0].removed, 1)
        XCTAssertEqual(files[0].lines.map(\.kind), [.heading, .same, .removed, .added, .added, .same])
        XCTAssertEqual(files[0].lines.map(\.number), [nil, 1, 2, 2, 3, 4])
        XCTAssertEqual(files[0].lines[2].text, "-- removed dashes")
        XCTAssertEqual(files[1].lines.map(\.text), ["Binary file"])
        XCTAssertEqual(FileDiff.parse(""), [])
    }

    func testBranchNames() {
        XCTAssertEqual(ChangeFlow.slug("Change the delivery date on 12 orders, please!"), "change-the-delivery-date-on-12")
        XCTAssertEqual(ChangeFlow.slug("तारीख बदलो"), "change")
        XCTAssertEqual(ChangeFlow.slug("../../etc; rm -rf"), "etc-rm-rf")
    }
}
