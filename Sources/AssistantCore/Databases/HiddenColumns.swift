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

    // MARK: Names with values

    /// Columns that say what the value beside them is, as in a table of settings, a history of changed fields or JSON as rows.
    static func isNameOfPair(_ column: String) -> Bool {
        guard let last = split(column).last else { return false }
        return ["key", "name", "setting", "option", "code", "variable", "param", "parameter", "property", "attribute", "field", "column", "k", "fullkey"].contains(last)
    }
    static func isValueOfPair(_ column: String) -> Bool {
        let words = split(column)
        return words.last == "value" || words.last == "val" || words == ["v"]
    }
    /// The name of a setting whose value is hidden. There, shorter words mean a secret too, such as smtp_pass or stripe_live_key.
    func hidesSetting(_ name: String) -> Bool {
        hides(name) || Self.split(name).contains { ["pass", "key", "keys", "auth", "dsn"].contains($0) }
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

    /// Takes the values of hidden columns out of a result, also inside JSON, and names the columns it did that to. `values` are the
    /// columns that the check found to be values of something named beside them. Without that name, they're hidden.
    public func masked(_ result: ReadResult, values known: Set<String> = []) -> (rows: [[String?]], hidden: [String]) {
        let columns = result.columns
        func has(_ index: Int, _ test: (String) -> Bool) -> Bool { test(columns[index].name) || columns[index].origin.map(test) == true }
        let whole = Set(columns.indices.filter { has($0, hides) })
        // A table of settings has the name in one column and the value in another.
        let usual: Set<String> = ["value", "val", "setting_value", "option_value", "data", "variable_value"]
        let names = columns.indices.filter { has($0, Self.isNameOfPair) }
        let values = columns.indices.filter { has($0) { known.contains($0.lowercased()) || usual.contains($0.lowercased()) } }
        let isSecret = known.isEmpty ? hides : hidesSetting
        var touched = whole
        let rows = result.rows.map { row -> [String?] in
            let isSecretPair = (names.isEmpty && !known.isEmpty) || names.contains { row.indices.contains($0) && row[$0].map(isSecret) == true }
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

    /// Hides the values of such names in JSON, also when the text was cut in the middle of one, stands as text in a row or a list,
    /// or has the name and the value side by side.
    func maskedInside(_ text: String) -> String {
        guard text.contains("\"") else { return text }
        var result = maskedPairs(maskedKeys(text))
        // In a row, PostgreSQL puts JSON in quotes and doubles its own.
        if text.contains("\"\"") {
            let bare = result.replacingOccurrences(of: "\"{", with: "{").replacingOccurrences(of: "\"[", with: "[")
            let plain = bare.replacingOccurrences(of: "\"\"", with: "\""), clean = maskedPairs(maskedKeys(plain))
            if clean != plain { result = clean }
        }
        return result
    }

    /// {"name": "smtp_password", "value": "x"}
    private func maskedPairs(_ text: String) -> String {
        guard text.contains("{") else { return text }
        return text.replacing(/\{[^{}]*(?:\}|$)/) { (object) -> String in
            let inside = String(object.0)
            let isSecret = inside.matches(of: /"([^"\\]{1,60})"\s*:\s*"([^"\\]{1,200})"/).contains { Self.isNameOfPair(String($0.1)) && hidesSetting(String($0.2)) }
            guard isSecret else { return inside }
            return inside.replacing(/("([^"\\]{1,60})"\s*:\s*)("(?:[^"\\]|\\.)*(?:"|$)|[^\s",}\]]+)/) { (pair) -> String in
                Self.isValueOfPair(String(pair.2)) ? "\(pair.1)\"\(Self.mark)\"" : String(pair.0)
            }
        }
    }

    private func maskedKeys(_ text: String) -> String {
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
