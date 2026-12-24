/// Where a query names tables, gives them other names and takes whole rows. Not a parser of SQL: only what the check needs.
/// Where it's unsure it says more rather than less, and a FROM it can't follow is refused.
struct QueryShape {
    struct Table: Equatable {
        /// In small letters, such as ["public", "orders"]. Empty for a join in brackets.
        var path: [String]
        var alias: String?
        var isFunction = false
        /// Which token it is.
        var place = 0
        /// The tables of a join in brackets that has a name of its own.
        var inner: [Table] = []

        var name: String { path.last ?? "" }
        var schema: String? { path.dropLast().last }
        /// What the rest of the query can call it.
        var names: [String] { [alias, path.last].compactMap { $0 } }
    }
    struct Star: Equatable {
        var place: Int
        /// How many brackets it's in.
        var depth: Int
        /// It stands alone, as in SELECT *, and nothing is done with the row.
        var isPlain: Bool
    }
    /// A name given with WITH, and the tokens where it stands for that and not for a table.
    private struct Common { var name: String, places: Range<Int> }

    private(set) var tables: [Table] = []
    /// The tokens that name a table or give one another name, so they're not columns.
    private(set) var places: Set<Int> = []
    /// Of these, the ones that are a name given in the query itself. A bracket after one holds columns.
    private(set) var given: Set<Int> = []
    /// Functions that stand where a table would.
    private(set) var tableFunctions: Set<Int> = []
    private(set) var stars: [Star] = []
    /// A list of new column names after a table, as in users AS u (a, b, c).
    private(set) var renamesColumns = false
    /// The other names of functions whose columns get new names.
    private(set) var renamedFunctions: Set<String> = []
    /// UNION and its like, which name every column after the first part.
    private(set) var combines = false
    /// NATURAL JOIN compares columns that the query doesn't name.
    private(set) var isNatural = false
    /// For each token, the part of the query it's in, such as "select" or "where", and how many brackets it's in.
    private(set) var clauses: [String]
    private(set) var depths: [Int]

    private let tokens: [SQLToken]
    private let kind: DatabaseKind
    private var common: [Common] = []
    /// Where each bracket ends, and the other way round.
    private var ends: [Int: Int] = [:], starts: [Int: Int] = [:]

    private struct Frame {
        var isQuery: Bool
        var isInFrom = false
        var wantsTable = false
        /// The bracket that's open now stands where a table would, so another name can follow it.
        var wantsAlias = false
        /// Set when that bracket belongs to a function.
        var function: [String]?
        /// How many tables there were before that bracket, when it holds a join.
        var join: Int?
        var opener = ""
        var clause = ""
    }

    var givenNames: [String] { common.map(\.name) }
    /// The token names what WITH made, and not a table.
    func isCommon(_ name: String, at place: Int) -> Bool { common.contains { $0.name == name && $0.places.contains(place) } }

    init(_ tokens: [SQLToken], _ kind: DatabaseKind) throws {
        self.tokens = tokens
        self.kind = kind
        clauses = Array(repeating: "", count: tokens.count)
        depths = Array(repeating: 0, count: tokens.count)
        try matchBrackets()
        findCommon()
        try walk()
    }

    // MARK: Looking at tokens

    private func token(_ index: Int) -> SQLToken? { tokens.indices.contains(index) ? tokens[index] : nil }
    private func isSymbol(_ index: Int, _ sign: String) -> Bool { token(index)?.isSymbol(sign) == true }
    /// A word of SQL. After a dot it would be a name.
    private func isWord(_ index: Int, _ words: Set<String>) -> Bool { token(index)?.isWord(in: words) == true && !isSymbol(index - 1, ".") }

    private mutating func matchBrackets() throws {
        var open: [Int] = []
        for (index, token) in tokens.enumerated() where token.kind == .symbol {
            if token.text == "(" || token.text == "[" { open.append(index) }
            guard token.text == ")" || token.text == "]" else { continue }
            guard let start = open.popLast(), (tokens[start].text == "(") == (token.text == ")") else { throw QueryRefusal("The brackets don't match.") }
            ends[start] = index
            starts[index] = start
        }
        guard open.isEmpty else { throw QueryRefusal("The brackets don't match.") }
    }

    // MARK: WITH

