// A stand-in for Claude Code, for tests only. It checks its own flags, then plays the part that FAKE_SCRIPT
// describes: a JSON file with one answer for each step, chosen by the first words of the task.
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
        /// "crash", "hang", "signedOut", "limit", "badTools", "noAnswer" or "busy".
        var act: String?
        var delay: Double?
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
             "--append-system-prompt-file"] where !arguments.contains(flag) { fail("\(flag) is missing") }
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
if arguments.contains("--resume"), !FileManager.default.fileExists(atPath: transcript.path) {
    FileHandle.standardError.write(Data("No conversation found with session ID: \(session)\n".utf8))
    exit(1)
}
if !arguments.contains("--no-session-persistence") {
    try? FileManager.default.createDirectory(at: transcripts, withIntermediateDirectories: true)
    let old = (try? String(contentsOf: transcript, encoding: .utf8)) ?? ""
    let line = (try? JSONSerialization.data(withJSONObject: ["prompt": prompt])).map { String(decoding: $0, as: UTF8.self) } ?? ""
    try? (old + line + "\n").write(to: transcript, atomically: true, encoding: .utf8)
}
// Each prompt is also kept in one log, so tests can read what was sent.
if let log = environment["FAKE_LOG"] {
    let entry = (try? JSONSerialization.data(withJSONObject: [
        "prompt": prompt, "arguments": arguments, "session": session, "folder": FileManager.default.currentDirectoryPath])) ?? Data()
    if !FileManager.default.fileExists(atPath: log) { FileManager.default.createFile(atPath: log, contents: nil) }
    if let handle = FileHandle(forWritingAtPath: log) {
        handle.seekToEndOfFile(); handle.write(entry + Data("\n".utf8)); try? handle.close()
    }
}

func isUsed(_ index: Int) -> Bool { FileManager.default.fileExists(atPath: scriptURL.path + ".used-\(index)") }
let match = script.steps.enumerated().first { prompt.contains($0.element.when) && !($0.element.once == true && isUsed($0.offset)) }
if let match, match.element.once == true { FileManager.default.createFile(atPath: scriptURL.path + ".used-\(match.offset)", contents: nil) }
let step = match?.element

emit(["type": "system", "subtype": "init", "session_id": session, "claude_code_version": "2.1.357", "mcp_servers": [],
      "tools": tools + (arguments.contains("--json-schema") ? ["StructuredOutput"] : []) + (step?.act == "badTools" ? ["Bash"] : [])])
emit(["type": "a_new_kind_of_event", "value": 1])
if !tools.isEmpty {
    emit(["type": "assistant", "message": ["content": [["type": "tool_use", "name": "Grep", "input": ["pattern": "order_total"]]]]])
}
Thread.sleep(forTimeInterval: step?.delay ?? 0.05)

func result(_ extra: [String: Any]) {
    emit(["type": "result", "subtype": "success", "is_error": false, "result": "", "session_id": session].merging(extra) { $1 })
}
switch step?.act {
case "crash":
    FileHandle.standardError.write(Data("Something broke\n".utf8))
    exit(3)
case "hang": while true { sleep(60) }
case "badTools": while true { sleep(60) }
case "signedOut": result(["is_error": true, "result": "Not logged in · Please run /login", "api_error": "no_credential"]); exit(1)
case "limit": result(["is_error": true, "result": "You've hit your limit · resets 3pm"]); exit(1)
case "busy": result(["is_error": true, "result": "API Error: Overloaded", "api_error_status": 529]); exit(1)
case "noAnswer": result([:]); exit(0)
default: break
}
guard let answer = step?.answer else { fail("no step in the script fits this prompt: \(prompt.prefix(300))") }
if arguments.contains("--json-schema") {
    guard let object = try? JSONSerialization.jsonObject(with: Data(answer.utf8)) else { fail("the script's answer isn't JSON") }
    result(["structured_output": object])
} else {
    emit(["type": "stream_event", "event": ["type": "content_block_start", "content_block": ["type": "text"]]])
    for word in answer.split(separator: " ", omittingEmptySubsequences: false) {
        emit(["type": "stream_event", "event": ["type": "content_block_delta", "delta": ["type": "text_delta", "text": word + " "]]])
    }
    result(["result": answer])
}
