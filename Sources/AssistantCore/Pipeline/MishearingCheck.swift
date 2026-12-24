import Foundation

/// Decides which of the AI's corrections of a transcript may be used. The AI proposes, and this alone changes a line: a
/// change has to be in the line, has to be a plausible mishearing, and never touches a number, a date, an amount or a "not",
/// unless the other speech model heard exactly that.
struct MishearingCheck: Sendable {
    typealias Change = CorrectionOutput.Change

    enum Refusal: Sendable, Equatable {
        /// These words aren't in the line, or another change already took them.
        case notInLine
        /// More than words: a line break, markup, a link or a second sentence.
        case notPlain
        /// It would change a number, a date, an amount or a "not".
        case meaning
        case tooLong, soundsDifferent
        /// So much of the line would change that it's a new line.
        case rewritten
        case unsure
    }
    struct Result: Sendable, Equatable {
        var text: String
        /// How many changes were used.
        var used = 0
        var refused: [Refused] = []
        struct Refused: Sendable, Equatable { var meant: String; var why: Refusal }
    }
    private struct Taken {
        var place: Range<Int>
        var text: String
        /// The other model heard it, or only the spelling changes.
        var isFree: Bool
    }

    /// The project's words to expect. A change to one of them may sound a little less alike.
    private let expected: Set<String>
    init(expected: [String]) { self.expected = Set(expected.map(Self.key)) }

    private static func key(_ text: String) -> String { WordDiff.words(of: text).map(\.key).joined(separator: " ") }
    private static func plain(_ text: String) -> String { WordDiff.words(of: text).map(\.key).joined() }

    func apply(_ changes: [Change], to line: String, other: String?) -> Result {
        let words = WordDiff.words(of: line), keys = words.map(\.key)
        var result = Result(text: line), taken: [Taken] = []
        for change in changes {
            guard let meant = Self.cleaned(change.meant) else { result.refused.append(.init(meant: "", why: .notPlain)); continue }
            func refuse(_ why: Refusal) { result.refused.append(.init(meant: meant, why: why)) }
            let places = WordDiff.places(of: WordDiff.words(of: change.heard).map(\.key), in: keys)
            guard !places.isEmpty, !taken.contains(where: { old in places.contains { $0.overlaps(old.place) } }) else { refuse(.notInLine); continue }
            let heard = places.compactMap { WordDiff.span($0, of: words) }.map { String(line[$0]) }
            guard let first = heard.first, heard.contains(where: { $0 != meant }) else { continue }
            let wasHeard = places.allSatisfy { isHeard(meant, at: $0, of: keys, by: other) }
            if let why = Self.refusal(of: meant, for: first, wasHeard: wasHeard, isExpected: isExpected(meant, for: first)) { refuse(why); continue }
            guard change.sure else { refuse(.unsure); continue }
            let isFree = wasHeard || Self.plain(meant) == Self.plain(first)
            taken += places.map { Taken(place: $0, text: meant, isFree: isFree) }
        }
        guard !taken.isEmpty else { return result }

        var text = line
        for item in taken.sorted(by: { $0.place.lowerBound > $1.place.lowerBound }) {
            if let span = WordDiff.span(item.place, of: words) { text.replaceSubrange(span, with: item.text) }
        }
        // Each change can look plausible by itself while together they make up a new line.
        let rewritten = taken.filter { !$0.isFree }.reduce(0) { $0 + $1.place.count }
        if words.count > 3, Double(rewritten) > Double(words.count) * 0.6, SoundAlike.score(line, text) < 0.75 {
            result.refused += taken.map { .init(meant: $0.text, why: .rewritten) }
            return result
        }
        result.text = text
        result.used = taken.count
        return result
    }

    // MARK: One change

    private static let marks = CharacterSet(charactersIn: "<>{}[]|\\`#*_=~").union(.controlCharacters).union(.newlines)