    /// name [(columns)] AS [NOT] [MATERIALIZED] ( SELECT …
    private mutating func findCommon() {
        for index in tokens.indices.dropFirst() where isWord(index, ["as"]) {
            var next = index + 1
            if isWord(next, ["not"]) { next += 1 }
            if isWord(next, ["materialized"]) { next += 1 }
            guard isSymbol(next, "("), let end = ends[next], isSymbol(next + 1, "(")
                    || isWord(next + 1, ["select", "with", "values", "insert", "update", "delete", "merge", "table"]) else { continue }
            var name = index - 1
            if let start = starts[name] { name = start - 1; renamesColumns = true }
            guard let found = token(name), found.isName else { continue }
            // The bracket this WITH stands in is as far as the name reaches.
            var before = name - 1, isRecursive = false
            while before >= 0 {
                if let start = starts[before] { before = start - 1; continue }
                if ends[before] != nil { break }
                if isWord(before, ["with"]) { isRecursive = isWord(before + 1, ["recursive"]) }
                before -= 1
            }
            // Inside its own part the name is still the table's, unless the part repeats itself. SQLite doesn't need the word for that.
            let from = isRecursive || kind == .sqlite ? name : end, to = before >= 0 ? ends[before] ?? tokens.count : tokens.count
            common.append(Common(name: found.lower, places: from..<max(from, to)))
            places.insert(name)
            given.insert(name)
        }
    }

    // MARK: Tables

    private static let noTable = QueryRefusal("The app can't tell which table the query reads. Write FROM with the table's name.")
    /// Words that end a table's part, so they're not another name for it. A server that would take one for a name isn't listed with it.
    private static let afterTable: [DatabaseKind: Set<String>] = {
        let shared: Set<String> = ["where", "join", "inner", "left", "right", "cross", "natural", "on", "using", "group", "order", "having", "limit", "offset",
                                   "union", "intersect", "except", "window", "select", "from"]
        return [.postgres: shared.union(["full", "fetch", "for", "tablesample", "with"]),
                .mysql: shared.union(["fetch", "for", "straight_join", "use", "force", "ignore", "partition", "lock", "into", "procedure"]),
                .sqlite: shared.union(["full", "indexed", "not"])]
    }()
    private static let clauseWords: Set<String> = ["select", "where", "group", "order", "having", "limit", "offset", "window", "fetch", "for"]
    /// In their brackets, FROM isn't followed by a table.
    private static let withFrom: Set<String> = ["extract", "substring", "substr", "trim", "overlay", "position", "normalize"]

    private mutating func walk() throws {
        var frames = [Frame(isQuery: true)], index = 0
        while index < tokens.count {
            let token = tokens[index], top = frames.count - 1
            clauses[index] = frames[top].clause
            depths[index] = top
            if token.isSymbol("(") {
                let startsQuery = isWord(index + 1, ["select", "with", "values", "table"]), isJoin = frames[top].wantsTable && !startsQuery
                if frames[top].wantsTable {
                    frames[top].wantsTable = false
                    frames[top].wantsAlias = true
                    frames[top].join = isJoin ? tables.count : nil
                }
                frames.append(Frame(isQuery: startsQuery || isJoin, isInFrom: isJoin, wantsTable: isJoin,
                                    opener: index > 0 && tokens[index - 1].isName ? tokens[index - 1].lower : "", clause: startsQuery ? "" : frames[top].clause))
                index += 1
                continue
            }
            if token.isSymbol("[") { frames.append(Frame(isQuery: false, clause: frames[top].clause)); index += 1; continue }
            if token.isSymbol("]") { frames.removeLast(); index += 1; continue }
            if token.isSymbol(")") {
                if frames[top].wantsTable { throw Self.noTable }
                frames.removeLast()
                index += 1
                try closeBracket(&index, &frames[top - 1])
                continue
            }
            if token.isSymbol("*") { noteStar(index, depth: top) }
            if token.isSymbol(","), frames[top].isInFrom { frames[top].wantsTable = true; index += 1; continue }
            if token.kind == .word, !isSymbol(index - 1, "."), try readWord(token.lower, index, &frames[top]) { index += 1; continue }
            if frames[top].wantsTable {
                guard token.isName else { throw Self.noTable }
                try readTable(&index, &frames[top])
                continue
            }
            index += 1
        }
        if frames[0].wantsTable { throw Self.noTable }
    }

