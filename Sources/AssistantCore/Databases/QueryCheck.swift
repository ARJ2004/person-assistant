import Foundation

/// The first layer that keeps look-ups to reading: one statement that can only read, and that brings back nothing the app hides.
/// The database's own read-only transaction stands behind it, so a mistake here still changes nothing.
struct QueryCheck {
    static let longest = 10_000

    let kind: DatabaseKind
    let hidden: HiddenColumns
    let outline: DatabaseOutline

    /// A query that may be run.
    struct Passed: Equatable {
        var sql: String
        /// Columns it brings back whose meaning stands in the column beside them, as in a table of settings. In small letters.
        var values: Set<String> = []
    }

    /// The query as it may be run, or a `QueryRefusal`.
    func clean(_ sql: String) throws -> String { try pass(sql).sql }

    func pass(_ sql: String) throws -> Passed {
        guard sql.count <= Self.longest else { throw QueryRefusal("The query is too long.") }
        let text = try SQLText(sql, kind), tokens = text.tokens
        guard let first = tokens.first else { throw QueryRefusal("The query is empty.") }
        if tokens.contains(where: { $0.isWord("outfile", "dumpfile") }) { throw QueryRefusal("The app only reads, and never writes a file.") }
        var values: Set<String> = []
        switch first.lower {
        case "select" where first.kind == .word, "with" where first.kind == .word: values = try checkBody(tokens)
        case "explain" where first.kind == .word:
            let start = try startAfterExplain(tokens)
            values = try checkBody(Array(tokens[start...]))
        case "show" where first.kind == .word: try checkShow(tokens)
        default: throw QueryRefusal("Start with SELECT, WITH, SHOW or EXPLAIN. The app only reads.")
        }
        return Passed(sql: text.clean, values: values)
    }

    // MARK: Explain and show

    private func startAfterExplain(_ tokens: [SQLToken]) throws -> Int {
        let allowed: Set<String> = ["verbose", "costs", "settings", "buffers", "timing", "summary", "format", "json", "text", "xml", "yaml", "on", "off",
                                    "true", "false", "query", "plan", "tree", "traditional", "extended", "partitions", "generic_plan", "memory"]
        for index in tokens.indices.dropFirst() {
            let token = tokens[index]
            if token.isWord("select", "with") { return index }
            if token.isWord("analyze", "analyse") { throw QueryRefusal("EXPLAIN ANALYZE runs the query. Use EXPLAIN without it.") }
            guard token.isWord(in: allowed) || ["(", ")", ",", "="].contains(token.text) else { break }
        }
        throw QueryRefusal("EXPLAIN works here only with a SELECT or WITH after it.")
    }

    private func checkShow(_ tokens: [SQLToken]) throws {
        let words = tokens.dropFirst().map(\.lower)
        switch kind {
        case .postgres:
            let settings: Set<String> = ["server_version", "server_version_num", "timezone", "datestyle", "intervalstyle", "server_encoding", "client_encoding",
                                         "search_path", "lc_collate", "lc_ctype", "transaction_read_only", "statement_timeout", "standard_conforming_strings"]
            if words == ["time", "zone"] || (words.count == 1 && settings.contains(words[0])) { return }
            throw QueryRefusal("The app shows only settings such as server_version, timezone and search_path. For tables, use the list of tables.")
        case .mysql:
            let rest = words.drop { ["full", "extended"].contains($0) }
            let isFine = switch rest.first {
            case "tables", "columns", "fields", "index", "indexes", "keys", "triggers": true
            case "table": rest.dropFirst().first == "status"
            case "create": ["table", "view", "trigger"].contains(rest.dropFirst().first ?? "")
            default: false
            }
            let elsewhere: Set<String> = ["select", "into", "mysql", "performance_schema", "sys"]
            guard isFine, !tokens.contains(where: { $0.isSymbol("(") || ($0.isName && elsewhere.contains($0.lower)) }) else {
                throw QueryRefusal("The app runs only SHOW TABLES, COLUMNS, INDEX, TRIGGERS, TABLE STATUS and CREATE TABLE.")
            }
        case .sqlite: throw QueryRefusal("SQLite has no SHOW. Use the list of tables.")
        }
    }

    // MARK: Queries

