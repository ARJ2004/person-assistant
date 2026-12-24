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
    /// Without its quotes.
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

    init(_ sql: String, _ kind: DatabaseKind) throws {
        signs = Array(sql.unicodeScalars)
        self.kind = kind
        try read()
    }

    private func sign(_ offset: Int = 0) -> Unicode.Scalar? {
        signs.indices.contains(place + offset) ? signs[place + offset] : nil
    }
    private static func isSpace(_ sign: Unicode.Scalar) -> Bool { sign == " " || sign == "\n" || sign == "\r" || sign == "\t" || sign.value == 12 }
    private static func isDigit(_ sign: Unicode.Scalar) -> Bool { ("0"..."9").contains(sign) }
    /// Every sign outside ASCII can be part of a name, a space that isn't the ordinary one included.
    private static func startsName(_ sign: Unicode.Scalar) -> Bool {
        ("a"..."z").contains(sign) || ("A"..."Z").contains(sign) || sign == "_" || sign.value > 127
    }
    private static func continuesName(_ sign: Unicode.Scalar) -> Bool { startsName(sign) || isDigit(sign) || sign == "$" }

    private static func string(_ signs: ArraySlice<Unicode.Scalar>) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: signs)
        return String(view)
    }

    private mutating func read() throws {
        var kept = String.UnicodeScalarView()
        while let next = sign() {
            if Self.isSpace(next) { kept.append(next); place += 1; continue }
            guard next.value >= 32, next.value != 127 else { throw QueryRefusal("The query holds a control character.") }
            if try skipComment() { kept.append(" "); continue }
            let start = place
            try readToken(next)
            kept.append(contentsOf: signs[start..<place])
        }
        while tokens.last?.isSymbol(";") == true { tokens.removeLast() }
        guard !tokens.contains(where: { $0.isSymbol(";") }) else { throw QueryRefusal("One statement in each look-up. Take out the semicolon.") }
        clean = String(kept).trimmingCharacters(in: CharacterSet(charactersIn: "; \n\r\t\u{0C}"))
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

    private mutating func readToken(_ first: Unicode.Scalar) throws {
        if Self.startsName(first) { return try readWord() }
        if Self.isDigit(first) { return readNumber() }
        switch first {
        case "'": tokens.append(SQLToken(.text, try quoted("'", escapes: kind == .mysql)))
        case "\"":
            if kind == .mysql { tokens.append(SQLToken(.text, try quoted("\"", escapes: true))) } else { tokens.append(SQLToken(.quoted, try quoted("\"", escapes: false))) }
        case "`":
            guard kind != .postgres else { throw QueryRefusal("PostgreSQL has no ` sign. Put names in double quotes.") }
            tokens.append(SQLToken(.quoted, try quoted("`", escapes: false)))
        case "[" where kind == .sqlite: tokens.append(SQLToken(.quoted, try quoted("]", escapes: false)))
        case "$" where kind == .postgres: try readDollar()
        case "\\": throw QueryRefusal("The query holds a backslash outside a text.")
        default:
            tokens.append(SQLToken(.symbol, String(Character(first))))
            place += 1
        }
    }

    private mutating func readWord() throws {
        let start = place
        while let next = sign(), Self.continuesName(next) { place += 1 }
        let word = Self.string(signs[start..<place])
        if kind == .postgres, ["e", "u"].contains(word.lowercased()) {
            if word.lowercased() == "e", sign() == "'" { return tokens.append(SQLToken(.text, try onlyEscaped())) }
            if word.lowercased() == "u", sign() == "&", sign(1) == "'" || sign(1) == "\"" {
                throw QueryRefusal("Write names and texts without U& escapes.")
            }
        }
        tokens.append(SQLToken(.word, word))
    }

    private mutating func readNumber() {
        let start = place
        while let next = sign() {
            guard Self.continuesName(next) || (next == "." && sign(1).map(Self.isDigit) == true) else { break }
            place += 1
        }
        tokens.append(SQLToken(.number, Self.string(signs[start..<place])))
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
        return take(to: plain, close)
    }
    private mutating func onlyEscaped() throws -> String {
        guard let end = end(of: "'", escapes: true), end <= signs.count else { throw QueryRefusal("A quote isn't closed.") }
        return take(to: end, "'")
    }
    private mutating func take(to end: Int, _ close: Unicode.Scalar) -> String {
        let inside = Self.string(signs[(place + 1)..<(end - 1)]), mark = String(Character(close))
        place = end
        return inside.replacingOccurrences(of: mark + mark, with: mark)
    }

    /// $$text$$ and $name$text$name$.
    private mutating func readDollar() throws {
        if let next = sign(1), Self.isDigit(next) { throw QueryRefusal("Write the values into the query. It can't have placeholders such as $1.") }
        var close = place + 1
        while close < signs.count, signs[close] != "$", Self.continuesName(signs[close]) { close += 1 }
        guard close < signs.count, signs[close] == "$" else { throw QueryRefusal("The query holds a $ sign outside a text.") }
        let mark = Array(signs[place...close]), start = close + 1
        var next = start
        while next + mark.count <= signs.count {
            if Array(signs[next..<(next + mark.count)]) == mark {
                tokens.append(SQLToken(.text, Self.string(signs[start..<next])))
                place = next + mark.count
                return
            }
            next += 1
        }
        throw QueryRefusal("A quote isn't closed.")
    }
}