    /// True when the word is done with.
    private mutating func readWord(_ word: String, _ index: Int, _ frame: inout Frame) throws -> Bool {
        if ["union", "intersect", "except", "minus"].contains(word), !frame.wantsTable { combines = true; frame.isInFrom = false }
        if word == "natural" { isNatural = true }
        let isFrom = word == "from" && !(isWord(index - 1, ["distinct"]) && isWord(index - 2, ["is", "not"]))
        if isFrom, !Self.withFrom.contains(frame.opener) { frame.isQuery = true }
        guard frame.isQuery else { return false }
        if isFrom || word == "join" || word == "straight_join" {
            if frame.wantsTable { throw Self.noTable }
            frame.isInFrom = true; frame.wantsTable = true; frame.clause = "from"
            return true
        }
        if frame.wantsTable {
            if (word == "lateral" && kind != .sqlite) || (word == "only" && kind == .postgres) { return true }
            if Self.clauseWords.contains(word) || (word == "rows" && isWord(index + 1, ["from"])) { throw Self.noTable }
        } else if Self.clauseWords.contains(word) { frame.isInFrom = false; frame.clause = word }
        return false
    }

    private mutating func readTable(_ index: inout Int, _ frame: inout Frame) throws {
        let start = index
        var path = [tokens[index].lower]
        places.insert(index)
        index += 1
        while isSymbol(index, "."), let next = token(index + 1), next.isName {
            path.append(next.lower)
            places.insert(index + 1)
            index += 2
        }
        // PostgreSQL takes users* for the table and those that inherit from it, and then another name.
        if isSymbol(index, ".") || isSymbol(index, "*") { throw Self.noTable }
        frame.wantsTable = false
        if isSymbol(index, "(") {
            frame.wantsAlias = true
            frame.function = path
            tableFunctions.insert(index - 1)
        } else { tables.append(Table(path: path, alias: try readAlias(&index, isFunction: false), place: start)) }
    }

    /// After the bracket of a function, a query or a join that stands where a table would.
    private mutating func closeBracket(_ index: inout Int, _ frame: inout Frame) throws {
        guard frame.wantsAlias else { return }
        let function = frame.function, join = frame.join, place = index
        frame.wantsAlias = false; frame.function = nil; frame.join = nil
        let alias = try readAlias(&index, isFunction: function != nil)
        if let function { tables.append(Table(path: function, alias: alias, isFunction: true, place: place)) } else if let join, alias != nil {
            tables.append(Table(path: [], alias: alias, place: place, inner: Array(tables[join...])))
        }
    }

    private mutating func readAlias(_ index: inout Int, isFunction: Bool) throws -> String? {
        let alias = try readName(&index, isFunction: isFunction)
        // MySQL takes users = u for users AS u. Only these signs can follow a table and leave it as it was read.
        if let next = token(index), next.kind == .symbol, ![",", ")", "("].contains(next.text) { throw Self.noTable }
        return alias
    }
    private mutating func readName(_ index: inout Int, isFunction: Bool) throws -> String? {
        if isFunction, isWord(index, ["with"]), isWord(index + 1, ["ordinality"]) { index += 2 }
        if isWord(index, ["as"]) {
            index += 1
            // The columns of a function, with no name for the whole.
            if isFunction, isSymbol(index, "(") { return nil }
            guard token(index)?.isName == true else { throw Self.noTable }
        } else {
            guard let next = token(index), next.kind != .text else { if index < tokens.count { throw Self.noTable }; return nil }
            guard next.isName, !next.isWord(in: Self.afterTable[kind] ?? []) else { return nil }
        }
        let name = tokens[index].lower
        places.insert(index)
        given.insert(index)
        index += 1
        if isSymbol(index, "(") { if isFunction { renamedFunctions.insert(name) } else { renamesColumns = true } }
        return name
    }

    // MARK: Stars

    private static let afterStar: Set<String> = ["from", "where", "union", "intersect", "except", "limit", "order", "group", "having", "offset", "fetch", "window",
                                                 "for", "into", "procedure", "lock"]

    /// Tells the star of a row from the one that multiplies, and from count(*).
    private mutating func noteStar(_ index: Int, depth: Int) {
        let before = token(index - 1), after = token(index + 1)
        if before?.isSymbol("(") == true, token(index - 2)?.isName == true, after?.isSymbol(")") == true { return }
        let endsThere = after == nil || after?.isSymbol(",") == true || after?.isSymbol(")") == true || after?.isWord(in: Self.afterStar) == true
        let multiplies = switch before?.kind {
        case .number, .text, .quoted: true
        case .symbol: [")", "]", "*"].contains(before?.text ?? "")
        case .word: isSymbol(index - 2, ".") || before?.isWord("select", "distinct", "all") == false
        case nil: false
        }
        if endsThere || before?.isSymbol(".") == true || !multiplies { stars.append(Star(place: index, depth: depth, isPlain: endsThere)) }
    }
}
