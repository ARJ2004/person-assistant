import Foundation

/// The columns whose values never leave the database, by their names.
public struct HiddenColumns: Sendable {
    static let mark = "(hidden)"

    /// What hides a column in every project: a name that has one of these as a word of its own. The app shows this list, so
    /// it's the only one. Two words count side by side, however they're joined.
    public static let names = [
        "password", "passwd", "pwd", "passcode", "passphrase", "secret", "token", "credential", "api_key", "private_key", "access_key", "encryption_key",
        "otp", "pin", "hash", "salt", "card", "cvv", "cvc", "account_number", "account_no", "acct_number", "acct_no", "ifsc", "pan", "aadhaar", "aadhar"]

    private static let words = Set(names.filter { !$0.contains("_") })
    private static let pairs = Set(names.filter { $0.contains("_") }.map { $0.replacingOccurrences(of: "_", with: "") })
    /// Long enough to mean the same inside a longer word, such as userpassword.
    private static let parts = ["password", "passwd", "token", "aadhaar", "aadhar", "apikey", "privatekey", "accountnumber"]

    private let own: Set<String>

    /// `own` is the project's list. A name with its table in front counts by its last part.
    public init(own: [String] = []) {
        self.own = Set(own.compactMap { $0.split(separator: ".").last.map { Self.plain(String($0)) } }.filter { !$0.isEmpty })
    }

    /// MySQL takes pássword for password, so accents and wide letters count as plain ones.
    private static func plain(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .trimmingCharacters(in: .whitespaces)
    }

    public func hides(_ name: String) -> Bool {
        let whole = Self.plain(name)
        if own.contains(whole) { return true }
        let words = Self.split(name).map { $0.count > 3 && $0.hasSuffix("s") && !$0.hasSuffix("ss") ? String($0.dropLast()) : $0 }
        if words.contains(where: { Self.words.contains($0) || Self.pairs.contains($0) || $0.hasSuffix("secret") }) { return true }
        if zip(words, words.dropFirst()).contains(where: { Self.pairs.contains($0 + $1) }) { return true }
        let joined = words.joined()
        return Self.parts.contains { joined.contains($0) }
    }

    /// customerPIN_code2 is customer, pin, code and 2.
    private static func split(_ name: String) -> [String] {
        var words: [String] = [], word = "", last: Character?
        let letters = Array(name.folding(options: [.diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX")))
        for (index, letter) in letters.enumerated() {
            let startsWord: Bool = if let last {
                last.isLetter != letter.isLetter || (last.isLowercase && letter.isUppercase)
                    || (last.isUppercase && letter.isUppercase && index + 1 < letters.count && letters[index + 1].isLowercase)
            } else { false }
            if startsWord || !(letter.isLetter || letter.isNumber) { words.append(word); word = "" }
            if letter.isLetter || letter.isNumber { word.append(letter) }
            last = letter
        }
        return (words + [word]).filter { !$0.isEmpty }.map { $0.lowercased() }
    }

    // MARK: Results

    /// Takes the values of hidden columns out of a result, also inside JSON, and names the columns it did that to.
    public func masked(_ result: ReadResult) -> (rows: [[String?]], hidden: [String]) {
        let columns = result.columns, whole = Set(columns.indices.filter { hides(columns[$0].name) || columns[$0].origin.map(hides) == true })
        // A table of settings has the name in one column and the value in another.
        let names = columns.indices.filter { ["key", "name", "setting", "option", "code", "variable_name"].contains(columns[$0].name.lowercased()) }
        let values = columns.indices.filter { ["value", "val", "setting_value", "option_value", "data", "variable_value"].contains(columns[$0].name.lowercased()) }
        var touched = whole
        let rows = result.rows.map { row -> [String?] in
            let isSecretPair = !values.isEmpty && names.contains { row.indices.contains($0) && row[$0].map(hides) == true }
            return row.indices.map { index in
                if whole.contains(index) || (isSecretPair && values.contains(index)) { touched.insert(index); return Self.mark }
                guard let text = row[index] else { return nil }
                let clean = maskedInside(text), holdsSecret = SecretFinder.find(in: clean) != nil
                if clean == text, !holdsSecret { return text }
                touched.insert(index)
                return holdsSecret ? Self.mark : clean
            }
        }
        return (rows, touched.sorted().map { columns[$0].name })
    }

    /// Hides the values of such names in JSON, also when the text was cut in the middle of one.
    func maskedInside(_ text: String) -> String {
        guard text.contains("\""), text.contains(":") || text.contains("=>") else { return text }
        let signs = Array(text)
        var result = "", place = 0
        while place < signs.count {
            guard signs[place] == "\"" else { result.append(signs[place]); place += 1; continue }
            let end = Self.endOfString(signs, place)
            let inside = String(signs[min(place + 1, end)..<max(min(place + 1, end), end - 1)])
            var next = end
            while next < signs.count, signs[next].isWhitespace { next += 1 }
            var isKey = false
            if next < signs.count, signs[next] == ":" { isKey = true; next += 1 } else if next + 1 < signs.count, signs[next] == "=", signs[next + 1] == ">" {
                isKey = true; next += 2
            }
            guard isKey, hides(inside) else {
                // JSON kept as text inside JSON.
                if !isKey, inside.contains("\\\"") {
                    let plain = inside.replacingOccurrences(of: "\\\"", with: "\""), clean = maskedInside(plain)
                    if clean != plain { result += "\"" + clean.replacingOccurrences(of: "\"", with: "\\\"") + "\""; place = end; continue }
                }
                result += String(signs[place..<end])
                place = end
                continue
            }
            while next < signs.count, signs[next].isWhitespace { next += 1 }
            result += String(signs[place..<next]) + "\"\(Self.mark)\""
            place = Self.endOfValue(signs, next)
        }
        return result
    }

    private static func endOfString(_ signs: [Character], _ start: Int) -> Int {
        var place = start + 1
        while place < signs.count {
            if signs[place] == "\\" { place += 2; continue }
            if signs[place] == "\"" { return place + 1 }
            place += 1
        }
        return signs.count
    }
    private static func endOfValue(_ signs: [Character], _ start: Int) -> Int {
        var place = start, depth = 0
        while place < signs.count {
            switch signs[place] {
            case "\"":
                place = endOfString(signs, place)
                if depth == 0 { return place }
                continue
            case "{", "[": depth += 1
            case "}", "]":
                if depth == 0 { return place }
                depth -= 1
                if depth == 0 { return place + 1 }
            case ",": if depth == 0 { return place }
            default: break
            }
            place += 1
        }
        return signs.count
    }
}
