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

    var needsSecond: Bool { guess.map(StretchChoice.needsSecondModel) ?? false }

    /// The lines to keep.
    var lines: [RawSegment] {
        if !second.isEmpty { return StretchChoice.lines(second, beside: first) }
        guard needsSecond else { return first }
        // The Hinglish model heard nothing here, so the general one's Hindi is what there is.
        return first.map {
            var line = $0
            line.text = EnglishLetters.write(line.text)
            return line
        }
    }
}

extension LanguageGuess {
    /// In the open recordings, English was always surer than this, whoever spoke. Hindi with many English words in
    /// it, or a switch in the middle, was not.
    static let clearlyEnglish = 0.99

    var isClearlyEnglish: Bool { code == StretchChoice.english && probability >= Self.clearlyEnglish }
}

/// Decides, for one stretch of speech, which model does it.
///
/// Where the Hinglish model hears anything, its text is kept: on Hindi and on both in one sentence it made fewer
/// mistakes than the general one. The other text stays next to it for the correction. The limits were measured on
/// open recordings of real speech. docs/SPEECH.md has the numbers and how to get them again.
enum StretchChoice {
    static let english = "en"
    static let hindi = "hi"

    /// True when the Hinglish model has to hear the stretch too. It knows no third language.
    static func needsSecondModel(_ guess: LanguageGuess) -> Bool {
        [english, hindi].contains(guess.code) && !guess.isClearlyEnglish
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
