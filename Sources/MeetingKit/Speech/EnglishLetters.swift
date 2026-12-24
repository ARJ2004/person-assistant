import Foundation

/// Writes Hindi words in English letters, the way people type them, for the few lines where only the general model
/// heard anything. The rest of a transcript is in English letters, and one line in another script would be hard to
/// read and to search.
enum EnglishLetters {
    private enum Sound {
        case consonant(String)
        case vowel(String)
        /// The "a" that every consonant has unless a sign says otherwise. It's written, but often not spoken.
        case silentA
    }

    static func write(_ text: String) -> String {
        guard text.unicodeScalars.contains(where: isHindi) else { return text }
        var result = "", word: [Sound] = []
        // The dotted letters come apart, so the dot can be read on its own.
        for scalar in text.decomposedStringWithCanonicalMapping.unicodeScalars {
            if isHindi(scalar), scalar != "।", scalar != "॥" {
                add(scalar, to: &word)
            } else {
                result += spoken(word)
                word = []
                result += scalar == "।" || scalar == "॥" ? "." : String(scalar)
            }
        }
        return (result + spoken(word)).precomposedStringWithCanonicalMapping
    }

    private static func isHindi(_ scalar: Unicode.Scalar) -> Bool { (0x0900...0x097F).contains(scalar.value) }

    private static func add(_ scalar: Unicode.Scalar, to word: inout [Sound]) {
        if let letters = consonants[scalar] {
            word += [.consonant(letters), .silentA]
        } else if let letters = signs[scalar] {
            dropSilentA(&word)
            word.append(.vowel(letters))
        } else if let letters = vowels[scalar] {
            word.append(.vowel(letters))
        } else if scalar == "्" {
            dropSilentA(&word)
        } else if scalar == "ं" || scalar == "ँ" {
            // Spoken through the nose, so the "a" before it is spoken too.
            if case .silentA? = word.last { word[word.count - 1] = .vowel("a") }
            word.append(.consonant("n"))
        } else if scalar == "़", word.count >= 2, case .consonant(let letters) = word[word.count - 2], let dotted = dotted[letters] {
            word[word.count - 2] = .consonant(dotted)
        } else if let digit = scalar.properties.numericValue {
            word.append(.vowel(String(Int(digit))))
        }
    }

    private static func dropSilentA(_ word: inout [Sound]) {
        if case .silentA? = word.last { word.removeLast() }
    }

    /// Leaves out each "a" that nobody says: the last one, and one between two syllables, as in "kar(a)ke".
    private static func spoken(_ word: [Sound]) -> String {
        var word = word
        if word.count > 2 { dropSilentA(&word) }
        for index in word.indices.reversed() where word.indices.contains(index) {
            guard case .silentA = word[index], index >= 2, index + 2 < word.count,
                  !isConsonant(word[index - 2]), isConsonant(word[index + 1]), !isConsonant(word[index + 2]) else { continue }
            word.remove(at: index)
        }
        return word.map { sound in
            switch sound {
            case .consonant(let letters), .vowel(let letters): letters
            case .silentA: "a"
            }
        }.joined()
    }

    private static func isConsonant(_ sound: Sound) -> Bool { if case .consonant = sound { true } else { false } }

    private static func table(_ signs: String, _ letters: String) -> [Unicode.Scalar: String] {
        Dictionary(uniqueKeysWithValues: zip(signs.split(separator: " ").compactMap(\.unicodeScalars.first), letters.split(separator: " ").map(String.init)))
    }

    private static let consonants = table(
        "क ख ग घ ङ च छ ज झ ञ ट ठ ड ढ ण त थ द ध न प फ ब भ म य र ल ळ व श ष स ह",
        "k kh g gh n ch chh j jh n t th d dh n t th d dh n p ph b bh m y r l l v sh sh s h"
    )
    private static let vowels = table("अ आ इ ई उ ऊ ऋ ए ऐ ओ औ ऍ ऑ", "a aa i ee u oo ri e ai o au e o")
    private static let signs: [Unicode.Scalar: String] = [
        "\u{93E}": "aa", "\u{93F}": "i", "\u{940}": "ee", "\u{941}": "u", "\u{942}": "oo", "\u{943}": "ri",
        "\u{947}": "e", "\u{948}": "ai", "\u{94B}": "o", "\u{94C}": "au", "\u{945}": "e", "\u{949}": "o"
    ]
    private static let dotted = ["j": "z", "ph": "f", "d": "d", "dh": "dh", "k": "q"]
}
