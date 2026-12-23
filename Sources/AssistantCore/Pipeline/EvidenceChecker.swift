import Foundation

/// Compares what the AI quoted with the real files. The final label on a claim comes from here, never
/// from the AI's word alone (RPT-3).
struct EvidenceChecker: Sendable {
    let folders: [URL]

    /// The real file, only when it's inside one of the project's folders after links are followed.
    func resolve(_ path: String) -> URL? {
        for folder in folders {
            let root = folder.resolvingSymlinksInPath().standardizedFileURL.path
            let candidates = path.hasPrefix("/") ? [URL(fileURLWithPath: path)]
                : [folder.appendingPathComponent(path), folder.deletingLastPathComponent().appendingPathComponent(path)]
            for candidate in candidates {
                let real = candidate.resolvingSymlinksInPath().standardizedFileURL
                if real.path.hasPrefix(root + "/"), FileManager.default.isReadableFile(atPath: real.path) { return real }
            }
        }
        return nil
    }

    private static func squeezed(_ text: String) -> String { String(text.filter { !$0.isWhitespace }) }

    /// True when the quote is in the file within three lines of the stated line, ignoring spacing.
    func matches(file: String, line: Int, quote: String) -> Bool {
        let wanted = Self.squeezed(quote)
        guard wanted.count >= 3, let url = resolve(file),
              let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 5_000_000,
              let text = try? String(contentsOf: url, encoding: .utf8) else { return false }
        let lines = text.components(separatedBy: .newlines)
        let length = quote.components(separatedBy: .newlines).count
        let first = max(0, line - 4), last = min(lines.count, line + 3 + length)
        guard first < last else { return false }
        return Self.squeezed(lines[first..<last].joined()).contains(wanted)
    }

    func checked(_ claim: Claim) -> Claim {
        var result = claim
        result.evidence = claim.evidence.map { evidence in
            var evidence = evidence
            evidence.matches = matches(file: evidence.file, line: evidence.line, quote: evidence.quote)
            return evidence
        }
        return result
    }

    /// All three must hold: our quotes match, the second run agrees, and its own quote matches too.
    func judge(_ claim: Claim, with verdict: CheckOutput.Item?) -> Claim {
        var result = claim
        let own = claim.evidence.filter { !$0.fromCheck }
        guard claim.status == .found else {
            result.verdict = .notConfirmed
            result.note = claim.status == .guess ? "The report marks this as a guess." : "Searched for and not found."
            return result
        }
        guard let verdict else {
            result.verdict = .notConfirmed
            result.note = "The second check didn't cover this."
            return result
        }
        let second = verdict.evidence.map {
            Evidence(file: $0.file, line: $0.line, quote: $0.quote, fromCheck: true,
                     matches: matches(file: $0.file, line: $0.line, quote: $0.quote))
        }
        result.evidence = own + second
        let ownMatches = !own.isEmpty && own.allSatisfy { $0.matches == true }
        let secondMatches = second.contains { $0.matches == true }
        if verdict.verdict == .confirmed && ownMatches && secondMatches {
            result.verdict = .confirmed
            result.note = verdict.note
        } else {
            result.verdict = .notConfirmed
            result.note = verdict.verdict != .confirmed ? verdict.note
                : ownMatches ? "The second check gave no quote that matches the file."
                : "The quote doesn't match the file, so check this yourself."
        }
        return result
    }
}

/// Looks for the parts a safe data change needs. A text check, not proof that the script is right.
public enum DataChangeCheck {
    public static func warnings(for change: ReportBody.DataChange) -> [String] {
        let script = change.script.lowercased()
        var result: [String] = []
        if !script.contains("begin") && !script.contains("transaction") {
            result.append("The script doesn't seem to run in one transaction.")
        }
        if script.firstMatch(of: /create\s+(temp\s+|temporary\s+)?table|insert\s+into|select\s+[\s\S]*?\binto\b/) == nil {
            result.append("The script doesn't seem to save the old values first.")
        }
        if script.firstMatch(of: /rowcount|row_count|raise|rollback|throw|signal|assert/) == nil {
            result.append("The script doesn't seem to stop when the row count is wrong.")
        }
        if change.undoScript.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            result.append("There's no undo script.")
        }
        return result
    }
}

/// Finds text that looks like a live password or key. Used before anything is saved or copied.
public enum SecretFinder {
    nonisolated(unsafe) private static let patterns: [(String, Regex<Substring>)] = [
        ("a private key", /-----BEGIN [A-Z ]*PRIVATE KEY-----/),
        ("an AWS key", /\bAKIA[0-9A-Z]{16}\b/),
        ("a GitHub token", /\bgh[pousr]_[A-Za-z0-9]{30,}\b/),
        ("a Slack token", /\bxox[abprs]-[A-Za-z0-9-]{10,}/),
        ("an API key", /\bsk-[A-Za-z0-9_-]{20,}/),
        ("a Google key", /\bAIza[0-9A-Za-z_-]{35}\b/),
        ("a password in a web address", /[a-z][a-z0-9+.-]*:\/\/[^\s:\/@]+:[^\s@\/]{3,}@/)
    ]
    public static func find(in text: String) -> String? {
        for (name, pattern) in patterns where text.firstMatch(of: pattern) != nil { return name }
        if text.firstMatch(of: /(?i)\b(password|passwd|pwd|secret|api[_-]?key|token)\b\s*[:=]\s*["']?[^\s"']{8,}/) != nil {
            return "a password or key"
        }
        return nil
    }
}
