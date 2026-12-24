import Foundation

/// One stretch of speech and what was heard in it.
struct Stretch {
    let duration: TimeInterval
    /// Nil when there's only one model, and so nothing to choose.
    let guess: LanguageGuess?
    /// What the general model heard, without what it made up.
    let first: [RawSegment]
    /// What the Hinglish model heard, or nothing when it wasn't asked.
    var second: [RawSegment] = []

    var needsSecond: Bool { guess.map { StretchChoice.needsSecondModel($0, first: first) } ?? false }

    /// The lines to keep.
    var lines: [RawSegment] {
        guard let guess else { return first }
        return StretchChoice.keepsSecond(guess, first: first, second: second)
            ? StretchChoice.lines(second, beside: first) : StretchChoice.lines(first, beside: second)
    }
}

/// Decides, for one stretch of speech, which model does it and whose text is kept.
///
/// The limits were measured on open recordings of real speech. docs/SPEECH.md has the numbers and how to get them again.
enum StretchChoice {
    static let english = "en"
    static let hindi = "hi"

    /// Surer than this that it's English, the general model's text is kept without asking the other one.
    static let clearlyEnglish = 0.9

    /// True when the Hinglish model has to hear the stretch too.
    static func needsSecondModel(_ guess: LanguageGuess, first: [RawSegment]) -> Bool {
        if guess.code == hindi { return true }
        return guess.code == english && (guess.probability < clearlyEnglish || first.isEmpty)
    }

    /// True when the Hinglish model's text is the better one. Both come without what the models made up.
    static func keepsSecond(_ guess: LanguageGuess, first: [RawSegment], second: [RawSegment]) -> Bool {
        guard !second.isEmpty else { return false }
        guard !first.isEmpty else { return true }
        return guess.code == hindi
    }

    /// Puts the version that isn't kept next to the lines it belongs to, by time.
    static func lines(_ kept: [RawSegment], beside other: [RawSegment]) -> [RawSegment] {
        guard !kept.isEmpty else { return [] }
        var texts = [[String]](repeating: [], count: kept.count)
        for line in other {
            let shared = kept.map { min($0.end, line.end) - max($0.start, line.start) }
            // Without any overlap, the nearest line has the largest value too.
            if let place = shared.indices.max(by: { shared[$0] < shared[$1] }) { texts[place].append(line.text) }
        }
        return zip(kept, texts).map { line, texts in
            var line = line
            let text = texts.joined(separator: " ")
            let key = HallucinationFilter.key(text)
            line.otherText = key.isEmpty || key == HallucinationFilter.key(line.text) ? nil : text
            return line
        }
    }
}
