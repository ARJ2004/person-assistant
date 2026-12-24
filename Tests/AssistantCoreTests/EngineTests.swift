@testable import AssistantCore
import XCTest

/// What Claude Code's output means, and what it's asked to do.
final class ClaudeStreamTests: XCTestCase {
    private func read(_ lines: [String], tools: Set<String> = ["Read", "Grep", "Glob"], wantsJSON: Bool = true) -> [RunEvent] {
        var stream = ClaudeStream(allowedTools: tools, wantsJSON: wantsJSON, projectFolder: "/code/app")
        return lines.flatMap { stream.read(Data($0.utf8)) }
    }
    private let first = #"{"type":"system","subtype":"init","session_id":"s1","tools":["Read","Grep","Glob","StructuredOutput"],"mcp_servers":[],"claude_code_version":"2.1.357"}"#

    func testAGoodRun() {
        XCTAssertEqual(read([
            first, "not JSON", #"{"no":"type"}"#, #"{"type":"something_new"}"#, #"["a"]"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"/code/app/src/a.py"}},{"type":"text","text":"x"}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"/elsewhere/b.csv"}}]}}"#,
            #"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Grep","input":{"pattern":"order"}}]}}"#,
            #"{"type":"assistant","parent_tool_use_id":"t","message":{"content":[{"type":"tool_use","name":"Grep","input":{"pattern":"hidden"}}]}}"#,
            #"{"type":"system","subtype":"api_retry"}"#,
            #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning","utilization":91,"resetsAt":1800000000}}"#,
            #"{"type":"result","subtype":"success","is_error":false,"structured_output":{"a":1}}"#
        ]), [
            .started(conversation: "s1", version: "2.1.357"), .activity("Getting started"), .activity("Reading src/a.py"), .activity("Reading b.csv"),
            .activity("Searching for \"order\""), .activity("Claude is busy, trying again"),
            .planUsage(PlanUsage(used: 0.91, resetsAt: Date(timeIntervalSince1970: 1_800_000_000), isWarning: true)), .finished(.answer(#"{"a":1}"#))])
    }

    func testToolsThatWerentGiven() {
        for (tools, servers, extra) in [
            (#"["Read","Bash"]"#, "[]", ["Bash"]), (#"["Read"]"#, #"[{"name":"mail","status":"failed"}]"#, ["mail"]), (#"["Read","Edit"]"#, "[]", ["Edit"])] {
            XCTAssertEqual(read([#"{"type":"system","subtype":"init","session_id":"s","tools":\#(tools),"mcp_servers":\#(servers)}"#]), [.finished(.failed(.unsafeTools(extra)))])
        }
        XCTAssertEqual(read([#"{"type":"system","subtype":"init","session_id":"s"}"#]), [.finished(.failed(.unsafeTools(["unknown"])))])
        // A list of steps for the run itself does no harm, and neither does a server that's switched off. An unknown tool might.
        XCTAssertEqual(read([#"{"type":"system","subtype":"init","session_id":"s","tools":["Read","TaskCreate","ToolSearch","StructuredOutput"],"mcp_servers":[{"name":"mail","status":"disabled"}]}"#]).count, 2)
        XCTAssertEqual(read([#"{"type":"system","subtype":"init","session_id":"s","tools":["Read","TaskCreate","BrandNew","WebFetch","Agent"]}"#]),
                       [.finished(.failed(.unsafeTools(["Agent", "BrandNew", "WebFetch"])))])
        XCTAssertEqual(read([#"{"type":"system","subtype":"init","session_id":"s","tools":["Read"],"mcp_servers":[{"status":"connected"}]}"#]), [.finished(.failed(.unsafeTools(["unknown"])))])
        XCTAssertEqual(read([#"{"type":"system","subtype":"init","session_id":"s","tools":["Edit","Write","Read"]}"#], tools: ["Read", "Edit", "Write"]).count, 2)
    }

    func testHowItEnds() {
        func end(_ result: String, wantsJSON: Bool = true) -> RunEvent? { read([first, result], wantsJSON: wantsJSON).last }
        XCTAssertEqual(end(#"{"type":"result","subtype":"success","is_error":false,"result":"text"}"#), .finished(.failed(.noAnswer)))
        XCTAssertEqual(end(#"{"type":"result","subtype":"success","is_error":false,"result":" text "}"#, wantsJSON: false), .finished(.answer("text")))
        XCTAssertEqual(end(#"{"type":"result","subtype":"success","is_error":false,"result":""}"#, wantsJSON: false), .finished(.failed(.noAnswer)))
        XCTAssertEqual(end(#"{"type":"result","subtype":"error_max_turns","is_error":true}"#), .finished(.failed(.turnLimit)))
        XCTAssertEqual(end(#"{"type":"result","subtype":"error_max_structured_output_retries","is_error":true}"#), .finished(.failed(.badAnswer("It didn't fit the expected form."))))
        XCTAssertEqual(end(#"{"type":"result","subtype":"success","is_error":true,"result":"Not logged in · Please run /login","api_error":"no_credential"}"#), .finished(.failed(.signedOut)))
        XCTAssertEqual(end(#"{"type":"result","subtype":"success","is_error":true,"result":"API Error","api_error_status":529}"#), .finished(.failed(.serviceBusy)))
        XCTAssertEqual(end(#"{"type":"result","subtype":"error_during_execution","is_error":true}"#), .finished(.failed(.other("Claude Code stopped without saying why."))))
        // What stopped the run itself is in "errors", with no "result" at all. Seen in 2.1.357.
        XCTAssertEqual(end(#"{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["No conversation found with session ID: x"]}"#), .finished(.failed(.conversationGone)))
        XCTAssertEqual(end(#"{"type":"result","subtype":"error_max_turns","is_error":true,"errors":["Reached maximum number of turns (2)"]}"#), .finished(.failed(.turnLimit)))
        XCTAssertEqual(end(#"{"type":"result","subtype":"error_during_execution","is_error":true,"errors":["[ede_diagnostic] result_type=user"]}"#), .finished(.failed(.other("Claude Code stopped without saying why."))))
        XCTAssertEqual(end(#"{"type":"result","subtype":"error_max_structured_output_retries","is_error":true,"errors":["Failed after 5 attempts: last StructuredOutput error: must have required property 'a'"]}"#),
                       .finished(.failed(.badAnswer("It didn't fit the expected form. must have required property 'a'"))))
    }

    func testTheExactTimeALimitEndsIsUsed() {
        let end = Int(Date().timeIntervalSince1970) + 90_000
        let limit = #"{"type":"result","subtype":"success","is_error":true,"api_error_status":429,"result":"You've hit your weekly limit · resets 3pm"}"#
        XCTAssertEqual(read([first, #"{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","rateLimitType":"seven_day","resetsAt":\#(end)}}"#, limit]).last,
                       .finished(.failed(.planLimit(resets: Date(timeIntervalSince1970: Double(end))))))
        // One that only warned says nothing about this limit.
        guard case .finished(.failed(.planLimit(let reset?)))? = read([first, #"{"type":"rate_limit_event","rate_limit_info":{"status":"allowed_warning","resetsAt":\#(end)}}"#, limit]).last else {
            return XCTFail("It's a limit")
        }
        XCTAssertNotEqual(reset, Date(timeIntervalSince1970: Double(end)))
    }

    func testPiecesOfText() {
        XCTAssertEqual(read([
            first, #"{"type":"stream_event","event":{"type":"content_block_start","content_block":{"type":"text"}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"Hi"}}}"#,
            #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"thinking_delta","thinking":"hm"}}}"#,
            #"{"type":"stream_event","parent_tool_use_id":"t","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"no"}}}"#
        ], wantsJSON: false).dropFirst(2), [.text("\n\n"), .text("Hi")])
        XCTAssertEqual(read([first, #"{"type":"stream_event","event":{"type":"content_block_delta","delta":{"type":"text_delta","text":"{"}}}"#]).count, 2)
    }

    func testWordsForFailures() {
        XCTAssertEqual(ClaudeStream.classify(text: "Your OAuth token has expired"), .signedOut)
        XCTAssertEqual(ClaudeStream.classify(text: "No conversation found with session ID: x"), .conversationGone)
        XCTAssertEqual(ClaudeStream.classify(text: "Claude AI usage limit reached|1800000000"), .planLimit(resets: Date(timeIntervalSince1970: 1_800_000_000)))
        if case .planLimit(nil) = ClaudeStream.classify(text: "You've hit your weekly limit · resets Oct 3, 5pm") {} else { XCTFail("A date it can't read isn't guessed") }
        XCTAssertEqual(ClaudeStream.classify(text: "Something else"), .other("Something else"))
        for text in ["Login expired · Please run /login", "Login expired · Sign in again to continue", "Failed to authenticate: OAuth token revoked",
                     "Failed to authenticate: OAuth session expired and could not be refreshed"] { XCTAssertEqual(ClaudeStream.classify(text: text), .signedOut, text) }
        for name in ["session", "weekly", "Opus", "Sonnet", "monthly spend", "org's monthly spend"] {
            XCTAssertEqual(ClaudeStream.classify(text: "You've hit your \(name) limit"), .planLimit(resets: nil), name)
        }
        for text in ["This session was started with another account, and this run would send its history using yours", "Prompt is too long · the request is ~250000 tokens"] {
            XCTAssertEqual(ClaudeStream.classify(text: text), .conversationGone, text)
        }
        XCTAssertEqual(ClaudeStream.classify(text: "Request rejected (429)", status: 429), .serviceBusy)
    }

    func testResetTimes() throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Kolkata"))
        let now = try XCTUnwrap(calendar.date(from: DateComponents(year: 2026, month: 12, day: 23, hour: 16)))
        func reset(_ text: String) -> DateComponents? {
            ClaudeStream.resetTime(in: text, now: now, calendar: calendar).map { calendar.dateComponents([.day, .hour, .minute], from: $0) }
        }
        XCTAssertEqual(reset("resets 3pm"), DateComponents(day: 24, hour: 15, minute: 0))
        XCTAssertEqual(reset("Resets at 5:30 PM"), DateComponents(day: 23, hour: 17, minute: 30))
        XCTAssertEqual(reset("resets 12am"), DateComponents(day: 24, hour: 0, minute: 0))
        XCTAssertEqual(reset("resets 12pm"), DateComponents(day: 24, hour: 12, minute: 0))
        // Wednesday 23 December, 16:00.
        XCTAssertEqual(reset("You've hit your session limit · resets 6pm (Asia/Kolkata)"), DateComponents(day: 23, hour: 18, minute: 0))
        XCTAssertEqual(reset("resets 11:30am (UTC)"), DateComponents(day: 23, hour: 17, minute: 0), "Another place's time")
        XCTAssertEqual(reset("resets Mon 12:00am"), DateComponents(day: 28, hour: 0, minute: 0))
        XCTAssertEqual(reset("resets Dec 26 at 12am (Asia/Kolkata)"), DateComponents(day: 26, hour: 0, minute: 0))
        XCTAssertEqual(reset("resets Dec 26, 5:30pm"), DateComponents(day: 26, hour: 17, minute: 30))
        XCTAssertNil(reset("resets Oct 3, 5pm"), "No limit lasts that long")
        XCTAssertNil(reset("resets someday 5pm"))
        XCTAssertNil(reset("resets soon"))
        XCTAssertNil(reset("resets 45pm"))
    }

    func testSignIn() {
        XCTAssertEqual(ClaudeCodeEngine.signIn(from: ["loggedIn": true, "authMethod": "claude.ai", "apiProvider": "firstParty"]), .subscription(expires: nil))
        XCTAssertEqual(ClaudeCodeEngine.signIn(from: ["loggedIn": true, "authMethod": "claude.ai", "loginExpiresAt": 1_800_000_000_000.0]),
                       .subscription(expires: Date(timeIntervalSince1970: 1_800_000_000)))
        XCTAssertEqual(ClaudeCodeEngine.signIn(from: [:]), .signedOut)
        XCTAssertEqual(ClaudeCodeEngine.signIn(from: ["loggedIn": false, "authMethod": "none"]), .signedOut)
        for method in ["api_key", "api_key_helper", "oauth_token", "third_party"] {
            XCTAssertEqual(ClaudeCodeEngine.signIn(from: ["loggedIn": true, "authMethod": method]), .notSubscription(method))
        }
        XCTAssertEqual(ClaudeCodeEngine.signIn(from: ["loggedIn": true, "authMethod": "claude.ai", "apiProvider": "bedrock"]), .notSubscription("claude.ai"))
    }

    func testArguments() {
        let folder = URL(fileURLWithPath: "/runs/a b")
        func list(_ access: Access, _ mode: ConversationMode, schema: String? = "{}", extra: [String] = []) -> [String] {
            ClaudeCodeEngine.arguments(for: RunSpec(access: access, conversation: mode, workingFolder: "/p", extraFolders: extra, prompt: "SECRET WORDS",
                                                    rules: "RULES", schema: schema, maxTurns: 7, timeout: 1), folder: folder)
        }
        func value(_ flag: String, _ list: [String]) -> String? { list.firstIndex(of: flag).map { list[$0 + 1] } }
        let read = list(.readProject, .new("id1"), extra: ["/q", "/r"])
        XCTAssertEqual(value("--tools", read), "Read,Grep,Glob")
        XCTAssertEqual(value("--session-id", read), "id1")
        XCTAssertEqual(value("--permission-mode", read), "dontAsk")
        XCTAssertEqual(value("--settings", read), "/runs/a b/settings.json")
        XCTAssertEqual(read.suffix(3), ["--add-dir", "/q", "/r"], "It takes every word after it, so it's last")
        XCTAssertEqual(value("--tools", list(.nothing, .oneOff)), "")
        XCTAssertTrue(list(.nothing, .oneOff).contains("--no-session-persistence"))
        XCTAssertEqual(value("--tools", list(.editCopy, .resume("id2"))), "Read,Grep,Glob,Edit,Write")
        XCTAssertEqual(value("--resume", list(.editCopy, .resume("id2"))), "id2")
        XCTAssertFalse(list(.readProject, .oneOff, schema: nil).contains("--json-schema"))
        let edit = RunSpec(access: .editCopy, conversation: .oneOff, workingFolder: "/p", prompt: "", rules: "", schema: nil, maxTurns: 1, timeout: 1, blockedFiles: ["*.pem"])
        let settings = (try? ClaudeCodeEngine.settings(for: edit)).map { String(decoding: $0, as: UTF8.self).replacingOccurrences(of: "\\/", with: "/") } ?? ""
        for rule in ["Read(//**/*.pem)", "Edit(//**/*.pem)", "Edit(//**/.git)", "Edit(//**/.git/**)"] { XCTAssertTrue(settings.contains("\"\(rule)\""), rule) }
        for access in [Access.nothing, .readProject, .editCopy] {
            let all = list(access, .oneOff)
            XCTAssertFalse(all.joined(separator: " ").contains("SECRET WORDS"))
            for flag in ["--restricted", "--strict-mcp-config", "--disable-slash-commands", "--no-chrome"] { XCTAssertTrue(all.contains(flag)) }
            XCTAssertFalse(all.contains { $0.contains("Bash") || $0.contains("dangerously") })
        }
    }

    func testSchemasAreValidAndFitTheAnswers() throws {
        for schema in [Schemas.sort, Schemas.gather(questionsLeft: 0), Schemas.brief, Schemas.investigate(questionsLeft: 2, mayAnswer: true), Schemas.check,
                       Schemas.findRequests, Schemas.change, Schemas.setup] {
            let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(schema.utf8)) as? [String: Any])
            XCTAssertEqual(object["additionalProperties"] as? Bool, false)
            let required = try XCTUnwrap(object["required"] as? [String]), properties = try XCTUnwrap(object["properties"] as? [String: Any])
            XCTAssertTrue(Set(required).isSubset(of: properties.keys))
        }
        // Each key the app writes and reads is one the schema has.
        func keys(_ json: String) throws -> Set<String> { Set(try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any]).keys) }
        func properties(_ schema: String) throws -> Set<String> {
            let object = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(schema.utf8)) as? [String: Any])
            return Set(try XCTUnwrap(object["properties"] as? [String: Any]).keys)
        }
        XCTAssertEqual(try keys(Answers.sort()), try properties(Schemas.sort))
        XCTAssertEqual(try keys(Answers.gather()), try properties(Schemas.gather(questionsLeft: 3)))
        XCTAssertEqual(try keys(Answers.brief()), try properties(Schemas.brief))
        XCTAssertEqual(try keys(Answers.check()), try properties(Schemas.check))
        XCTAssertEqual(try keys(Answers.change()), try properties(Schemas.change))
        XCTAssertEqual(try keys(Answers.report(answer: "a", guideLine: "b")).union(["questions"]), try properties(Schemas.investigate(questionsLeft: 1, mayAnswer: true)))
    }
}

final class SignatureTests: XCTestCase {
    func testAProgramFromSomeoneElseIsntRun() async throws {
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("signature-\(newID())/claude")
        try FileManager.default.createDirectory(at: copy.deletingLastPathComponent(), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: copy.deletingLastPathComponent()) }
        try FileManager.default.copyItem(at: TestApp.fakeClaude, to: copy)
        for program in [copy, URL(fileURLWithPath: "/bin/ls")] {
            let probe = await ClaudeCodeEngine { .init(program: program) }.probe()
            XCTAssertNil(probe.version, "It wasn't even asked for its version")
            guard case .cantConfirmSignIn(let reason)? = RunCenter.problem(with: probe) else { return XCTFail("\(probe)") }
            XCTAssertEqual(reason, "The Claude Code at \(program.path) isn't signed by its maker, so it wasn't run. Install Claude Code again.")
        }
        // The one that's allowed changes, and is looked at again.
        try Data("#!/bin/sh\necho 2.1.357\n".utf8).write(to: copy)
        let script = await ClaudeCodeEngine { .init(program: copy) }.probe()
        XCTAssertEqual(script.version, "2.1.357", "A script has no signature to look at")
        try FileManager.default.removeItem(at: copy)
        try FileManager.default.copyItem(at: TestApp.fakeClaude, to: copy)
        let again = await ClaudeCodeEngine { .init(program: copy) }.probe()
        XCTAssertNil(again.version)
        let gone = await ClaudeCodeEngine { .init(program: URL(fileURLWithPath: "/no/such/claude")) }.probe()
        XCTAssertEqual(gone, .missing)
    }
}

/// Finding a program from an app that doesn't have the terminal's PATH.
final class ShellPathTests: XCTestCase {
    private var home: URL!

    override func setUpWithError() throws {
        home = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("shell-\(newID())")
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        ShellPath.forget()
    }
    override func tearDown() {
        ShellPath.forget()
        try? FileManager.default.removeItem(at: home)
    }
    @discardableResult
    private func program(_ path: String, _ script: String) throws -> URL {
        let file = home.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("#!/bin/sh\n\(script)\n".utf8).write(to: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: file.path)
        return file
    }

    func testAProgramThatOnlyAnInteractiveShellKnows() async throws {
        try program("node/bin/only-here-tool", "echo found")
        for name in [".zshrc", ".bash_profile"] {
            try Data("export PATH=\"\(home.path)/node/bin:$PATH\"\necho Welcome back\n".utf8).write(to: home.appendingPathComponent(name))
        }
        let before = ProcessInfo.processInfo.environment["HOME"] ?? ""
        setenv("HOME", home.path, 1)
        defer { setenv("HOME", before, 1) }
        let found = await ShellPath.find("only-here-tool")
        XCTAssertEqual(found?.resolvingSymlinksInPath().path, home.path + "/node/bin/only-here-tool")
        let folders = await ShellPath.folders()
        XCTAssertEqual(folders?.hasPrefix(home.path + "/node/bin:"), true, "\(folders ?? "nothing")")
        let missing = await ShellPath.find("no-such-tool-anywhere")
        XCTAssertNil(missing)
        try FileManager.default.removeItem(at: home.appendingPathComponent("node/bin/only-here-tool"))
        let gone = await ShellPath.find("only-here-tool")
        XCTAssertNil(gone, "What was found earlier is looked for again once it's gone")
    }

    /// Volta and mise put a link to a program of their own where Claude Code would be. That one isn't signed by Anthropic.
    func testAVersionManagersLinkLeadsToTheRealProgram() async throws {
        let real = try program("versions/bin/claude", "echo '2.1.357 (Claude Code)'")
        try program("bin/volta-shim", "echo 1.0.0"); try program("bin/volta", "[ \"$1 $2\" = 'which claude' ] && echo \(real.path)")
        try program("shims/mise", "[ \"$1 $2\" = 'which claude' ] && echo \(real.path)")
        for (link, target) in [("bin/claude", "bin/volta-shim"), ("shims/claude", "shims/mise")] {
            let url = home.appendingPathComponent(link)
            try FileManager.default.createSymbolicLink(at: url, withDestinationURL: home.appendingPathComponent(target))
            let found = await ShellPath.behindShim(url)
            XCTAssertEqual(found.path, real.path)
            let probe = await ClaudeCodeEngine { .init(program: url) }.probe()
            XCTAssertEqual(probe.program?.path, real.path)
            XCTAssertEqual(probe.version, "2.1.357")
        }
        let plain = await ShellPath.behindShim(real)
        XCTAssertEqual(plain, real)
    }

    func testAVersionThatDoesntKnowEveryFlagIsTooOld() async throws {
        for (version, fit) in [("2.1.258", EngineProbe.Fit.tooOld), ("2.1.259", .tested), ("2.1.357", .tested), ("2.2.0", .newer)] {
            let claude = try program("claude", "echo '\(version) (Claude Code)'")
            let probe = await ClaudeCodeEngine { .init(program: claude) }.probe()
            XCTAssertEqual(probe.fit, fit, version)
        }
    }
}

/// Following a file that another program writes.
final class FollowerTests: XCTestCase {
    private struct Words: StreamReader {
        mutating func read(_ line: Data) -> [RunEvent] {
            let text = String(decoding: line, as: UTF8.self)
            if text == "UNSAFE" { return [.finished(.failed(.unsafeTools(["Bash"])))] }
            return text.hasPrefix("END ") ? [.finished(.answer(String(text.dropFirst(4))))] : [.text(text)]
        }
        func failure(errors: String, exitCode: Int32?) -> RunFailure { .crashed(errors) }
    }
    private var folder: URL!
    private var file: URL { folder.appendingPathComponent("out") }

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("follow-\(newID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data("why".utf8).write(to: folder.appendingPathComponent("err"))
        try Data().write(to: file)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func follow(isRunning: Flag, stopped: Flag = Flag(), stops: Counter = Counter(), kills: Counter = Counter(), goodbye: Double = 10) -> AsyncStream<RunEvent> {
        StreamFollower(output: file, errors: folder.appendingPathComponent("err"), timeout: 30, quietTimeout: 30, isRunning: { !isRunning.isSet },
                       exitCode: { nil }, wasStopped: { stopped.isSet }, stop: { stops.add(); isRunning.set() }, kill: { kills.add(); isRunning.set() },
                       goodbye: goodbye).follow { Words() }
    }
    private func write(_ text: String) throws {
        let handle = try FileHandle(forWritingTo: file)
        try handle.seekToEnd()
        try handle.write(contentsOf: Data(text.utf8))
        try handle.close()
    }
    private func all(_ events: AsyncStream<RunEvent>) async -> [RunEvent] {
        var result: [RunEvent] = []
        for await event in events { result.append(event) }
        return result
    }

    func testLinesThatArriveInPieces() async throws {
        let ended = Flag()
        var events = follow(isRunning: ended).makeAsyncIterator()
        try write("one\ntw")
        var next = await events.next()
        XCTAssertEqual(next, .text("one"))
        try write("o हिन्दी\n\nEND d")
        next = await events.next()
        XCTAssertEqual(next, .text("two हिन्दी"))
        next = await events.next()
        XCTAssertEqual(next, .text(""))
        try write("one")
        ended.set()
        next = await events.next()
        XCTAssertEqual(next, .finished(.answer("done")), "The last line doesn't need an end")
        next = await events.next()
        XCTAssertNil(next)
    }

    func testAnswersStopsAndFailures() async throws {
        let ended = Flag()
        ended.set()
        try write("a\n")
        var events = await all(follow(isRunning: ended))
        XCTAssertEqual(events.last, .finished(.failed(.crashed("why"))))
        let stopped = Flag()
        stopped.set()
        events = await all(follow(isRunning: ended, stopped: stopped))
        XCTAssertEqual(events.last, .finished(.stopped))
        try write("END yes\n")
        events = await all(follow(isRunning: ended, stopped: stopped))
        XCTAssertEqual(events, [.text("a"), .finished(.answer("yes"))])
    }

    func testAnUnsafeRunIsKilledWhateverItSaysNext() async throws {
        let kills = Counter()
        try write("UNSAFE\nEND yes\n")
        let events = await all(follow(isRunning: Flag(), kills: kills))
        XCTAssertEqual(events, [.finished(.failed(.unsafeTools(["Bash"])))])
        XCTAssertEqual(kills.value, 1)
    }

    func testAProcessThatStaysAfterItsAnswerIsStopped() async throws {
        let stops = Counter()
        try write("END yes\n")
        let events = await all(follow(isRunning: Flag(), stops: stops, goodbye: 0.1))
        XCTAssertEqual(events, [.finished(.answer("yes"))])
        XCTAssertEqual(stops.value, 1)
    }

    func testALongOutputIsReadQuickly() async throws {
        try write(String(repeating: String(repeating: "x", count: 200) + "\n", count: 60_000) + "END yes\n")
        let ended = Flag(), began = Date()
        ended.set()
        let events = await all(follow(isRunning: ended))
        XCTAssertEqual(events.count, 60_001)
        XCTAssertLessThan(Date().timeIntervalSince(began), 5)
    }
}

/// Starting, stopping and clearing up after programs.
final class ProcessTests: XCTestCase {
    func testOutputCodesAndErrors() async throws {
        let result = try await Command.run("/bin/sh", ["-c", "echo out; echo err >&2; exit 7"])
        XCTAssertEqual(result.exitCode, 7)
        XCTAssertEqual(result.output, "out\n")
        XCTAssertEqual(result.errors, "err\n")
        let joined = try await Command.run("/bin/sh", ["-c", "echo one; echo two >&2; echo three"], joinsErrors: true)
        XCTAssertEqual(joined.output, "one\ntwo\nthree\n")
        do {
            _ = try await Command.run("/no/such/program", [])
            XCTFail("It started")
        } catch { XCTAssertEqual(error.localizedDescription, "The run ended unexpectedly. program couldn't be started: No such file or directory") }
    }

    func testAProgramThatTakesTooLongIsGoneAfterwards() async throws {
        let mark = Self.mark(), began = Date()
        let result = try await Command.run("/bin/sh", ["-c", "sleep 60.\(mark) & sleep 61.\(mark)"], timeout: 0.3)
        XCTAssertEqual(result.exitCode, 124)
        XCTAssertLessThan(Date().timeIntervalSince(began), 3)
        try await assertGone(mark)
    }

    func testWhatACommandLeavesRunningCanGoToo() async throws {
        let mark = Self.mark()
        let result = try await Command.run("/bin/sh", ["-c", "sleep 60.\(mark) & echo done"], joinsErrors: true, endsLeftovers: true)
        XCTAssertEqual(result.output, "done\n")
        XCTAssertEqual(result.exitCode, 0)
        try await assertGone(mark)
    }

    func testOneThatWontListenIsForced() async throws {
        let mark = Self.mark()
        let result = try await Command.run("/bin/sh", ["-c", "trap '' INT TERM; echo ready; while :; do sleep 0.1; done # \(mark)"], timeout: 0.5)
        XCTAssertEqual(result.exitCode, 124)
        XCTAssertEqual(result.output, "ready\n")
        try await assertGone(mark)
    }

    func testCancellingATaskEndsItsProgram() async throws {
        let mark = Self.mark()
        let task = Task { try await Command.run("/bin/sleep", ["60.\(mark)"], timeout: 30) }
        while try await count(mark) == 0 { try await Task.sleep(for: .milliseconds(10)) }
        task.cancel()
        let result = try await task.value
        XCTAssertEqual(result.exitCode, 124)
        try await assertGone(mark)
    }

    /// Tasks run on threads where macOS blocks these signals, and a child starts with what its parent blocks.
    func testAChildHearsASignalFromAnyThread() async throws {
        for number in [SIGINT, SIGTERM] {
            let child = try await Task.detached {
                try ChildProcess.start(URL(fileURLWithPath: "/bin/sleep"), arguments: ["60"], environment: [:], folder: URL(fileURLWithPath: "/"),
                                       input: nil, output: URL(fileURLWithPath: "/dev/null"), errors: URL(fileURLWithPath: "/dev/null"))
            }.value
            XCTAssertTrue(ChildProcess.isRunning(child.mark))
            kill(child.mark.pid, number)
            let code = await child.waitForExit()
            XCTAssertEqual(code, 128 + number)
            XCTAssertFalse(ChildProcess.isRunning(child.mark))
        }
    }

    func testNothingTheAppHasOpenReachesAChild() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent(newID())
        let handle = open(file.path, O_RDWR | O_CREAT, 0o600)
        defer { close(handle); unlink(file.path) }
        let result = try await Command.run("/bin/sh", ["-c", "(echo x >&\(handle)) 2>/dev/null && echo leaked || echo closed"])
        XCTAssertEqual(result.output, "closed\n")
    }

    func testManyProgramsLeaveNoFilesOrThreadsBehind() async throws {
        _ = try await Command.run("/bin/echo", ["warm up"])
        func openFiles() -> Int { (0..<1024).filter { fcntl($0, F_GETFD) != -1 }.count }
        let before = openFiles()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for number in 0..<60 {
                group.addTask {
                    let result = try await Command.run("/bin/echo", ["\(number)"])
                    XCTAssertEqual(result.output, "\(number)\n")
                }
            }
            try await group.waitForAll()
        }
        XCTAssertLessThanOrEqual(openFiles(), before + 2)
    }

    /// Digits, so it can be part of a time to sleep and shows in the list of processes.
    private static func mark() -> String { String(Int.random(in: 100_000_000...999_999_999)) }
    private func count(_ mark: String) async throws -> Int {
        try await Command.run("/bin/ps", ["-axww", "-o", "command"]).output.split(separator: "\n").filter { $0.contains(mark) }.count
    }
    private func assertGone(_ mark: String, file: StaticString = #filePath, line: UInt = #line) async throws {
        let deadline = Date().addingTimeInterval(3)
        while try await count(mark) > 0 {
            if Date() > deadline { return XCTFail("Something is still running", file: file, line: line) }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
