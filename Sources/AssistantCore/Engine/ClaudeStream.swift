import Foundation

/// Reads Claude Code's `stream-json` output.
struct ClaudeStream: StreamReader {
    let allowedTools: Set<String>
    let wantsJSON: Bool
    let projectFolder: String
    private var hasShownLimits = false
    /// When a limit that turned this run away ends, as Claude Code says it in a field of its own.
    private var refusedUntil: Date?

    init(allowedTools: Set<String>, wantsJSON: Bool, projectFolder: String) {
        self.allowedTools = allowedTools; self.wantsJSON = wantsJSON; self.projectFolder = projectFolder
    }

    /// Claude Code adds the first two itself. Versions and models differ in whether the others come along, even when
    /// they aren't asked for. None of them can read or change a project's file, run a command, or reach the network:
    /// they keep a list of steps for the run, load other tools (which would show in this same list) or give findings.
    private static let harmless: Set<String> = [
        "StructuredOutput", "EndConversation", "TaskCreate", "TaskGet", "TaskList", "TaskUpdate", "TodoWrite", "ToolSearch",
        "DeferredToolPlaceholder", "WaitForMcpServers", "ReportFindings", "EnterPlanMode", "ExitPlanMode", "AskUserQuestion"]

    mutating func read(_ line: Data) -> [RunEvent] {
        // A line we don't know is skipped: new kinds appear often.
        guard let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              let type = object["type"] as? String else { return [] }
        switch type {
        case "system": return system(object)
        case "assistant": return assistant(object)
        case "stream_event": return partial(object)
        case "rate_limit_event": return usage(object)
        case "result":
            let end = outcome(object)
            if case .answer = end, !hasShownLimits {
                return [.finished(.failed(.notAllowed(
                    "Claude Code didn't say which tools this run had, so its answer wasn't used. This can happen after an update.")))]
            }
            return [.finished(end)]
        default: return []
        }
    }

    private mutating func system(_ object: [String: Any]) -> [RunEvent] {
        switch object["subtype"] as? String {
        case "init":
            // The limits are checked against what the run really has, not only what was asked for.
            let extra = Set(object["tools"] as? [String] ?? ["unknown"])
                .subtracting(allowedTools).subtracting(Self.harmless)
            let servers = (object["mcp_servers"] as? [[String: Any]] ?? [])
                .filter { $0["status"] as? String != "disabled" }.map { $0["name"] as? String ?? "unknown" }
            guard extra.isEmpty, servers.isEmpty else {
                return [.finished(.failed(.unsafeTools((extra + servers).sorted())))]
            }
            hasShownLimits = true
            guard let id = object["session_id"] as? String else { return [] }
            return [.started(conversation: id, version: object["claude_code_version"] as? String),
                    .activity("Getting started")]
        case "api_retry": return [.activity("Claude is busy, trying again")]
        default: return []
        }
    }

    private func assistant(_ object: [String: Any]) -> [RunEvent] {
        guard object["parent_tool_use_id"] as? String == nil,
              let message = object["message"] as? [String: Any],
              let content = message["content"] as? [[String: Any]] else { return [] }
        return content.compactMap { part in
            switch part["type"] as? String {
            case "tool_use":
                return activity(part["name"] as? String ?? "", part["input"] as? [String: Any] ?? [:])
                    .map(RunEvent.activity)
            case "thinking": return .activity("Thinking it through")
            default: return nil
            }
        }
    }

    private func activity(_ tool: String, _ input: [String: Any]) -> String? {
        let path = (input["file_path"] as? String ?? input["path"] as? String).map(short)
        switch tool {
        case "Read": return "Reading \(path ?? "a file")"
        case "Grep": return "Searching for \"\(clipped(input["pattern"] as? String ?? "text"))\""
        case "Glob": return "Looking for files named \(clipped(input["pattern"] as? String ?? "like this"))"
        case "Edit", "Write": return "Editing \(path ?? "a file")"
        case "StructuredOutput": return "Writing the answer"
        default: return nil
        }
    }

    private func short(_ path: String) -> String {
        path.hasPrefix(projectFolder + "/") ? String(path.dropFirst(projectFolder.count + 1))
            : URL(fileURLWithPath: path).lastPathComponent
    }
    private func clipped(_ text: String) -> String { text.count > 60 ? text.prefix(57) + "..." : text }

    private func partial(_ object: [String: Any]) -> [RunEvent] {
        guard !wantsJSON, object["parent_tool_use_id"] as? String == nil,
              let event = object["event"] as? [String: Any] else { return [] }
        if event["type"] as? String == "content_block_delta", let delta = event["delta"] as? [String: Any],
           delta["type"] as? String == "text_delta", let text = delta["text"] as? String {
            return [.text(text)]
        }
        // Text before a tool call is a separate paragraph.
        if event["type"] as? String == "content_block_start", let block = event["content_block"] as? [String: Any],
           block["type"] as? String == "text" {
            return [.text("\n\n")]
        }
        return []
    }

    private mutating func usage(_ object: [String: Any]) -> [RunEvent] {
        guard let info = object["rate_limit_info"] as? [String: Any] else { return [] }
        if info["status"] as? String == "rejected" { refusedUntil = Self.date(info["resetsAt"] ?? info["resets_at"]) }
        let used = (info["utilization"] as? NSNumber)?.doubleValue
        return [.planUsage(PlanUsage(
            used: used.map { $0 > 1 ? $0 / 100 : $0 },
            resetsAt: Self.date(info["resetsAt"] ?? info["resets_at"]),
            isWarning: (info["status"] as? String).map { $0 != "allowed" } ?? false))]
    }