    private func checkBody(_ tokens: [SQLToken]) throws -> Set<String> {
        try checkWords(tokens)
        let shape = try QueryShape(tokens, kind)
        try checkFunctions(tokens, shape)
        for table in shape.tables where !table.path.isEmpty { try checkTable(table, tokens, shape) }
        try checkGivenNames(shape)
        try checkHiddenNames(tokens, shape)
        try checkJSON(tokens, shape)
        try checkWholeRows(tokens, shape)
        return try checkValues(tokens, shape)
    }

    private static func isAfterDot(_ index: Int, _ tokens: [SQLToken]) -> Bool { index > 0 && tokens[index - 1].isSymbol(".") }
    /// The name stands right after AS, so it's a label and not a column.
    private static func isLabel(_ index: Int, _ tokens: [SQLToken]) -> Bool { index > 0 && tokens[index - 1].isWord("as") && !isAfterDot(index - 1, tokens) }

    private func checkWords(_ tokens: [SQLToken]) throws {
        for (index, token) in tokens.enumerated() where token.kind == .word && !Self.isAfterDot(index, tokens) {
            let next = index + 1 < tokens.count ? tokens[index + 1] : nil
            switch token.lower {
            // MySQL has functions named insert and replace.
            case "insert", "replace": if next?.isSymbol("(") == true { continue }; fallthrough
            case "update", "delete", "merge", "into":
                throw QueryRefusal("The app only reads, and \(token.text.uppercased()) changes something. If it's the name of a column, put it in quotes.")
            case "for": if next?.isWord("update", "share", "no", "key") == true { throw QueryRefusal("A look-up can't lock rows. Leave out FOR \((next?.text ?? "").uppercased()).") }
            case "lock": if next?.isWord("in") == true { throw QueryRefusal("A look-up can't lock rows. Leave out LOCK IN SHARE MODE.") }
            case "value": if next?.isWord("for") == true { throw QueryRefusal("A look-up can't take the next number of a sequence.") }
            case "table": throw QueryRefusal("Write SELECT with the columns you need instead of TABLE.")
            case "procedure" where kind == .mysql: throw QueryRefusal("Leave out PROCEDURE. It shows values of columns the app hides.")
            case "current_user", "session_user", "system_user", "current_role": throw Self.aboutTheConnection
            case "user": if kind == .postgres { throw QueryRefusal("Put the name user in double quotes if it's a table or a column.") }
            default: break
            }
        }
    }
    private static let aboutTheConnection = QueryRefusal("The app doesn't show how it's connected.")

    private func checkFunctions(_ tokens: [SQLToken], _ shape: QueryShape) throws {
        let known = KnownFunctions.names(kind)
        for index in tokens.indices.dropLast() where tokens[index].isName && tokens[index + 1].isSymbol("(") && !shape.given.contains(index) {
            let name = tokens[index], isAfterDot = Self.isAfterDot(index, tokens)
            if KnownFunctions.aboutTheConnection.contains(name.lower) { throw Self.aboutTheConnection }
            if name.kind == .word, !isAfterDot, KnownFunctions.words.contains(name.lower) { continue }
            // PostgreSQL reads name(row) as row.name.
            if hidden.hides(name.text) { throw QueryRefusal("The app hides what's in \(name.text). Leave that column out of the query.") }
            // With a schema in front, or in quotes, it could be one of the project's own with the same name.
            let isOwn = isAfterDot && !(kind == .postgres && tokens[index - 2].isWord("pg_catalog") && !Self.isAfterDot(index - 2, tokens))
            guard name.kind == .word, known.contains(name.lower), !isOwn else {
                throw QueryRefusal("The app doesn't run the function \(name.lower). It runs only the server's own functions that do nothing but read, "
                                   + "such as count, coalesce, lower and those for dates and JSON.")
            }
            if KnownFunctions.pairs.contains(name.lower), !shape.tableFunctions.contains(index) {
                throw QueryRefusal("Put \(name.lower) into FROM, and read its key and its value side by side.")
            }
        }
    }

    // MARK: Tables

    private static let postgresCatalog: Set<String> = [
        "pg_class", "pg_namespace", "pg_attribute", "pg_attrdef", "pg_constraint", "pg_index", "pg_indexes", "pg_type", "pg_enum", "pg_range", "pg_proc", "pg_trigger",
        "pg_views", "pg_matviews", "pg_tables", "pg_description", "pg_sequences", "pg_sequence", "pg_inherits", "pg_depend", "pg_rewrite", "pg_rules", "pg_policy",
        "pg_policies", "pg_extension", "pg_collation", "pg_partitioned_table", "pg_database", "pg_stat_user_tables", "pg_stat_all_tables", "pg_stat_user_indexes",
        "pg_stat_all_indexes", "pg_statio_user_tables", "pg_locks"]
    private static let mysqlCatalog: Set<String> = [
        "tables", "columns", "statistics", "key_column_usage", "referential_constraints", "table_constraints", "check_constraints", "views", "triggers", "routines",
        "parameters", "partitions", "schemata"]
    private static let sqliteCatalog: Set<String> = ["sqlite_master", "sqlite_schema", "sqlite_sequence"]

