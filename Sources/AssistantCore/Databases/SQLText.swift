import Foundation

/// Why the app doesn't run a query, in words the AI can act on.
struct QueryRefusal: LocalizedError, Equatable {
    var reason: String
    init(_ reason: String) { self.reason = reason }
    var errorDescription: String? { reason }
}

struct SQLToken: Equatable {
    enum Kind { case word, quoted, text, number, symbol }
    var kind: Kind
    /// Without its quotes, and with what a backslash stands for in its place.
    var text: String
    var lower: String

    init(_ kind: Kind, _ text: String) { self.kind = kind; self.text = text; lower = text.lowercased() }

    func isWord(_ words: String...) -> Bool { kind == .word && words.contains(lower) }
    func isWord(in words: Set<String>) -> Bool { kind == .word && words.contains(lower) }
    func isSymbol(_ sign: String) -> Bool { kind == .symbol && text == sign }
    /// Something that can be the name of a table or a column.
    var isName: Bool { kind == .word || kind == .quoted }
}

/// A query cut into words, names, texts and signs, as the database itself would cut it. Where databases, or settings of one
/// database, could read the same letters in two ways, it's refused, because then nothing said about it would be sure.
struct SQLText {
    private(set) var tokens: [SQLToken] = []
    /// The query without its comments and without a semicolon at the end. This is what's run.
    private(set) var clean = ""

    private let signs: [Unicode.Scalar]
    private let kind: DatabaseKind
    private var place = 0
    /// A space, a line end or a comment stands before the next token.
    private var isAfterGap = true

    init(_ sql: String, _ kind: DatabaseKind) throws {
        signs = Array(sql.unicodeScalars)
        self.kind = kind
        try read()
    }

    private func sign(_ offset: Int = 0) -> Unicode.Scalar? {
        signs.indices.contains(place + offset) ? signs[place + offset] : nil
    }
    private static func isSpace(_ sign: Unicode.Scalar) -> Bool { sign == " " || sign == "\n" || sign == "\r" || sign == "\t" || sign.value == 12 }
    private static func isDigit(_ sign: Unicode.Scalar?) -> Bool { sign.map { ("0"..."9").contains($0) } == true }
    /// Every sign outside ASCII can be part of a name, a space that isn't the ordinary one included.
    private static func startsName(_ sign: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(sign) || ("A"..."Z").contains(sign) || sign == "_" || sign.value > 127
    }
    private static func continuesName(_ sign: Unicode.Scalar?) -> Bool { sign.map { startsName($0) || isDigit($0) || $0 == "$" } == true }
    /// Letters, their marks and numbers of any language. Signs nobody sees, and spaces that aren't the ordinary one, only mislead.
    private static func belongsInName(_ sign: Unicode.Scalar) -> Bool {
        sign.value < 128 || sign.properties.isAlphabetic || sign.properties.numericType != nil
            || [.nonspacingMark, .spacingMark, .enclosingMark].contains(sign.properties.generalCategory)
    }

