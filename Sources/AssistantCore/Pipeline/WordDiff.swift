import Foundation

/// The words of a line, and which of them changed from one version of it to another.
public enum WordDiff {
    struct Word: Equatable, Sendable {
        /// In small letters, for comparing.
        var key: String
        var range: Range<String.Index>
    }
    /// Words that took the place of others, as positions in the two lists of words. One side can be empty.
    struct Change: Equatable, Sendable {
        var old: Range<Int>
        var new: Range<Int>
    }

    /// Letters and digits with what belongs inside a word: "don't", "1,20,000" and "2.5".
    private static let pattern = try? NSRegularExpression(
        pattern: #"[\p{L}\p{M}\p{N}\x{200C}\x{200D}]+(?:(?:['’](?=\p{L})|(?<=\p{N})[.,](?=\p{N}))[\p{L}\p{M}\p{N}\x{200C}\x{200D}]+)*"#)

    static func words(of text: String) -> [Word] {
        guard let pattern else { return [] }
        return pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { match in
            Range(match.range, in: text).map { Word(key: text[$0].lowercased().replacingOccurrences(of: "’", with: "'"), range: $0) }
        }
    }

    static func keys(of text: String) -> [String] { words(of: text).map(\.key) }

    static func changes(from old: [String], to new: [String]) -> [Change] {
        var removed: Set<Int> = [], inserted: Set<Int> = []
        for step in new.difference(from: old) {
            switch step {
            case .remove(let offset, _, _): removed.insert(offset)
            case .insert(let offset, _, _): inserted.insert(offset)
            }
        }
        var result: [Change] = [], i = 0, j = 0
        while i < old.count || j < new.count {
            let start = (i, j)
            while removed.contains(i) || inserted.contains(j) {
                if removed.contains(i) { i += 1 } else { j += 1 }
            }
            if (i, j) != start { result.append(Change(old: start.0..<i, new: start.1..<j)) } else { i += 1; j += 1 }
        }
        return result
    }

    /// The parts of `text` that weren't in `old`, for marking them on the screen.
    public static func changed(in text: String, from old: String) -> [Range<String.Index>] {
        let words = words(of: text)
        return changes(from: keys(of: old), to: words.map(\.key)).compactMap { span($0.new, of: words) }
    }

    static func span(_ range: Range<Int>, of words: [Word]) -> Range<String.Index>? {
        guard !range.isEmpty, words.indices.contains(range.lowerBound), words.indices.contains(range.upperBound - 1) else { return nil }
        return words[range.lowerBound].range.lowerBound..<words[range.upperBound - 1].range.upperBound
    }

    /// Where some words of the old version are in the new one. A change that only partly belongs to them comes along whole.
    static func follow(_ range: Range<Int>, through changes: [Change]) -> Range<Int> {
        /// How far a word that didn't change has moved.
        func moved(_ index: Int) -> Int {
            index + changes.prefix { $0.old.upperBound <= index }.reduce(0) { $0 + $1.new.count - $1.old.count }
        }
        guard !range.isEmpty else { return moved(range.lowerBound)..<moved(range.lowerBound) }
        let first = changes.first { $0.old.contains(range.lowerBound) }, last = changes.first { $0.old.contains(range.upperBound - 1) }
        let start = first?.new.lowerBound ?? moved(range.lowerBound), end = last?.new.upperBound ?? moved(range.upperBound - 1) + 1
        return start..<max(start, end)
    }

    /// Every place where these words stand one after the other. The places never overlap.
    static func places(of wanted: [String], in words: [String]) -> [Range<Int>] {
        guard !wanted.isEmpty, wanted.count <= words.count else { return [] }
        var result: [Range<Int>] = [], index = 0
        while index + wanted.count <= words.count {
            if Array(words[index..<(index + wanted.count)]) == wanted {
                result.append(index..<(index + wanted.count))
                index += wanted.count
            } else { index += 1 }
        }
        return result
    }

    /// A quote from the old version of a line, as those words stand in the new one. Nil when it can't be followed.
    static func quote(_ quote: String, from old: String, to new: String) -> String? {
        let before = words(of: old), after = words(of: new)
        guard let place = places(of: words(of: quote).map(\.key), in: before.map(\.key)).first else { return nil }
        let moved = follow(place, through: changes(from: before.map(\.key), to: after.map(\.key)))
        return span(moved, of: after).map { String(new[$0]) }
    }
}