    /// One of the server's own tables that say how the database is built. The others hold examples of values, other people's
    /// queries, or how users sign in.
    private func isCatalog(_ table: QueryShape.Table) -> Bool {
        let name = table.name, schema = table.schema ?? ""
        return switch kind {
        case .postgres:
            schema == "information_schema" ? !name.hasSuffix("_options") && !name.hasPrefix("user_mapping") : ["", "pg_catalog"].contains(schema) && Self.postgresCatalog.contains(name)
        case .mysql: (schema == "information_schema" && Self.mysqlCatalog.contains(name)) || (schema.isEmpty && name == "dual")
        case .sqlite: Self.sqliteCatalog.contains(name) || (name.hasPrefix("pragma_") && KnownFunctions.names(.sqlite).contains(name))
        }
    }

    private func checkTable(_ table: QueryShape.Table, _ tokens: [SQLToken], _ shape: QueryShape) throws {
        let name = table.name, schema = table.schema ?? ""
        let isServers = switch kind {
        case .postgres: name.hasPrefix("pg_") || ["pg_catalog", "information_schema", "pg_toast"].contains(schema)
        case .mysql: ["mysql", "performance_schema", "sys", "information_schema"].contains(schema)
        case .sqlite: name.hasPrefix("sqlite_") || name.hasPrefix("pragma_")
        }
        if isServers, !table.isFunction, !isCatalog(table) { throw QueryRefusal("The app doesn't read \(name), because it can show what it hides elsewhere.") }
        // A column that the app took for a table would get past the check of names.
        if table.place > 0, tokens[table.place - 1].isSymbol(","), hidden.hides(name), !table.isFunction, known(table).isEmpty, !shape.isCommon(name, at: table.place) {
            throw QueryRefusal("There's no table \(name) in the list of tables.")
        }
    }

    /// What the list of tables has under this name.
    private func known(_ table: QueryShape.Table) -> [DatabaseOutline.Table] {
        outline.tables.filter { $0.name.lowercased() == table.name && (table.schema == nil || $0.schema.isEmpty || $0.schema.lowercased() == table.schema) }
    }
    /// A table of the project, and not a function, something made by WITH or one of the server's own.
    private func isReal(_ table: QueryShape.Table, _ shape: QueryShape) -> Bool {
        !table.path.isEmpty && !table.isFunction && !(table.schema == nil && shape.isCommon(table.name, at: table.place)) && !isCatalog(table)
    }
    /// The same name for two things is where one of them could be taken for the other.
    private func checkGivenNames(_ shape: QueryShape) throws {
        let tables = Set(outline.tables.map { $0.name.lowercased() })
        if let name = shape.givenNames.first(where: { tables.contains($0) || $0.hasPrefix("pg_") || $0.hasPrefix("sqlite_") }) {
            throw QueryRefusal("Give the WITH part \(name) a name that no table has.")
        }
    }

    // MARK: Hidden columns

    private var allColumns: Set<String> { Set(outline.tables.flatMap(\.columns).map { $0.name.lowercased() }) }
    private static func labels(_ tokens: [SQLToken]) -> Set<String> { Set(tokens.indices.filter { tokens[$0].isName && isLabel($0, tokens) }.map { tokens[$0].lower }) }

    private func checkHiddenNames(_ tokens: [SQLToken], _ shape: QueryShape) throws {
        // MySQL takes several letters for the same one, more than the app knows of. So a name with others than plain letters has to be a known one.
        let plain = kind == .mysql ? allColumns.union(outline.tables.map { $0.name.lowercased() }).union(Self.labels(tokens)) : []
        for (index, token) in tokens.enumerated() where (token.isName || token.kind == .number) && !shape.places.contains(index) {
            if token.kind == .number, !token.text.contains(where: \.isLetter) { continue }
            // The name of a table, or a label.
            if (index + 1 < tokens.count && tokens[index + 1].isSymbol(".")) || Self.isLabel(index, tokens) { continue }
            if hidden.hides(token.text) { throw QueryRefusal("The app hides what's in \(token.text). Leave that column out of the query.") }
            if kind == .mysql, !token.text.allSatisfy(\.isASCII), !plain.contains(token.lower) {
                throw QueryRefusal("There's no column \(token.text) in the list of tables.")
            }
        }
    }

