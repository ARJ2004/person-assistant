import Foundation
import NaturalLanguage

/// Finds the parts of a transcript that matter most and that speech models get wrong most often:
/// names, amounts, numbers and dates. The user checks these before the text is used.
public enum Highlighter {
    public struct Mark: Equatable, Sendable {
        public enum Kind: String, Sendable, CaseIterable {
            case name, amount, number, date
        }

        public let range: Range<String.Index>
        public let kind: Kind

        public init(range: Range<String.Index>, kind: Kind) {
            self.range = range
            self.kind = kind
        }
    }

    /// Marks in the order they stand in the text. They never overlap.
    public static func marks(in text: String) -> [Mark] {
        guard !text.isEmpty else { return [] }
        var taken: [Mark] = []
        // The most telling reading of a stretch comes first: "2 lakh" is an amount, not a number.
        for (kind, pattern) in patterns {
            add(matches(of: pattern, in: text), kind, to: &taken)
        }
        add(names(in: text), .name, to: &taken)
        return taken.sorted { $0.range.lowerBound < $1.range.lowerBound }
    }

    private static func add(_ ranges: [Range<String.Index>], _ kind: Mark.Kind, to marks: inout [Mark]) {
        for range in ranges where !marks.contains(where: { $0.range.overlaps(range) }) {
            marks.append(Mark(range: range, kind: kind))
        }
    }

    // MARK: Patterns

    private static let digits = "[0-9\u{0966}-\u{096F}]"
    /// 1,20,000 or 12.5, in either kind of digits.
    private static let figure = "\(digits)+(?:,\(digits){2,3})*(?:\\.\(digits)+)?"
    private static let start = "(?<![\\p{L}\\p{M}\\p{N}])"
    private static let end = "(?![\\p{L}\\p{M}\\p{N}])"

    private static let numberWords = [
        "one", "two", "three", "four", "five", "six", "seven", "eight", "nine", "ten", "eleven", "twelve",
        "thirteen", "fourteen", "fifteen", "sixteen", "seventeen", "eighteen", "nineteen", "twenty", "thirty",
        "forty", "fifty", "sixty", "seventy", "eighty", "ninety", "half", "a", "ek", "do", "teen", "chaar", "char",
        "paanch", "panch", "chhe", "chhah", "saat", "aath", "nau", "das", "dus", "gyarah", "barah", "pandrah",
        "bees", "pachees", "pachchees", "tees", "chalis", "chaalis", "pachas", "pachaas", "saath", "sattar", "assi",
        "nabbe", "dedh", "dhai", "adhai", "aadha", "sava", "sawa",
        "एक", "दो", "तीन", "चार", "पांच", "पाँच", "छह", "छः", "सात", "आठ", "नौ", "दस", "ग्यारह", "बारह", "पंद्रह",
        "बीस", "पच्चीस", "तीस", "चालीस", "पचास", "साठ", "सत्तर", "अस्सी", "नब्बे", "डेढ़", "ढाई", "आधा", "सवा"
    ].joined(separator: "|")
    private static let scales = [
        "lakhs?", "lacs?", "crores?", "karod", "karor", "hundred", "thousand", "million", "billion", "hazaar",
        "hazar", "sau", "लाख", "करोड़", "करोड", "हज़ार", "हजार", "सौ"
    ].joined(separator: "|")
    private static let currency = "₹|\\$|€|£|rs\\.?|inr|usd|rupees?|रु\\.?|रुपये|रुपए|रुपया"
    private static let currencyAfter = "rupees?|rupaye|rupay|rupaiya|rs\\.?|inr|usd|dollars?|euros?|रुपये|रुपए|रुपया|percent|per cent|फीसदी|प्रतिशत"
    private static let months = [
        "jan(?:uary)?", "feb(?:ruary)?", "mar(?:ch)?", "apr(?:il)?", "may", "june?", "july?", "aug(?:ust)?",
        "sep(?:t(?:ember)?)?", "oct(?:ober)?", "nov(?:ember)?", "dec(?:ember)?",
        "जनवरी", "फरवरी", "मार्च", "अप्रैल", "मई", "जून", "जुलाई", "अगस्त", "सितंबर", "अक्टूबर", "नवंबर", "दिसंबर"
    ].joined(separator: "|")
    private static let days = [
        "(?:mon|tues|wednes|thurs|fri|satur|sun)day", "somvaar", "somwar", "mangalvaar", "mangalwar", "budhvaar",
        "budhwar", "guruvaar", "guruwar", "shukravaar", "shukrawar", "shanivaar", "shaniwar", "ravivaar", "raviwar",
        "today", "tomorrow", "yesterday", "tonight", "next week", "next month", "aaj", "kal", "parso", "parson",
        "सोमवार", "मंगलवार", "बुधवार", "गुरुवार", "शुक्रवार", "शनिवार", "रविवार", "आज", "कल", "परसों"
    ].joined(separator: "|")

