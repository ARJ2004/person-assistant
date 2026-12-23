import Foundation

/// Reads Claude Code's `stream-json` output.
struct ClaudeStream: StreamReader {
    let allowedTools: Set<String>
    let wantsJSON: Bool
    let projectFolder: String
    private var hasShownLimits = false

    init(allowedTools: Set<String>, wantsJSON: Bool, projectFolder: String) {
        self.allowedTools = allowedTools; self.wantsJSON = wantsJSON; self.projectFolder = projectFolder
    }

    /// Claude Code adds these itself.
    private static let builtIn: Set<String> = ["StructuredOutput", "EndConversation"]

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
                .subtracting(allowedTools).subtracting(Self.builtIn)
            let servers = (object["mcp_servers"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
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

    private func usage(_ object: [String: Any]) -> [RunEvent] {
        guard let info = object["rate_limit_info"] as? [String: Any] else { return [] }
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
        let text = object["result"] as? String ?? ""
        let subtype = object["subtype"] as? String ?? ""
        // A failed sign-in and a plan limit arrive as "success" with is_error set.
        if object["is_error"] as? Bool == true || subtype != "success" {
            return .failed(Self.classify(text: text, subtype: subtype, code: object["api_error"] as? String,
                                         status: object["api_error_status"] as? Int))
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
        let lower = text.lowercased()
        if code == "no_credential" || status == 401 || lower.contains("not logged in") || lower.contains("/login")
            || lower.contains("oauth token has expired") { return .signedOut }
        if lower.contains("no conversation found") { return .conversationGone }
        if lower.contains("usage limit") || lower.contains("hit your limit") || lower.contains("limit reached")
            || lower.contains("session limit") || lower.contains("weekly limit") {
            return .planLimit(resets: resetTime(in: text))
        }
        if subtype == "error_max_turns" { return .turnLimit }
        if subtype == "error_max_structured_output_retries" { return .badAnswer("It didn't fit the expected form.") }
        if status == 429 || status == 529 || (status ?? 0) >= 500 || lower.contains("overloaded") { return .serviceBusy }
        return .other(text.isEmpty ? "Claude Code stopped without saying why." : String(text.prefix(600)))
    }

    /// "resets 3pm" and "resets at 3:30 pm" mean the next such time on this Mac. A Unix time after "|" is exact.
    static func resetTime(in text: String, now: Date = Date(), calendar: Calendar = .current) -> Date? {
        if let match = text.firstMatch(of: /\|(\d{10})/), let seconds = Double(match.1) {
            return Date(timeIntervalSince1970: seconds)
        }
        guard let match = text.lowercased().firstMatch(of: /resets\s+(?:at\s+)?(\d{1,2})(?::(\d{2}))?\s*(am|pm)/),
              var hour = Int(match.1), hour <= 12 else { return nil }
        hour = hour % 12 + (match.3 == "pm" ? 12 : 0)
        let parts = DateComponents(hour: hour, minute: match.2.flatMap { Int($0) } ?? 0)
        return calendar.nextDate(after: now, matching: parts, matchingPolicy: .nextTime)
    }

    func failure(errors: String, exitCode: Int32?) -> RunFailure {
        let text = errors.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty { return .crashed("Claude Code ended early\(exitCode.map { " with code \($0)" } ?? "").") }
        let known = Self.classify(text: text)
        if case .other = known { return .crashed(String(text.suffix(600))) }
        return known
    }
}