    /// The words without the marks around them, or nil when it's more than a few words.
    private static func cleaned(_ meant: String) -> String? {
        let words = WordDiff.words(of: meant)
        guard let span = WordDiff.span(0..<words.count, of: words) else { return nil }
        let text = String(meant[span])
        let hasSentenceEnd = text.range(of: #"[.!?।;:]\s"#, options: .regularExpression) != nil
        guard text.count <= 300, text.rangeOfCharacter(from: marks) == nil, !text.contains("//"), !hasSentenceEnd else { return nil }
        return text
    }

    /// True when the other model has exactly these words in the same place of the line.
    private func isHeard(_ meant: String, at place: Range<Int>, of keys: [String], by other: String?) -> Bool {
        guard let other else { return false }
        let heard = WordDiff.words(of: other).map(\.key), wanted = WordDiff.words(of: meant).map(\.key)
        let there = WordDiff.follow(place, through: WordDiff.changes(from: keys, to: heard))
        // One word to each side, because the two don't always agree on where a word ends.
        let around = max(0, there.lowerBound - 1)..<min(heard.count, there.upperBound + 1)
        guard !around.isEmpty, !WordDiff.places(of: wanted, in: Array(heard[around])).isEmpty else { return false }
        return GuardedWords.list(wanted) == GuardedWords.list(Array(heard[there]))
    }

    private func isExpected(_ meant: String, for heard: String) -> Bool {
        let (_, new) = Self.different(heard, meant)
        return expected.contains(Self.key(meant)) || expected.contains(new.joined(separator: " "))
            || (!new.isEmpty && new.allSatisfy { word in expected.contains { $0.split(separator: " ").contains(Substring(word)) } })
    }

    /// The words that differ, without those that both have at the start and at the end. "Change the order" and "remove the order"
    /// would sound alike otherwise.
    private static func different(_ heard: String, _ meant: String) -> (old: [String], new: [String]) {
        var old = WordDiff.words(of: heard).map(\.key)[...], new = WordDiff.words(of: meant).map(\.key)[...]
        while let first = old.first, first == new.first { old.removeFirst(); new.removeFirst() }
        while let last = old.last, last == new.last { old.removeLast(); new.removeLast() }
        return (Array(old), Array(new))
    }

    private static func refusal(of meant: String, for heard: String, wasHeard: Bool, isExpected: Bool) -> Refusal? {
        let old = WordDiff.words(of: heard).map(\.key), new = WordDiff.words(of: meant).map(\.key)
        if wasHeard { return nil }
        let isSameLetters = old.joined() == new.joined()
        if !isSameLetters {
            guard new.count <= old.count + 2 else { return .tooLong }
            let (gone, came) = different(heard, meant)
            // Words that were only added or only taken out weren't misheard.
            guard !gone.isEmpty, !came.isEmpty else { return .tooLong }
            let before = SoundAlike.letters(of: gone.joined()).count, after = SoundAlike.letters(of: came.joined()).count
            guard abs(before - after) <= 3 || (after <= before * 2 && before <= after * 3) else { return .tooLong }
            let score = SoundAlike.score(gone.joined(separator: " "), came.joined(separator: " "))
            // An abbreviation that was spelled out, such as "tee dee ess", has few letters left to compare.
            guard score >= (isExpected ? 0.44 : 0.55) || GuardedWords.list(old) != GuardedWords.list(new) && score >= 0.3 else { return .soundsDifferent }
        }
        return GuardedWords.list(old) == GuardedWords.list(new) && !GuardedWords.areOpposite(old, new) ? nil : .meaning
    }
}

/// The words whose change would change what was agreed: numbers, amounts, dates and "not", in English, Hinglish and Hindi.
enum GuardedWords {
    /// What stands in these words, in order. Two spellings of the same thing, such as "nahin" and "not" or "pachees" and "25",
    /// come out the same.
    static func list(_ words: [String]) -> [String] {
        words.enumerated().compactMap { index, word in
            if let digits = digits(in: word) { return digits }
            if word.hasSuffix("n't") || negations.contains(word) { return "not" }
            if let known = values[word] { return known }
            // "do" is two in Hindi and a plain word in English.
            guard ["do", "ek", "a"].contains(word), index + 1 < words.count else { return nil }
            return scales.contains(values[words[index + 1]] ?? "") ? "a few" : nil
        }
    }

    static func areOpposite(_ old: [String], _ new: [String]) -> Bool {
        let gone = Set(old).subtracting(new), came = Set(new).subtracting(old)
        return opposites.contains { one, other in
            (!gone.isDisjoint(with: one) && !came.isDisjoint(with: other)) || (!gone.isDisjoint(with: other) && !came.isDisjoint(with: one))
        }
    }

    /// "OP-20431" and "1,20,000" by their digits alone, so that the letters around them can be put right.
    private static func digits(in word: String) -> String? {
        var result = ""
        for letter in word { if let digit = letter.wholeNumberValue, letter.isNumber { result += "\(digit)" } else if letter == ".", !result.isEmpty { result += "." } }
        return result.isEmpty ? nil : result
    }

