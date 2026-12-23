@testable import AssistantCore
import XCTest

final class CodexTests: AppTestCase {
    private var home: URL { app.base.appendingPathComponent("codex-home") }

    private func spec(_ access: Access = .readProject, _ mode: ConversationMode, schema: String? = Schemas.sort, images: [String] = []) -> RunSpec {
        RunSpec(access: access, conversation: mode, workingFolder: app.code.path, prompt: "PROMPT", rules: "RULES", schema: schema, maxTurns: 1, timeout: 20, images: images)
    }

    /// A shell script that keeps what it was given and plays back lines, like `codex exec --json`.
    private func engine(_ lines: [String], accepts: Bool = true, status: String = "Logged in using ChatGPT", version: String = "codex-cli 0.160.0") throws -> CodexEngine {
        let program = app.base.appendingPathComponent("codex"), output = app.base.appendingPathComponent("codex.jsonl")
        try Data((lines.joined(separator: "\n") + "\n").utf8).write(to: output)
        try Data("""
            #!/bin/sh
            if [ "$1" = "--version" ]; then echo "\(version)"; exit 0; fi
            if [ "$1" = "login" ]; then echo "\(status)" >&2; exit 0; fi
            printf '%s\\n' "$@" > "\(app.base.path)/codex.arguments"
            cat > "\(app.base.path)/codex.input"
            env > "\(app.base.path)/codex.environment"
            cat "\(output.path)"
            """.utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        let home = home
        return CodexEngine {
            var options = CodexEngine.Options(program: program, acceptedLimits: accepts)
            options.extraEnvironment = ["CODEX_HOME": home.path]
            return options
        }
    }
    private func run(_ engine: CodexEngine, _ spec: RunSpec) async throws -> [RunEvent] {
        let folder = app.base.appendingPathComponent(newID())
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var events: [RunEvent] = []
        for await event in try await engine.launch(spec, folder: folder, probe: await engine.probe()).events { events.append(event) }
        return events
    }

    func testARun() async throws {
        setenv("OPENAI_API_KEY", "made-up", 1)
        defer { unsetenv("OPENAI_API_KEY") }
        let engine = try engine([
            #"{"type":"thread.started","thread_id":"t1"}"#, #"{"type":"turn.started"}"#,
            #"{"type":"item.started","item":{"type":"command_execution","command":"rg x"}}"#, #"{"type":"item.completed","item":{"type":"reasoning","text":"hm"}}"#,
            #"{"type":"item.completed","item":{"type":"agent_message","text":"thinking aloud"}}"#,
            #"{"type":"item.completed","item":{"type":"agent_message","text":"{\"a\":1}"}}"#, #"{"type":"turn.completed","usage":{}}"#])
        let probe = await engine.probe()
        XCTAssertTrue(probe.isReady)
        XCTAssertEqual(probe.version, "0.160.0")
        let events = try await run(engine, spec(.readProject, .new("ours")))
        XCTAssertEqual(events, [.started(conversation: "t1", version: nil), .activity("Getting started"), .activity("Searching the project"), .activity("Thinking it through"),
                                .finished(.answer(#"{"a":1}"#))])
        let input = try String(contentsOf: app.base.appendingPathComponent("codex.input"), encoding: .utf8)
        XCTAssertEqual(input, "RULES\n\nPROMPT")
        XCTAssertFalse(try String(contentsOf: app.base.appendingPathComponent("codex.arguments"), encoding: .utf8).contains("PROMPT"))
        XCTAssertFalse(try String(contentsOf: app.base.appendingPathComponent("codex.environment"), encoding: .utf8).contains("OPENAI_API_KEY"))
    }

    func testNothingStartsBeyondItsLimits() async throws {
        do {
            _ = try await run(try engine([], accepts: false), spec(.readProject, .oneOff))
            XCTFail("It started without a yes")
        } catch { XCTAssertTrue(error.localizedDescription.contains("weaker limits"), error.localizedDescription) }
        do {
            _ = try await run(try engine([]), spec(.editCopy, .oneOff))
            XCTFail("It was allowed to edit")
        } catch { XCTAssertTrue(error.localizedDescription.contains("isn't used to change code"), error.localizedDescription) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.base.appendingPathComponent("codex.arguments").path))
    }

    func testArguments() {
        let folder = URL(fileURLWithPath: "/runs/a")
        let new = CodexEngine.arguments(for: spec(.readProject, .new("ours"), images: ["/i.png"]), folder: folder)
        XCTAssertEqual(new.first, "exec")
        XCTAssertEqual(new.last, "-", "The prompt comes on standard input")
        XCTAssertEqual(new.firstIndex(of: "--sandbox").map { new[$0 + 1] }, "read-only")
        XCTAssertEqual(new.firstIndex(of: "-C").map { new[$0 + 1] }, app.code.path)
        XCTAssertEqual(new.firstIndex(of: "--image").map { new[$0 + 1] }, "/i.png")
        XCTAssertEqual(new.firstIndex(of: "--output-schema").map { new[$0 + 1] }, "/runs/a/schema.json")
        XCTAssertFalse(new.contains("ours"), "Codex picks its own id")
        XCTAssertFalse(new.contains("--ephemeral"))
        XCTAssertTrue(CodexEngine.arguments(for: spec(.nothing, .oneOff), folder: folder).contains("--ephemeral"))
        let resumed = CodexEngine.arguments(for: spec(.readProject, .resume("t1"), schema: nil), folder: folder)
        XCTAssertEqual(Array(resumed.prefix(3)), ["exec", "resume", "t1"])
        XCTAssertTrue(resumed.contains("sandbox_mode=\"read-only\""))
        XCTAssertFalse(resumed.contains("--output-schema"))
        for list in [new, resumed] {
            for flag in ["--json", "--ignore-user-config"] { XCTAssertTrue(list.contains(flag)) }
            XCTAssertFalse(list.contains { $0.contains("workspace-write") || $0.contains("danger") || $0.contains("full-auto") })
        }
    }

    func testChatFailuresAndSignIn() async throws {
        let chat = try await run(try engine([
            #"{"type":"thread.started","thread_id":"t"}"#, #"{"type":"item.completed","item":{"type":"agent_message","text":"One."}}"#,
            #"{"type":"item.completed","item":{"type":"agent_message","text":"Two."}}"#, #"{"type":"turn.completed"}"#]), spec(.readProject, .oneOff, schema: nil))
        XCTAssertEqual(chat.suffix(3), [.text("One."), .text("\n\nTwo."), .finished(.answer("Two."))])
        let failed = try await run(try engine([#"{"type":"turn.failed","error":{"message":"You've hit your usage limit. Resets at 3pm"}}"#]), spec(.readProject, .oneOff))
        guard case .finished(.failed(.planLimit(let resets)))? = failed.last else { return XCTFail("\(failed)") }
        XCTAssertNotNil(resets)
        let early = try await run(try engine([]), spec(.readProject, .oneOff))
        XCTAssertEqual(early, [.finished(.failed(.crashed("Codex ended early with code 0.")))])
        XCTAssertEqual(CodexStream.classify("thread not found: x"), .conversationGone)
        XCTAssertEqual(CodexStream.classify("unexpected status 401"), .signedOut)
        XCTAssertEqual(CodexStream.classify("stream disconnected before completion"), .serviceBusy)
        XCTAssertEqual(CodexStream.classify(""), .other("Codex stopped without saying why."))

        for (status, version, expected) in [
            ("Not logged in", "codex-cli 0.160.0", RunFailure.signedOut), ("Logged in using an API key - sk-***", "codex-cli 0.160.0", .notSubscription("api_key")),
            ("???", "codex-cli 0.160.0", .cantConfirmSignIn("Codex didn't answer when asked who is signed in.")), ("Logged in using ChatGPT", "codex-cli 0.90.1", .tooOld("0.90.1"))] {
            let probe = await (try engine([], status: status, version: version)).probe()
            XCTAssertEqual(RunCenter.problem(with: probe), expected)
        }
    }

    func testItsOwnConversations() async throws {
        let engine = try engine([]), id = newID(), folder = home.appendingPathComponent("sessions/2026/12/23")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("rollout-2026-12-23T10-00-00-\(id).jsonl"), other = folder.appendingPathComponent("rollout-2026-12-23T10-00-00-\(newID()).jsonl")
        for url in [file, other] { try Data().write(to: url) }
        var canResume = await engine.canResume(id)
        XCTAssertTrue(canResume)
        canResume = await engine.canResume("rollout")
        XCTAssertFalse(canResume, "Only a whole id counts")
        await engine.forget("2026")
        await engine.forget(id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: file.path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: other.path))
    }

    func testTheStrictSchema() throws {
        let text = try StrictSchema.convert(Schemas.investigate(questionsLeft: 2, mayAnswer: true))
        let root = try XCTUnwrap(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
        /// Every object lists all its properties as required and allows no others.
        func check(_ node: Any) {
            if let list = node as? [Any] { return list.forEach(check) }
            guard let object = node as? [String: Any] else { return }
            if object["type"] as? String == "object" {
                XCTAssertEqual(Set(object["required"] as? [String] ?? []), Set((object["properties"] as? [String: Any] ?? [:]).keys))
                XCTAssertEqual(object["additionalProperties"] as? Bool, false)
            }
            object.values.forEach(check)
        }
        check(root)
        let properties = try XCTUnwrap(root["properties"] as? [String: Any])
        let answer = try XCTUnwrap((properties["answer"] as? [String: Any])?["anyOf"] as? [[String: Any]])
        XCTAssertEqual(answer.compactMap { $0["type"] as? String }, ["string", "null"])
        XCTAssertNil((properties["outcome"] as? [String: Any])?["anyOf"], "What was required stays plain")
        // What Codex sends back for "not there" reads as not there.
        let output = try JSON.decode(InvestigateOutput.self, from: #"{"outcome":"answer","answer":"Yes","questions":null,"report":null,"guide_line":null}"#)
        XCTAssertNil(output.report)
        let gather = try JSON.decode(GatherOutput.self, from: #"{"places":[{"kind":"table","name":"a","file":null,"line":null,"why":"b"}],"similar":[],"guesses":[],"questions":[]}"#)
        XCTAssertNil(gather.places[0].line)
    }
}