    /// A name inside JSON is a text: after an arrow, in square brackets, or in a function for JSON.
    private func checkJSON(_ tokens: [SQLToken], _ shape: QueryShape) throws {
        struct Bracket { var function = "", isJSON = false, isPath = false, hasComma = false }
        let documents = Set(outline.tables.flatMap(\.columns).filter { $0.type.lowercased().contains("json") }.map { $0.name.lowercased() })
        var brackets: [Bracket] = []
        func isSymbol(_ index: Int, _ signs: Set<String>) -> Bool { index >= 0 && index < tokens.count && tokens[index].kind == .symbol && signs.contains(tokens[index].text) }
        for (index, token) in tokens.enumerated() {
            let before = index > 0 ? tokens[index - 1] : nil
            // -> ->> #> #>>
            let isAfterArrow = isSymbol(index - 1, [">"]) && !token.isSymbol(">") && (isSymbol(index - 2, ["-", "#"]) || (isSymbol(index - 2, [">"]) && isSymbol(index - 3, ["-", "#"])))
            let isPlace = token.kind == .text || (token.kind == .number && token.text.allSatisfy(\.isNumber))
            if isAfterArrow, !isPlace, !token.isWord("array"), !token.isSymbol("-") {
                throw QueryRefusal("Write the name of a field inside JSON as a plain text, such as ->> 'status'.")
            }
            if token.isName, documents.contains(token.lower), !shape.places.contains(index), !(isSymbol(index + 1, ["-", "#"]) && isSymbol(index + 2, [">"])) {
                let function = brackets.last { !$0.function.isEmpty && !KnownFunctions.words.contains($0.function) }?.function ?? ""
                if !function.isEmpty, !function.contains("json"), !KnownFunctions.keepJSON.contains(function) {
                    throw QueryRefusal("Don't put the whole of \(token.text) into \(function). Take the field you need out of it with ->> or a function for JSON.")
                }
            }
            if token.isSymbol("(") {
                let name = before?.isName == true ? before?.lower ?? "" : ""
                brackets.append(Bracket(function: name, isJSON: brackets.last?.isJSON == true || name.contains("json"), isPath: KnownFunctions.paths.contains(name)))
                continue
            }
            if token.isSymbol("[") {
                // ARRAY[…] is a list of values, except after an arrow. Anything else in front is JSON or an array to look into.
                let isList = before?.isWord("array") == true
                brackets.append(Bracket(isJSON: isList ? isSymbol(index - 2, [">"]) : before?.isName == true || before?.isSymbol(")") == true || before?.isSymbol("]") == true))
                continue
            }
            if token.isSymbol(")") || token.isSymbol("]") { _ = brackets.popLast(); continue }
            if token.isSymbol(","), !brackets.isEmpty { brackets[brackets.count - 1].hasComma = true }
            let isInPath = brackets.last?.isPath == true && brackets.last?.hasComma == true
            if isInPath, !isPlace, !isSymbol(index, [",", ":", "-"]), !token.isWord(in: Self.besidePaths) {
                throw QueryRefusal("Write the path inside JSON as one plain text, such as '$.status'.")
            }
            if token.kind == .text, isAfterArrow || isInPath || brackets.last?.isJSON == true || before?.isSymbol(">") == true {
                try checkPath(token.text, isPath: isAfterArrow || isInPath)
            }
        }
    }
    private static let besidePaths: Set<String> = [
        "jsonpath", "text", "json", "jsonb", "true", "false", "null", "returning", "varchar", "char", "int", "integer", "signed", "unsigned", "numeric", "decimal",
        "date", "datetime", "on", "error", "empty", "default", "with", "without", "wrapper"]

