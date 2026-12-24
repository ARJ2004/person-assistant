import Foundation

/// Compares what the AI quoted with the real files. The final label on a claim comes from here, never
/// from the AI's word alone (RPT-3).
struct EvidenceChecker: Sendable {
    typealias Quote = ReportBody.ClaimDraft.Quote

    let folders: [URL]
    private var known: [Quote: Bool] = [:]

    init(folders: [URL]) { self.folders = folders }

    /// The real file, only when it's inside one of the project's folders after links are followed.
    func resolve(_ path: String) -> URL? { places(of: path).first }

    /// A path such as src/index.ts can be in more than one of the project's folders.
    private func places(of path: String) -> [URL] {
        var result: [URL] = []
        for folder in folders {
            let root = folder.resolvingSymlinksInPath().standardizedFileURL.path
            let candidates = path.hasPrefix("/") ? [URL(fileURLWithPath: path)]
                : [folder.appendingPathComponent(path), folder.deletingLastPathComponent().appendingPathComponent(path)]
            for candidate in candidates {
                let real = candidate.resolvingSymlinksInPath().standardizedFileURL
                var isFolder: ObjCBool = false
                if real.path.hasPrefix(root + "/"), FileManager.default.fileExists(atPath: real.path, isDirectory: &isFolder),
                   !isFolder.boolValue, FileManager.default.isReadableFile(atPath: real.path), !result.contains(real) { result.append(real) }
            }
        }
        return result
    }

    /// Compares these quotes now, reading each file once, and remembers the answers.
    func comparing(_ quotes: [Quote]) -> EvidenceChecker {
        var result = self
        for (file, group) in Dictionary(grouping: quotes, by: \.file) {
            let contents = places(of: file).compactMap(Self.lines)
            for quote in group { result.known[quote] = contents.contains { Self.holds($0, quote) } }
        }
        return result
    }

    /// True when the quote is in the file within three lines of the stated line, ignoring spacing.
    func matches(file: String, line: Int, quote: String) -> Bool {
        let wanted = Quote(file: file, line: line, quote: quote)
        return known[wanted] ?? places(of: file).contains { Self.lines(of: $0).map { Self.holds($0, wanted) } ?? false }
    }

    private static func lines(of url: URL) -> [String]? {
        guard let size = try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize, size < 5_000_000,
              let data = try? Data(contentsOf: url),
              let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1) else { return nil }
        return split(text)
    }

    /// Windows and Unix line ends count the same, as they do in an editor.
    private static func split(_ text: String) -> [String] {
        text.split(omittingEmptySubsequences: false) { $0 == "\n" || $0 == "\r\n" || $0 == "\r" }.map(String.init)
    }
    private static func squeezed(_ text: String) -> String { String(text.filter { !$0.isWhitespace }) }

    private static func holds(_ lines: [String], _ quote: Quote) -> Bool {
        let wanted = squeezed(quote.quote)
        // The line number comes from the AI, so it can be anything.
        guard wanted.count >= 3, quote.line > -4, quote.line <= lines.count + 3 else { return false }
        let length = split(quote.quote.trimmingCharacters(in: .newlines)).count
        let first = max(0, quote.line - 4), last = min(lines.count, quote.line + 2 + length)
        return first < last && squeezed(lines[first..<last].joined()).contains(wanted)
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
