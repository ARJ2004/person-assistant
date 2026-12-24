// A stand-in for Claude Code, for tests only. It checks its own flags, then plays the part that FAKE_SCRIPT
// describes: a JSON file with one answer for each step, chosen by words in the prompt.
import Foundation

setvbuf(stdout, nil, _IONBF, 0)
let arguments = Array(CommandLine.arguments.dropFirst())
let environment = ProcessInfo.processInfo.environment

func value(_ flag: String) -> String? {
    arguments.firstIndex(of: flag).flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
}
func emit(_ object: [String: Any]) {
    let data = (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    print(String(decoding: data, as: UTF8.self))
}

struct Script: Codable {
    struct Step: Codable {
        var when: String
        /// JSON for a structured answer, or plain text for a chat.
        var answer: String?
        /// "crash", "hang", "stubborn", "signedOut", "limit", "badTools", "badToolsWithAnswer", "noTools", "noAnswer",
        /// "busy", "gone", "halfLine", "linger", "moreTools", "otherAccount", "smallModelRefused" or "newSession".
        var act: String?
        var delay: Double?
        /// Waits until this file is there, so a test decides when the run goes on.
        var waitFor: String?
        /// Files to write in the working folder before answering: name, then content.
        var edits: [String: String]?
        /// The message for "limit".
        var message: String?
        /// Used once, then the next step with the same words takes over.
        var once: Bool?
    }
    var signedIn: Bool?
    var method: String?
    var version: String?
    var steps: [Step]
}

let scriptURL = URL(fileURLWithPath: environment["FAKE_SCRIPT"] ?? "/dev/null")
let script = (try? JSONDecoder().decode(Script.self, from: Data(contentsOf: scriptURL))) ?? Script(steps: [])

if arguments == ["--version"] {
    print("\(script.version ?? "2.1.357") (Claude Code)")
    exit(0)
}
if arguments == ["auth", "status"] {
    let isIn = script.signedIn ?? true
    emit(["loggedIn": isIn, "authMethod": isIn ? script.method ?? "claude.ai" : "none", "apiProvider": "firstParty"])
    exit(isIn ? 0 : 1)
}

// The promises the app makes about every run.
func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data("fake-claude: \(text)\n".utf8))
    exit(2)
}
for flag in ["-p", "--restricted", "--strict-mcp-config", "--disable-slash-commands", "--no-chrome", "--settings",
             "--append-system-prompt-file", "--include-partial-messages"] where !arguments.contains(flag) { fail("\(flag) is missing") }
for name in ["ANTHROPIC_API_KEY", "ANTHROPIC_AUTH_TOKEN", "CLAUDE_CODE_OAUTH_TOKEN", "ANTHROPIC_BASE_URL"]
where environment[name] != nil { fail("\(name) reached the run") }
if value("--permission-prompts") != "none" { fail("prompts aren't refused") }

let prompt = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
let tools = (value("--tools") ?? "").split(separator: ",").map(String.init)
if tools.contains("Bash") || tools.contains("WebFetch") { fail("a run was given \(tools)") }

