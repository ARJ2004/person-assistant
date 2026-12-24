import Foundation

/// One pasted message, cut into the parts the user marks. Only the places of the cuts change, never the words (INP-5).
struct MessageCut: Equatable {
    /// The message in order, piece by piece. Joined together they give the message back.
    let pieces: [String]
    /// The pieces that start a new request. The first piece always does, so it isn't listed.
    private(set) var starts: Set<Int>

    /// Nil when there's only one piece, so nothing to cut.
    init?(_ text: String) {
        guard text.contains(where: { !$0.isWhitespace }) else { return nil }
        var pieces = Self.lines(of: text)
        if pieces.count < 2 { pieces = Self.sentences(of: text) }
        guard pieces.count > 1 else { return nil }
        self.pieces = pieces
        starts = Self.likelyStarts(in: pieces)
    }

    var parts: [String] {
        var result: [String] = []
        for (index, piece) in pieces.enumerated() {
            if index == 0 || starts.contains(index) { result.append(piece) } else { result[result.count - 1] += piece }
        }
        return result.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    mutating func toggle(_ index: Int) {
        guard index > 0, pieces.indices.contains(index) else { return }
        if starts.remove(index) == nil { starts.insert(index) }
    }

    /// Lines, each with the blank lines after it.
    private static func lines(of text: String) -> [String] {
        var result: [String] = [], lead = ""
        for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
            let isBlank = line.allSatisfy(\.isWhitespace)
            if isBlank {
                if result.isEmpty { lead += line + "\n" } else { result[result.count - 1] += line + "\n" }
            } else {
                result.append(lead + line + "\n")
                lead = ""
            }
        }
        // The last line gained a line break that the message doesn't have.
        if let last = result.last { result[result.count - 1] = String(last.dropLast()) }
        return result
    }

    private static func sentences(of text: String) -> [String] {
        var result: [String] = []
        text.enumerateSubstrings(in: text.startIndex..., options: [.bySentences, .substringNotRequired]) { _, _, range, _ in
            result.append(String(text[range]))
        }
        return result
    }

    /// A numbered or bulleted line most likely starts a new request, and what comes before the list belongs to its first item.
    /// Without a list, the text after a blank line does.
    private static func likelyStarts(in pieces: [String]) -> Set<Int> {
        let listItems = pieces.indices.filter { isListItem(pieces[$0]) }
        if listItems.count > 1 { return Set(listItems.dropFirst()) }
        return Set(pieces.indices.dropFirst().filter { pieces[$0 - 1].filter { $0 == "\n" }.count > 1 })
    }
    static func isListItem(_ line: String) -> Bool {
        line.firstMatch(of: #/^\s*(?:\d{1,2}[.):]|[-*•])\s+\S/#) != nil
    }
}