    static func date(_ value: Any?) -> Date? {
        guard let number = (value as? NSNumber)?.doubleValue, number > 0 else { return nil }
        return Date(timeIntervalSince1970: number > 1e11 ? number / 1000 : number)
    }

    private func outcome(_ object: [String: Any]) -> RunOutcome {
        // An answer or an API's refusal is in "result". What stopped the run itself is in "errors", which can also
        // hold notes meant for Claude Code's makers.
        let errors = (object["errors"] as? [String] ?? []).filter { !$0.hasPrefix("[") }.joined(separator: " ")
        let text = (object["result"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? errors
        let subtype = object["subtype"] as? String ?? ""
        // A failed sign-in and a plan limit arrive as "success" with is_error set.
        if object["is_error"] as? Bool == true || subtype != "success" {
            let failure = Self.classify(text: text, subtype: subtype, code: object["api_error"] as? String,
                                        status: object["api_error_status"] as? Int)
            if case .planLimit = failure, let refusedUntil, refusedUntil > Date() { return .failed(.planLimit(resets: refusedUntil)) }
            return .failed(failure)
        }
        guard wantsJSON else {
            let answer = text.trimmingCharacters(in: .whitespacesAndNewlines)
            return answer.isEmpty ? .failed(.noAnswer) : .answer(answer)
        }
        guard let output = object["structured_output"], JSONSerialization.isValidJSONObject(output),
              let data = try? JSONSerialization.data(withJSONObject: output) else { return .failed(.noAnswer) }
        return .answer(String(decoding: data, as: UTF8.self))
    }

    static func classify(text: String, subtype: String = "", code: String? = nil, status: Int? = nil) -> RunFailure {
        if subtype == "error_max_turns" { return .turnLimit }
        if subtype == "error_max_structured_output_retries" {
            let detail = text.components(separatedBy: "StructuredOutput error: ").dropFirst().last ?? ""
            return .badAnswer("It didn't fit the expected form." + (detail.isEmpty ? "" : " \(detail.prefix(400))"))
        }
        let lower = text.lowercased()
        func says(_ words: String...) -> Bool { words.contains { lower.contains($0) } }
        if code == "no_credential" || status == 401 || says(
            "not logged in", "/login", "login again", "login expired", "login reached its time limit", "oauth token has expired",
            "oauth token revoked", "oauth session expired") { return .signedOut }
        // The last ones can't go on as they are: they belong to another account, were ended or grew too long. The app has
        // everything it needs to start the step again in a new one.
        if says("no conversation found", "this session was started with", "ended this conversation", "prompt is too long",
                "context limit reached") { return .conversationGone }
        // "You've hit your session limit", and the same with weekly, Opus, monthly spend and so on.
        if lower.firstMatch(of: /hit your [^.\n]{0,60}\blimit\b/) != nil
            || says("hit your limit", "usage limit", "limit reached", "session limit", "weekly limit", "out of usage credits") {
            return .planLimit(resets: resetTime(in: text))
        }
        if status == 429 || status == 529 || (status ?? 0) >= 500 || lower.contains("overloaded") { return .serviceBusy }
        return .other(text.isEmpty ? "Claude Code stopped without saying why." : String(text.prefix(600)))
    }

    /// Reads "resets 3pm", "resets Mon 12:00am" and "resets Jul 15 at 12am (Australia/Melbourne)" as the next such time,
    /// in the place it names or else on this Mac. A Unix time after "|" is exact.
    static func resetTime(in text: String, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        if let match = text.firstMatch(of: /\|(\d{10})/), let seconds = Double(match.1) {
            return Date(timeIntervalSince1970: seconds)
        }
        let lower = text.lowercased()
        guard let match = lower.firstMatch(of: /resets\s+(?:at\s+)?(?<day>[a-z]{3,9}(?:\s+\d{1,2})?,?\s+(?:at\s+)?)?(?<hour>\d{1,2})(?::(?<minute>\d{2}))?\s*(?<half>am|pm)/),
              let hour = Int(match.hour), hour <= 12 else { return nil }
        var parts = DateComponents(hour: hour % 12 + (match.half == "pm" ? 12 : 0), minute: match.minute.flatMap { Int($0) } ?? 0)
        if let day = match.day {
            let words = day.split { !$0.isLetter && !$0.isNumber }.map(String.init)
            if words.count > 1, let number = Int(words[1]) {
                guard let month = months.firstIndex(of: String(words[0].prefix(3))) else { return nil }
                parts.month = month + 1
                parts.day = number
            } else {
                guard let weekday = weekdays.firstIndex(of: String(words[0].prefix(3))) else { return nil }
                parts.weekday = weekday + 1
            }
        }
        var calendar = calendar
        if let zone = text.firstMatch(of: /\(([A-Za-z_]+(?:\/[A-Za-z_+\-0-9]+)+|UTC)\)/).flatMap({ TimeZone(identifier: String($0.1)) }) {
            calendar.timeZone = zone
        }
        // No limit lasts longer than a week, so a later date was read wrong or has just passed.
        guard let next = calendar.nextDate(after: now, matching: parts, matchingPolicy: .nextTime),
              next.timeIntervalSince(now) < 8 * 86400 else { return nil }
        return next
    }
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let weekdays = ["sun", "mon", "tue", "wed", "thu", "fri", "sat"]

    func failure(errors: String, exitCode: Int32?) -> RunFailure {
        let text = errors.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .crashed("Claude Code ended early\(exitCode.map { " with code \($0)" } ?? "").") }
        let known = Self.classify(text: text)
        if case .other = known { return .crashed(String(text.suffix(600))) }
        return known
    }
}