    private static let scales: Set<String> = ["100", "1000", "lakh", "crore", "million", "billion"]
    private static let negations: Set<String> = [
        "not", "no", "never", "cannot", "without", "none", "nothing", "nobody", "neither", "nor", "dont", "doesnt", "didnt", "wont", "cant", "isnt",
        "nahi", "nahin", "nahee", "nhi", "nai", "na", "mat", "bina", "नहीं", "नही", "ना", "न", "मत", "बिना"]

    private static let values: [String: String] = {
        var result: [String: String] = [:]
        for (value, words) in [
            ("0", "zero shunya शून्य"), ("0.5", "half aadha adha आधा"), ("1", "one एक"), ("2", "two दो"), ("3", "three teen तीन"),
            ("4", "four chaar char चार"), ("5", "five paanch panch पांच पाँच"), ("6", "six chhe chhah छह छः"), ("7", "seven saat सात"),
            ("8", "eight aath आठ"), ("9", "nine nau नौ"), ("10", "ten das dus दस"), ("11", "eleven gyarah ग्यारह"), ("12", "twelve barah बारह"),
            ("13", "thirteen terah तेरह"), ("14", "fourteen chaudah चौदह"), ("15", "fifteen pandrah पंद्रह"), ("16", "sixteen solah सोलह"),
            ("17", "seventeen satrah सत्रह"), ("18", "eighteen atharah अठारह"), ("19", "nineteen unnees उन्नीस"), ("20", "twenty bees बीस"),
            ("25", "pachees pachchees पच्चीस"), ("30", "thirty tees तीस"), ("40", "forty chalis chaalis चालीस"), ("50", "fifty pachas pachaas पचास"),
            ("60", "sixty साठ"), ("70", "seventy sattar सत्तर"), ("80", "eighty assi अस्सी"), ("90", "ninety nabbe नब्बे"),
            ("1.5", "dedh डेढ़"), ("2.5", "dhai adhai ढाई"), ("100", "hundred sau सौ"), ("1000", "thousand hazaar hazar हज़ार हजार"),
            ("lakh", "lakh lakhs lac lacs लाख"), ("crore", "crore crores karod karor करोड़ करोड"), ("million", "million millions"), ("billion", "billion billions"),
            ("percent", "percent percentage फीसदी प्रतिशत"), ("rupee", "rupee rupees rupaye rupay rs inr रुपये रुपए रुपया"), ("dollar", "dollar dollars usd"),
            ("first", "first pehla pehle पहला पहले"), ("second", "second doosra dusra दूसरा"), ("third", "third teesra तीसरा"),
            ("double", "double twice"), ("jan", "january jan जनवरी"), ("feb", "february feb फरवरी"), ("mar", "march मार्च"), ("apr", "april अप्रैल"), ("may", "may मई"),
            ("jun", "june जून"), ("jul", "july जुलाई"), ("aug", "august अगस्त"), ("sep", "september sept सितंबर"), ("oct", "october अक्टूबर"),
            ("nov", "november नवंबर"), ("dec", "december दिसंबर"),
            ("monday", "monday somvaar somwar सोमवार"), ("tuesday", "tuesday mangalvaar mangalwar मंगलवार"), ("wednesday", "wednesday budhvaar budhwar बुधवार"),
            ("thursday", "thursday guruvaar guruwar गुरुवार"), ("friday", "friday shukravaar shukrawar शुक्रवार"), ("saturday", "saturday shanivaar shaniwar शनिवार"),
            ("sunday", "sunday ravivaar raviwar रविवार"), ("today", "today aaj आज"), ("tomorrow", "tomorrow"), ("yesterday", "yesterday"), ("kal", "kal कल"),
            ("parso", "parso parson परसों"), ("next", "next agla agle agli अगला अगले"), ("last", "last pichla pichle pichli पिछला पिछले")
        ] { for word in words.split(separator: " ") { result[String(word)] = value } }
        return result
    }()

    /// Pairs that sound alike or are easily "improved" into each other, and turn a request around.
    private static let opposites: [(Set<String>, Set<String>)] = [
        (["increase", "increased", "increasing"], ["decrease", "decreased", "decreasing"]), (["include", "included", "including"], ["exclude", "excluded", "excluding"]),
        (["inward"], ["outward"]), (["before"], ["after"]), (["debit"], ["credit"]), (["enable", "enabled"], ["disable", "disabled"]),
        (["add", "added"], ["remove", "removed", "delete", "deleted"]), (["approve", "approved"], ["reject", "rejected"]), (["on"], ["off"]),
        (["more"], ["less"]), (["up"], ["down"]), (["with"], ["without"]), (["can"], ["can't"]), (["start"], ["stop"]), (["allow", "allowed"], ["block", "blocked"])]
}