    private func checkPath(_ text: String, isPath: Bool) throws {
        let names = text.split { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }.map(String.init)
        // A longer one is a sentence, or a whole document to compare with.
        if isPath || names.count <= 8, let name = names.first(where: hidden.hides) {
            throw QueryRefusal("The app hides what's in \(name), inside JSON too. Leave it out of the query.")
        }
        guard isPath else { return }
        if text.contains("\\") { throw QueryRefusal("Write the path inside JSON without a backslash.") }
        // Every value of a document, without the names that tell what to hide.
        let everything = QueryRefusal("Name the fields you need inside JSON. The path can't take all of them at once.")
        if text.firstMatch(of: /keyvalue\s*\(/) != nil { throw everything }
        for star in text.matches(of: /(?:\.\s*\*{1,2}|\*\*)(?:\{[^}]*\})?/) {
            let rest = text[star.range.upperBound...]
            if rest.prefixMatch(of: /\s*\.\s*["A-Za-z_]/) == nil || rest.prefixMatch(of: /\s*\.\s*(?:type|size)\b/) != nil { throw everything }
        }
    }

    // MARK: Whole rows

    private static let systemColumns: Set<String> = ["ctid", "xmin", "xmax", "cmin", "cmax", "tableoid", "oid", "rowid", "_rowid_", "key", "value"]

    /// A table with a hidden column may be read only in ways that keep each column's name, because the values are hidden by name.
    /// The same goes for a table of settings, where one column has the name of what's in the other.
    private func checkWholeRows(_ tokens: [SQLToken], _ shape: QueryShape) throws {
        let guarded = shape.tables.filter { hidesSomething($0, shape) || pair($0, shape) != nil }
        if let first = guarded.first { try checkStars(tokens, shape, guarded, Self.advice(first)) }
        guard kind == .postgres else { return }
        let names = Set(guarded.flatMap(\.names)), rows = names.union(shape.tables.filter { !$0.inner.isEmpty || isReal($0, shape) }.flatMap(\.names))
        let columns = allColumns.union(Self.systemColumns).union(Self.labels(tokens))
        for (index, token) in tokens.enumerated() where token.isName && !shape.places.contains(index) {
            guard index + 1 < tokens.count, tokens[index + 1].isSymbol(".") else {
                if names.contains(token.lower), !Self.isAfterDot(index, tokens), !(index + 1 < tokens.count && tokens[index + 1].isSymbol("(")) {
                    throw QueryRefusal("\(Self.advice(guarded.first { $0.names.contains(token.lower) })) Name the columns you need instead of the whole row \(token.text).")
                }
                continue
            }
            // PostgreSQL also takes row.function for function(row).
            if rows.contains(token.lower), index + 2 < tokens.count, tokens[index + 2].isName, !shape.places.contains(index + 2), !columns.contains(tokens[index + 2].lower) {
                throw QueryRefusal("There's no column \(tokens[index + 2].text) in the list of tables.")
            }
        }
    }
    private static func advice(_ table: QueryShape.Table?) -> String {
        "\(table.flatMap { $0.path.last ?? $0.alias } ?? "That table") has columns the app hides, or may have."
    }

    private func checkStars(_ tokens: [SQLToken], _ shape: QueryShape, _ guarded: [QueryShape.Table], _ advice: String) throws {
        if shape.renamesColumns || guarded.contains(where: { $0.isFunction && shape.renamedFunctions.contains($0.alias ?? "") }) {
            throw QueryRefusal("\(advice) Don't give its columns new names in a list. Name the ones you need.")
        }
        for star in shape.stars where !star.isPlain || star.depth > 0 || shape.combines {
            throw QueryRefusal("\(advice) Name the columns you need instead of *.")
        }
        if shape.isNatural { throw QueryRefusal("\(advice) Say with ON or USING which columns belong together instead of NATURAL.") }
        guard !shape.stars.isEmpty else { return }
        // A place in the row can be a hidden column's, and its order would show something of it.
        for index in tokens.indices.dropFirst() where shape.depths[index] == 0 && tokens[index].kind == .number && ["order", "group"].contains(shape.clauses[index]) {
            if tokens[index - 1].isWord("by") || tokens[index - 1].isSymbol(",") { throw QueryRefusal("\(advice) With *, order and group by a column's name and not by its place.") }
        }
        // SQLite reads what's hidden as nothing, so rows that differ only there would count as one.
        if kind == .sqlite, tokens.count > 1, tokens[1].isWord("distinct") { throw QueryRefusal("\(advice) Name the columns you need after DISTINCT.") }
    }

    private func hidesSomething(_ table: QueryShape.Table, _ shape: QueryShape) -> Bool {
        if !table.inner.isEmpty { return table.inner.contains { hidesSomething($0, shape) || pair($0, shape) != nil } }
        guard isReal(table, shape) else { return false }
        let found = known(table)
        // One the app doesn't know may hold anything.
        return found.isEmpty || found.contains { $0.columns.contains { hidden.hides($0.name) } }
    }

    // MARK: Names with values

    /// The columns of a table that has the name of a setting or a field in one column and its value in another. Nil stands for
    /// every column that sounds like one.
    private struct Pair { var names: Set<String>?, values: Set<String>? }

    private func pair(_ table: QueryShape.Table, _ shape: QueryShape) -> Pair? {
        if table.isFunction { return KnownFunctions.pairs.contains(table.name) ? Pair(names: ["key", "fullkey"], values: ["value", "atom"]) : nil }
        guard isReal(table, shape) else { return nil }
        let columns = known(table).flatMap(\.columns)
        guard !columns.isEmpty else { return Pair() }
        let names = columns.filter { HiddenColumns.isNameOfPair($0.name) }, values = columns.filter { HiddenColumns.isValueOfPair($0.name) && Self.isText($0.type) }
        return names.isEmpty || values.isEmpty ? nil : Pair(names: Set(names.map { $0.name.lowercased() }), values: Set(values.map { $0.name.lowercased() }))
    }
    private static func isText(_ type: String) -> Bool {
        let type = type.lowercased()
        return type.isEmpty || ["char", "text", "json", "clob", "blob", "binary", "bytea", "string", "xml", "store"].contains { type.contains($0) }
    }

    /// Whether such a value has to be hidden shows only in the column beside it, so the two have to come back together, as they are.
    private func checkValues(_ tokens: [SQLToken], _ shape: QueryShape) throws -> Set<String> {
        let found = shape.tables.compactMap { table in pair(table, shape).map { (table: table, pair: $0) } }
        guard !found.isEmpty else { return [] }
        for token in tokens where token.kind == .text {
            let names = token.text.split { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }.map(String.init)
            if let name = names.first(where: hidden.hidesSetting) { throw QueryRefusal("The app hides the value of \(name). Leave it out of the query.") }
        }
        func qualifier(_ index: Int) -> String? { index > 1 && Self.isAfterDot(index, tokens) ? tokens[index - 2].lower : nil }
        func belongs(_ index: Int, _ part: (Pair) -> Set<String>?, _ sounds: (String) -> Bool) -> Bool {
            let front = qualifier(index)
            return found.contains { entry in
                if let front, !entry.table.names.contains(front) { return false }
                return part(entry.pair)?.contains(tokens[index].lower) ?? sounds(tokens[index].text)
            }
        }
        /// An item of the outermost SELECT with nothing done to it and no other name.
        func isBare(_ index: Int) -> Bool {
            var start = index
            while start > 1, Self.isAfterDot(start, tokens) { start -= 2 }
            guard shape.depths[index] == 0, shape.clauses[index] == "select", start > 0 else { return false }
            guard tokens[start - 1].isSymbol(",") || tokens[start - 1].isWord("select", "distinct", "all") else { return false }
            return index + 1 == tokens.count || tokens[index + 1].isSymbol(",") || tokens[index + 1].isWord("from")
        }
        let columns = tokens.indices.filter { index in
            tokens[index].isName && !shape.places.contains(index) && !Self.isLabel(index, tokens)
                && !(index + 1 < tokens.count && (tokens[index + 1].isSymbol(".") || tokens[index + 1].isSymbol("(")))
        }
        let names = columns.filter { isBare($0) && belongs($0, \.names, HiddenColumns.isNameOfPair) }.map(qualifier)
        let stars = shape.stars.filter { $0.depth == 0 }.map { qualifier($0.place) }
        var values: Set<String> = []
        for index in columns where belongs(index, \.values, HiddenColumns.isValueOfPair) {
            values.insert(tokens[index].lower)
            // To compare with it is fine. What's compared is in the query already.
            if ["where", "from", "group", "order", "having", "limit"].contains(shape.clauses[index]) { continue }
            let front = qualifier(index)
            guard isBare(index), !shape.combines, names.contains(front) || stars.contains(nil) || stars.contains(front) else {
                throw QueryRefusal("Read \(tokens[index].text) together with the column that says what it's the value of, both as they are, in the outermost SELECT. "
                                   + "The app hides the value when that name is one of a secret.")
            }
        }
        if !shape.stars.isEmpty { values.formUnion(found.flatMap { $0.pair.values ?? [] }) }
        return values
    }
}