    private static func string(_ signs: ArraySlice<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: signs)
        return String(view)
    }

    private mutating func read() throws {
        var kept = String.UnicodeScalarView()
        while let next = sign() {
            if Self.isSpace(next) { kept.append(next); place += 1; isAfterGap = true; continue }
            guard next.value >= 32, next.value != 127 else { throw QueryRefusal("The query holds a control character.") }
            if try skipComment() { kept.append(" "); isAfterGap = true; continue }
            let start = place
            try readToken(next)
            kept.append(contentsOf: signs[start..<place])
            isAfterGap = false
        }
        while tokens.last?.isSymbol(";") == true { tokens.removeLast() }
        guard !tokens.contains(where: { $0.isSymbol(";") }) else { throw QueryRefusal("One statement in each look-up. Take out the semicolon.") }
        clean = String(kept).trimmingCharacters(in: CharacterSet(charactersIn: "; \n\r\t\u{0C}"))
    }

    private mutating func add(_ kind: SQLToken.Kind, _ text: String) throws {
        if let last = tokens.last {
            // PostgreSQL goes on with the first text's own rules in the second one, and MySQL joins the two.
            if kind == .text, last.kind == .text { throw QueryRefusal("Two texts stand side by side. Write them as one.") }
            if last.isSymbol("."), !(kind == .word || kind == .quoted || (kind == .symbol && text == "*")) { throw Self.oddDot }
        }
        tokens.append(SQLToken(kind, text))
    }

    // MARK: Comments

    private mutating func skipComment() throws -> Bool {
        if sign() == "-", sign(1) == "-" {
            // Without a space, MySQL reads two minus signs.
            if kind == .mysql, let after = sign(2), !Self.isSpace(after) { throw QueryRefusal("Leave out the comments.") }
            skipLine()
            return true
        }
        if kind == .mysql, sign() == "#" { skipLine(); return true }
        guard sign() == "/", sign(1) == "*" else { return false }
        // MySQL runs what's in a comment that starts like this.
        if let after = sign(2), after == "!" || after == "+" || (after == "M" && sign(3) == "!") { throw QueryRefusal("Leave out the comments.") }
        place += 2
        while sign() != nil {
            if sign() == "*", sign(1) == "/" { place += 2; return true }
            if sign() == "/", sign(1) == "*" { throw QueryRefusal("Leave out the comments.") }
            place += 1
        }
        throw QueryRefusal("A comment isn't closed.")
    }
    private mutating func skipLine() { while let next = sign(), next != "\n" { place += 1 } }

    // MARK: Tokens

    private static let oddDot = QueryRefusal("Write a dot only inside a number, or between two names with no space around it.")
    /// The signs that operators are made of. Everything else is refused: variables, placeholders and other ways to say things.
    private static let symbols: [DatabaseKind: Set<Character>] = [
        .postgres: Set("(),;*+-/%<>=!|&~^@#?:[]"), .mysql: Set("(),;*+-/%<>=!|&~^"), .sqlite: Set("(),;*+-/%<>=!|&~")]
    /// Before a dot these would be a word of SQL for one server and a name for another.
    private static let neverBeforeDot: Set<String> = [
        "select", "from", "where", "join", "on", "using", "group", "order", "having", "limit", "offset", "union", "intersect", "except", "with", "as", "and", "or",
        "not", "in", "is", "null", "case", "when", "then", "else", "distinct", "all", "into", "values", "set", "for", "by", "inner", "left", "right", "full", "cross",
        "natural", "lateral", "only", "table", "insert", "update", "delete", "replace", "merge", "outfile", "dumpfile"]

    private mutating func readToken(_ first: Unicode.Scalar) throws {
        let isAfterDot = tokens.last?.isSymbol(".") == true
        if isAfterDot, isAfterGap { throw Self.oddDot }
        if Self.startsName(first) { return try readWord() }
        if Self.isDigit(first) {
            // MySQL takes everything after a dot for a name, also what looks like a number.
            guard isAfterDot, kind == .mysql else { return try readNumber() }
            return try add(.word, takeName())
        }
        switch first {
        case ".": try readDot()
        case "'": try add(.text, unescaped(try quoted("'", escapes: kind == .mysql)))
        case "\"":
            if kind == .mysql { try add(.text, unescaped(try quoted("\"", escapes: true))) } else { try add(.quoted, try quoted("\"", escapes: false)) }
        case "`":
            guard kind != .postgres else { throw QueryRefusal("PostgreSQL has no ` sign. Put names in double quotes.") }
            try add(.quoted, try quoted("`", escapes: false))
        case "[" where kind == .sqlite:
            // Unlike the other quotes, this one can't be doubled.
            guard let end = signs[place...].firstIndex(of: "]") else { throw QueryRefusal("A quote isn't closed.") }
            let name = Self.string(signs[(place + 1)..<end])
            place = end + 1
            try add(.quoted, name)
        case "$" where kind == .postgres: try readDollar()
        case "\\": throw QueryRefusal("The query holds a backslash outside a text.")
        case "?" where kind != .postgres, ":" where kind != .postgres, "@" where kind != .postgres, "$":
            throw QueryRefusal("Write the values into the query. It can't have variables or placeholders.")
        default:
            guard Self.symbols[kind]?.contains(Character(first)) == true else { throw QueryRefusal("The query holds the sign \(first), which isn't part of a look-up.") }
            place += 1
            try add(.symbol, String(Character(first)))
        }
    }

    /// Between two names a dot joins them. In front of a digit it starts a number. It's never anything else here, so a word
    /// after a dot is always a name.
    private mutating func readDot() throws {
        let last = tokens.last
        let isJoining = !isAfterGap && (last?.isName == true || (kind == .postgres && (last?.isSymbol(")") == true || last?.isSymbol("]") == true)))
        guard isJoining else {
            guard Self.isDigit(sign(1)) else { throw Self.oddDot }
            return try readNumber()
        }
        if last?.isWord(in: Self.neverBeforeDot) == true { throw QueryRefusal("Put the name \(last?.text ?? "") in quotes.") }
        place += 1
        try add(.symbol, ".")
    }

    private mutating func takeName() -> String {
        let start = place
        while Self.continuesName(sign()) { place += 1 }
        return Self.string(signs[start..<place])
    }

    private mutating func readWord() throws {
        let word = takeName()
        guard word.unicodeScalars.allSatisfy(Self.belongsInName) else { throw QueryRefusal("A name holds a sign that can't be seen, or an unusual space. Type it again.") }
        if kind == .postgres {
            if word.lowercased() == "e", sign() == "'" { return try add(.text, try readEscaped()) }
            if word.lowercased() == "u", sign() == "&", sign(1) == "'" || sign(1) == "\"" {
                throw QueryRefusal("Write names and texts without U& escapes.")
            }
            try checkLength(word)
        }
        try add(.word, word)
    }
    /// PostgreSQL cuts a longer name off, so it would mean another one.
    private func checkLength(_ name: String) throws {
        if name.utf8.count > 63 { throw QueryRefusal("A name is longer than PostgreSQL allows.") }
    }

    /// Ends where every server ends a number, and refuses one that runs on into a word, because servers and their versions differ on that.
    private mutating func readNumber() throws {
        let start = place, isHex = { (sign: Unicode.Scalar?) in sign.map { $0.value < 128 && $0.properties.isASCIIHexDigit } == true }
        var isWhole = true
        if sign() == "0", let mark = sign(1), "xXbBoO".unicodeScalars.contains(mark), isHex(sign(2)) {
            place += 2
            while isHex(sign()) { place += 1 }
        } else {
            while Self.isDigit(sign()) || (sign() == "_" && Self.isDigit(sign(1)) && kind != .mysql) { place += 1 }
            if sign() == "." {
                isWhole = false
                place += 1
                while Self.isDigit(sign()) { place += 1 }
            }
            if sign() == "e" || sign() == "E", Self.isDigit(sign(1)) || ((sign(1) == "+" || sign(1) == "-") && Self.isDigit(sign(2))) {
                isWhole = false
                place += 2
                while Self.isDigit(sign()) { place += 1 }
            }
        }
        if Self.continuesName(sign()) {
            // In MySQL a name can start with digits, such as 2fa_secret.
            guard kind == .mysql, isWhole else { throw QueryRefusal("Put a space after the number \(Self.string(signs[start..<place])).") }
            while Self.continuesName(sign()) { place += 1 }
            return try add(.word, Self.string(signs[start..<place]))
        }
        if sign() == "." { throw Self.oddDot }
        try add(.number, Self.string(signs[start..<place]))
    }

    /// The place after the closing sign, with a doubled one counting as text.
    private func end(of close: Unicode.Scalar, escapes: Bool) -> Int? {
        var next = place + 1
        while next < signs.count {
            if escapes, signs[next] == "\\" { next += 2; continue }
            if signs[next] == close {
                guard next + 1 < signs.count, signs[next + 1] == close else { return next + 1 }
                next += 1
            }
            next += 1
        }
        return nil
    }

    private mutating func quoted(_ close: Unicode.Scalar, escapes: Bool) throws -> String {
        guard let plain = end(of: close, escapes: false) else { throw QueryRefusal("A quote isn't closed.") }
        // Whether a backslash counts depends on a setting of the server.
        if escapes, end(of: close, escapes: true) != plain { throw QueryRefusal("Write a quote inside a text as two quotes, without a backslash.") }
        return try take(to: plain, close)
    }
    private mutating func take(to end: Int, _ close: Unicode.Scalar) throws -> String {
        let inside = Self.string(signs[(place + 1)..<(end - 1)]), mark = String(Character(close))
        place = end
        let text = inside.replacingOccurrences(of: mark + mark, with: mark)
        if kind == .postgres, close == "\"" { try checkLength(text) }
        return text
    }

    /// What MySQL makes of a backslash in a text, so that a name written with one is still seen.
    private func unescaped(_ text: String) -> String {
        guard kind == .mysql, text.contains("\\") else { return text }
        let known: [Unicode.Scalar: String] = ["n": "\n", "t": "\t", "r": "\r", "0": "\0", "b": "\u{8}", "Z": "\u{1A}", "%": "\\%", "_": "\\_"]
        return Self.replacingEscapes(Array(text.unicodeScalars)) { known[$0] ?? String(Character($0)) }
    }
    private static func replacingEscapes(_ signs: [Unicode.Scalar], _ meaning: (Unicode.Scalar) throws -> String) rethrows -> String {
        var result = String.UnicodeScalarView(), next = 0
        while next < signs.count {
            if signs[next] == "\\", next + 1 < signs.count {
                result.append(contentsOf: try meaning(signs[next + 1]).unicodeScalars)
                next += 2
            } else { result.append(signs[next]); next += 1 }
        }
        return String(result)
    }

    /// E'text' of PostgreSQL. Letters written as numbers could spell a name the app hides.
    private mutating func readEscaped() throws -> String {
        guard let end = end(of: "'", escapes: true), end <= signs.count else { throw QueryRefusal("A quote isn't closed.") }
        // A doubled quote becomes one with a backslash, so that both are read in one go.
        var inside: [Unicode.Scalar] = [], next = place + 1
        while next < end - 1 {
            if signs[next] == "\\" { inside += [signs[next], signs[next + 1]]; next += 2 } else if signs[next] == "'" { inside.append("'"); next += 2 } else { inside.append(signs[next]); next += 1 }
        }
        place = end
        let known: [Unicode.Scalar: String] = ["n": "\n", "t": "\t", "r": "\r", "b": "\u{8}", "f": "\u{C}"]
        return try Self.replacingEscapes(inside) { sign in
            if "xuU01234567".unicodeScalars.contains(sign) { throw QueryRefusal("Write letters as they are, not as numbers after a backslash.") }
            return known[sign] ?? String(Character(sign))
        }
    }

    /// $$text$$ and $name$text$name$.
    private mutating func readDollar() throws {
        if Self.isDigit(sign(1)) { throw QueryRefusal("Write the values into the query. It can't have placeholders such as $1.") }
        var close = place + 1
        while close < signs.count, signs[close] != "$", Self.continuesName(signs[close]) { close += 1 }
        guard close < signs.count, signs[close] == "$" else { throw QueryRefusal("The query holds a $ sign outside a text.") }
        let mark = Array(signs[place...close]), start = close + 1
        var next = start
        while next + mark.count <= signs.count {
            if Array(signs[next..<(next + mark.count)]) == mark {
                place = next + mark.count
                return try add(.text, Self.string(signs[start..<next]))
            }
            next += 1
        }
        throw QueryRefusal("A quote isn't closed.")
    }
}