    private static let patterns: [(Mark.Kind, NSRegularExpression)] = {
        let quantity = "(?:\(figure)|(?:\(numberWords))(?:[ -](?:\(numberWords)))*)"
        let scaled = "\(quantity)[ -]?(?:\(scales))(?:[ -]\(quantity)[ -]?(?:\(scales)))*"
        let sources: [(Mark.Kind, String)] = [
            // Ids such as OP-20431, INV/2024/118 or PR#42.
            (.number, "\(start)[A-Za-z]{1,6}(?:[-/#_]?[A-Za-z0-9]{1,8}){0,2}[-/#_]\(digits){2,}(?:[-/]\(digits)+)*\(end)"),
            (.number, "\(start)[A-Z]{2,6}\(digits){3,}\(end)"),
            (.date, "\(start)\(digits){1,2}[/.-]\(digits){1,2}[/.-]\(digits){2,4}\(end)"),
            (.date, "\(start)\(digits){4}-\(digits){2}-\(digits){2}\(end)"),
            (.date, "\(start)\(digits){1,2}(?:st|nd|rd|th)?(?: of)? (?:\(months))(?:,? \(digits){4})?\(end)"),
            (.date, "\(start)(?:\(months)) \(digits){1,2}(?:st|nd|rd|th)?(?:,? \(digits){4})?\(end)"),
            (.date, "\(start)(?:\(months)) \(digits){4}\(end)"),
            (.date, "\(start)\(digits){1,2}(?:st|nd|rd|th)?(?: ko)? (?:tarikh|tareekh|तारीख)\(end)"),
            (.date, "\(start)\(digits){1,2}(?::\(digits){2})? ?(?:a\\.?m\\.?|p\\.?m\\.?|baje|बजे)\(end)"),
            (.date, "\(start)\(digits){1,2}:\(digits){2}\(end)"),
            (.date, "\(start)(?:\(days))\(end)"),
            (.amount, "(?:\(start)(?:\(currency)) ?)(?:\(figure)|\(scaled))(?:[ -]?(?:\(scales)))*(?:[ -](?:\(quantity))[ -]?(?:\(scales)))*(?:/-|\(end))"),
            (.amount, "\(start)\(scaled)(?: (?:\(currencyAfter)))?\(end)"),
            (.amount, "\(start)\(quantity)(?:/-| ?%| (?:\(currencyAfter))\(end))"),
            (.amount, "\(start)\(figure) ?(?:k|cr|l)\(end)"),
            (.number, "\(start)\(figure)(?:st|nd|rd|th)?\(end)"),
            // Anything with digits that nothing above explained, such as A4 or v2.3.1.
            (.number, "\(start)[\\p{L}]*\(digits)[\\p{L}\(String(digits.dropFirst().dropLast()))]*(?:[.:]\(digits)+)*\(end)")
        ]
        return sources.compactMap { kind, source in
            (try? NSRegularExpression(pattern: source, options: [.caseInsensitive])).map { (kind, $0) }
        }
    }()

    /// For the tests: a pattern with a mistake in it would otherwise go missing without a word.
    static var patternCount: Int { patterns.count }

    private static func matches(of pattern: NSRegularExpression, in text: String) -> [Range<String.Index>] {
        pattern.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap {
            Range($0.range, in: text)
        }
    }

    // MARK: Names

    private static func names(in text: String) -> [Range<String.Index>] {
        let tagger = NLTagger(tagSchemes: [.nameType])
        tagger.string = text
        var found: [Range<String.Index>] = []
        tagger.enumerateTags(
            in: text.startIndex..<text.endIndex, unit: .word, scheme: .nameType,
            options: [.omitWhitespace, .omitPunctuation, .joinNames]
        ) { tag, range in
            if let tag, [.personalName, .placeName, .organizationName].contains(tag),
               text[range].first?.isLowercase != true, !plainWords.contains(text[range].lowercased()) {
                found.append(range)
            }
            return true
        }
        return found + capitalisedWords(in: text).filter { range in
            !found.contains { $0.overlaps(range) }
        }
    }

    /// The tagger misses many Indian names and product names. A capital letter in the middle of a
    /// sentence is a good sign, unless the word is a plain English one.
    private static func capitalisedWords(in text: String) -> [Range<String.Index>] {
        let pattern = try? NSRegularExpression(pattern: "\(start)\\p{Lu}[\\p{L}\\p{M}]+(?: \\p{Lu}[\\p{L}\\p{M}]+)*\(end)")
        guard let pattern else { return [] }
        return matches(of: pattern, in: text).compactMap { range in
            var range = range
            if startsSentence(range.lowerBound, in: text) {
                // The first word has a capital anyway. "Ask Meera" still leaves "Meera".
                guard let space = text[range].firstIndex(of: " ") else { return nil }
                range = text.index(after: space)..<range.upperBound
            }
            return plainWords.contains(text[range].lowercased()) ? nil : range
        }
    }

    private static func startsSentence(_ index: String.Index, in text: String) -> Bool {
        let before = text[..<index].reversed().first { ($0.isNewline || !$0.isWhitespace) && !"\"'“‘(".contains($0) }
        guard let before else { return true }
        return before.isNewline || ".!?।:".contains(before)
    }

    private static let plainWords: Set<String> = [
        "i", "ok", "okay", "yes", "no", "sir", "madam", "hello", "hi", "thanks", "thank you", "please", "haan",
        "nahi", "ji", "english", "hindi", "god", "us", "is", "woh", "yeh", "theek", "accha", "acha", "abhi", "aur", "toh", "hum", "main", "mera", "kya"
    ]
}
