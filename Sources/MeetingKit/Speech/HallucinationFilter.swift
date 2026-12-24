import Foundation

/// Throws out words that Whisper made up.
///
/// Given noise or near silence, Whisper writes the lines that end many videos it was trained on, or
/// repeats itself. No single sign is proof, so what is dropped has to look wrong in more than one way,
/// or be something nobody says.
enum HallucinationFilter {
    static func clean(_ segments: [RawSegment]) -> [RawSegment] {
        var kept: [RawSegment] = []
        for var segment in segments.sorted(by: { $0.start < $1.start }) {
            segment.text = collapseLoops(removingNotes(from: segment.text))
            guard !key(segment.text).isEmpty, !isMadeUp(segment) else { continue }
            kept.append(segment)
        }
        return withoutRepeats(kept)
    }

    /// The same line three times or more in a row is the model stuck, so one is kept.
    private static func withoutRepeats(_ segments: [RawSegment]) -> [RawSegment] {
        var result: [RawSegment] = []
        var index = 0
        while index < segments.count {
            var end = index + 1
            while end < segments.count, key(segments[end].text) == key(segments[index].text) { end += 1 }
            result += end - index >= 3 ? [segments[index]] : Array(segments[index..<end])
            index = end
        }
        return result
    }

    static func isMadeUp(_ segment: RawSegment) -> Bool {
        let text = key(segment.text)
        if saysNothing(text) { return true }
        if creditLines.contains(where: text.contains) { return true }
        if segment.loudness < -62 { return true }
        if segment.noSpeech > 0.6, segment.confidence < -0.7 { return true }
        if segment.noSpeech > 0.9, segment.confidence < -0.4 { return true }
        if segment.compression > 2.8 { return true }
        if segment.confidence < -1.6 { return true }
        guard phantomLines.contains(text) else { return false }
        return segment.noSpeech > 0.25 || segment.loudness < -50 || segment.confidence < -0.6
    }

    /// "nan" is "not a number", which got into the text the Hinglish model was trained with wherever there was
    /// none. It writes that for a stretch it can't read, or for the start of one. "Naan" and "nan bread" stay.
    private static func saysNothing(_ key: String) -> Bool {
        key.split(separator: " ").allSatisfy { $0 == "nan" }
    }

    /// Nobody says these in a meeting.
    private static let creditLines = [
        "amara org", "subtitles by", "subtitled by", "captions by", "transcribed by", "transcription by",
        "thanks for watching", "thank you for watching", "like share and subscribe", "subscribe to my channel",
        "subscribe to the channel", "चैनल को सब्सक्राइब", "देखने के लिए धन्यवाद", "channel ko subscribe"
    ]

    /// People do say these, but Whisper also writes them for a door or a breath.
    private static let phantomLines: Set<String> = [
        "thank you", "thanks", "thank you very much", "thank you so much", "you", "bye", "bye bye", "so",
        "okay", "the end", "i m sorry", "please subscribe", "subscribe", "music", "hmm", "oh", "uh",
        "धन्यवाद", "शुक्रिया", "dhanyavaad", "dhanyavad", "shukriya"
    ]

    /// Lowercase words with single spaces, for comparing.
    static func key(_ text: String) -> String {
        words(text).joined(separator: " ")
    }

    static func words(_ text: String) -> [String] {
        // Splitting on anything but letters would tear the vowel signs off Hindi words.
        let kept = CharacterSet.alphanumerics.union(.nonBaseCharacters)
        return text.lowercased().unicodeScalars
            .split { !kept.contains($0) }
            .map { String(String.UnicodeScalarView($0)) }
    }

    /// Takes out notes such as [BLANK_AUDIO], (music) and ♪.
    private static func removingNotes(from text: String) -> String {
        text.replacingOccurrences(of: #"\[[^\]]{0,40}\]|\*[^*]{0,40}\*|<\|[^|]*\|>|♪+"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"^\s*(?i:nan[,.;:]\s*)+"#, with: "", options: .regularExpression)
            .replacingOccurrences(
                of: #"\((?i:music|applause|laughter|laughs|silence|inaudible|noise|coughs?|sighs?|upbeat music|[a-z ]*music[a-z ]*)\)"#,
                with: " ", options: .regularExpression
            )
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
    }

    /// Cuts a phrase of one to eight words that comes five times or more in a row down to one.
    static func collapseLoops(_ text: String) -> String {
        var words = text.split(separator: " ").map(String.init)
        let keys = { (word: String) in key(word) }
        for length in 1...8 {
            var index = 0
            while index + length * 5 <= words.count {
                let phrase = words[index..<(index + length)].map(keys)
                var count = 1
                while index + (count + 1) * length <= words.count,
                      words[(index + count * length)..<(index + (count + 1) * length)].map(keys) == phrase {
                    count += 1
                }
                if count >= 5, phrase.contains(where: { !$0.isEmpty }) {
                    words.removeSubrange((index + length)..<(index + count * length))
                }
                index += 1
            }
        }
        return words.joined(separator: " ")
    }
}

/// The Hinglish models write everything in English letters. After the last word they sometimes go on with a bit of
/// Russian or Chinese, which is never what was said.
enum OtherScripts {
    static func removed(from text: String) -> String {
        let words = text.split(whereSeparator: \.isWhitespace)
        let kept = words.filter { word in !word.unicodeScalars.contains { $0.properties.isAlphabetic && $0.value > 0x24F } }
        // With only marks left, such as ":" or "/", nothing was said either.
        guard kept.contains(where: { $0.contains { $0.isLetter || $0.isNumber } }) else { return "" }
        return kept.joined(separator: " ")
    }
}