let config = environment["CLAUDE_CONFIG_DIR"] ?? NSHomeDirectory() + "/.claude"
let transcripts = URL(fileURLWithPath: config).appendingPathComponent("projects/fake")
let session = value("--resume") ?? value("--session-id") ?? UUID().uuidString.lowercased()
let transcript = transcripts.appendingPathComponent("\(session).jsonl")
/// As 2.1.357 does it: the reason comes in "errors", before any "init", and in the error output too.
func endBeforeStarting(_ reason: String) -> Never {
    emit(["type": "result", "subtype": "error_during_execution", "is_error": true, "num_turns": 0, "session_id": session, "errors": [reason]])
    FileHandle.standardError.write(Data("\(reason)\n".utf8))
    exit(1)
}
if arguments.contains("--resume"), !FileManager.default.fileExists(atPath: transcript.path) {
    endBeforeStarting("No conversation found with session ID: \(session)")
}
var earlier: [String] = []
if !arguments.contains("--no-session-persistence") {
    try? FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
    let old = (try? String(contentsOf: transcript, encoding: .utf8)) ?? ""
    earlier = old.split(separator: "\n").compactMap {
        ((try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: String])?["prompt"]
    }
    let line = (try? JSONSerialization.data(withJSONObject: ["prompt": prompt])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    try? (old + line + "\n").write(to: transcript, atomically: true, encoding: .utf8)
}
func isUsed(_ index: Int) -> Bool { FileManager.default.fileExists(atPath: scriptURL.path + ".used-\(index)") }
/// "Carry on" says nothing by itself, so what was asked earlier in the conversation counts too, newest first.
let match = ([prompt] + earlier.reversed()).lazy.compactMap { text in
    script.steps.enumerated().first { (text.contains($0.element.when) || $0.element.when.isEmpty) && !($0.element.once == true && isUsed($0.offset)) }
}.first
if let match, match.element.once == true { FileManager.default.createFile(atPath: scriptURL.path + ".used-\(match.offset)", contents: nil) }
let step = match?.element

if step?.act == "stubborn" { for number in [SIGINT, SIGTERM] { signal(number, SIG_IGN) } }
// Each prompt is also kept in one log, so tests can read what was sent. It's written once the step is chosen, so a test
// that has seen it can stop this run at once.
if let log = environment["FAKE_LOG"] {
    let entry = (try? JSONSerialization.data(withJSONObject: [
        "prompt": prompt, "arguments": arguments, "session": session, "folder": FileManager.default.currentDirectoryPath,
        "variables": environment.keys.sorted(), "pid": Int(getpid())])) ?? Data()
    // Appended in one write, so runs that go on together don't mix their lines.
    let file = open(log, O_WRONLY | O_CREAT | O_APPEND, 0o600)
    let line = [UInt8](entry + Data("\n".utf8))
    _ = write(file, line, line.count)
    close(file)
}

if step?.act == "gone" { endBeforeStarting("No conversation found with session ID: \(session)") }
if step?.act == "otherAccount", arguments.contains("--resume") {
    endBeforeStarting("This session was started with another account, and this run would send its history using a different one.")
}
/// Some versions continue a conversation under a new id.
let shownSession = step?.act == "newSession" && arguments.contains("--resume") ? UUID().uuidString.lowercased() : session
if shownSession != session { try? FileManager.default.copyItem(at: transcript, to: transcripts.appendingPathComponent("\(shownSession).jsonl")) }

let isUnsafe = step?.act?.hasPrefix("badTools") == true
let extraTools = isUnsafe ? ["Bash"] : step?.act == "moreTools" ? ["ToolSearch", "TaskCreate"] : []
if step?.act != "noTools" {
    emit(["type": "system", "subtype": "init", "session_id": shownSession, "claude_code_version": "2.1.357", "mcp_servers": [],
          "tools": tools + (arguments.contains("--json-schema") ? ["StructuredOutput"] : []) + extraTools])
}
emit(["type": "a_new_kind_of_event", "value": 1])
if !tools.isEmpty {
    emit(["type": "assistant", "message": ["content": [["type": "tool_use", "name": "Grep", "input": ["pattern": "order_total"]]]]])
}
Thread.sleep(forTimeInterval: step?.delay ?? 0.01)
if let file = step?.waitFor { while !FileManager.default.fileExists(atPath: file) { usleep(10_000) } }
for (name, content) in step?.edits ?? [:] {
    if !tools.contains("Edit") { fail("a run that only reads was asked to edit \(name)") }
    let file = URL(fileURLWithPath: name)
    try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    do { try Data(content.utf8).write(to: file) } catch { fail("can't write \(name)") }
}

func result(_ extra: [String: Any]) {
    emit(["type": "result", "subtype": "success", "is_error": false, "result": "", "session_id": shownSession].merging(extra) { $1 })
}
switch step?.act {
case "crash":
    FileHandle.standardError.write(Data("Something broke\n".utf8))
    exit(3)
case "halfLine":
    print("{\"type\":\"assistant\",\"message\":{\"cont", terminator: "")
    exit(143)
case "smallModelRefused" where value("--model") != nil:
    result(["is_error": true, "result": "There's an issue with the selected model (claude-small). It may not exist or you may not have access to it.",
            "api_error_status": 404])
    exit(1)
case "hang", "stubborn": while true { sleep(60) }
case "badTools": while true { sleep(60) }
case "signedOut": result(["is_error": true, "result": "Not logged in · Please run /login", "api_error": "no_credential"]); exit(1)
case "limit": result(["is_error": true, "result": "\(step?.message ?? "You've hit your limit · resets 3pm")"]); exit(1)
case "busy": result(["is_error": true, "result": "API Error: Overloaded", "api_error_status": 529]); exit(1)
case "noAnswer": result([:]); exit(0)
default: break
}
guard let answer = step?.answer else { fail("no step in the script fits this prompt: \(prompt.prefix(300))") }
if arguments.contains("--json-schema") {
    guard let object = try? JSONSerialization.jsonObject(with: Data(answer.utf8)) else { fail("the script's answer isn't JSON") }
    result(["structured_output": object])
    if step?.act == "linger" { while true { sleep(60) } }
} else {
    emit(["type": "stream_event", "event": ["type": "content_block_start", "content_block": ["type": "text"]]])
    for word in answer.split(separator: " ", omittingEmptySubsequences: false) {
        emit(["type": "stream_event", "event": ["type": "content_block_delta", "delta": ["type": "text_delta", "text": word + " "]]])
    }
    result(["result": answer])
}
