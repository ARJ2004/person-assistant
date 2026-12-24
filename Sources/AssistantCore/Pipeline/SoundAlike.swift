import Foundation

/// How much two pieces of text sound alike, from 0 to 1. Rough on purpose: speech to text swaps letters that sound the same,
/// joins and splits words, and writes English as Hindi, so only the skeleton of the sound is compared.
enum SoundAlike {
    static func score(_ one: String, _ other: String) -> Double {
        let a = letters(of: one), b = letters(of: other)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1 }
        return (closeness(a, b) + closeness(skeleton(of: a), skeleton(of: b))) / 2
    }

    /// Latin letters without accents or spaces, also for Devanagari.
    static func letters(of text: String) -> [Character] {
        let latin = (text.applyingTransform(.toLatin, reverse: false) ?? text)
            .folding(options: [.diacriticInsensitive, .caseInsensitive, .widthInsensitive], locale: Locale(identifier: "en"))
        return latin.lowercased().filter { $0.isASCII && $0.isLetter }
    }

    private static let pairs: [String: Character] = ["ph": "f", "th": "t", "dh": "t", "gh": "k", "kh": "k", "ch": "s", "sh": "s", "bh": "p", "ck": "k"]
    private static let singles: [Character: Character] = [
        "b": "p", "p": "p", "f": "f", "v": "f", "w": "f", "d": "t", "t": "t", "g": "k", "k": "k", "q": "k", "s": "s", "z": "s", "j": "s",
        "m": "n", "n": "n", "l": "l", "r": "r"]

    /// The consonants, with those that are easily taken for each other written the same.
    static func skeleton(of letters: [Character]) -> [Character] {
        var result: [Character] = [], index = 0
        func add(_ sound: Character) { if result.last != sound { result.append(sound) } }
        while index < letters.count {
            let letter = letters[index], next = index + 1 < letters.count ? letters[index + 1] : nil
            if let next, let sound = pairs[String([letter, next])] {
                add(sound)
                index += 2
                continue
            }
            if letter == "c" { add(next.map { "eiy".contains($0) } == true ? "s" : "k") } else if letter == "x" { add("k"); add("s") } else if "aeiou".contains(letter) {
                if index == 0 { add("a") }
            } else if let sound = singles[letter] { add(sound) }
            index += 1
        }
        return result
    }

    private static func closeness(_ a: [Character], _ b: [Character]) -> Double {
        let longest = max(a.count, b.count)
        return longest == 0 ? 1 : 1 - Double(distance(a, b)) / Double(longest)
    }

    /// How many letters have to be put in, taken out or swapped.
    static func distance(_ a: [Character], _ b: [Character]) -> Int {
        guard !a.isEmpty, !b.isEmpty else { return max(a.count, b.count) }
        var row = Array(0...b.count)
        for (i, x) in a.enumerated() {
            var next = [i + 1]
            next.reserveCapacity(b.count + 1)
            for (j, y) in b.enumerated() { next.append(min(row[j + 1] + 1, next[j] + 1, row[j] + (x == y ? 0 : 1))) }
            row = next
        }
        return row[b.count]
    }
}
