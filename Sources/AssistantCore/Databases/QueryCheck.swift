import Foundation

/// The first layer that keeps look-ups to reading: one statement that can only read, and that brings back nothing the app hides.
/// The database's own read-only transaction stands behind it, so a mistake here still changes nothing.
struct QueryCheck {
    static let longest = 10_000

    let kind: DatabaseKind
    let hidden: HiddenColumns
    let outline: DatabaseOutline

    /// The query as it may be run, or a `QueryRefusal`.
    func clean(_ sql: String) throws -> String {
        guard sql.count <= Self.longest else { throw QueryRefusal("The query is too long.") }
        let text = try SQLText(sql, kind), tokens = text.tokens
        guard let first = tokens.first else { throw QueryRefusal("The query is empty.") }
        switch first.lower {
        case "select" where first.kind == .word, "with" where first.kind == .word: try checkBody(tokens)
        case "explain" where first.kind == .word:
            let start = try startAfterExplain(tokens)
            try checkBody(Array(tokens[start...]))
        case "show" where first.kind == .word: try checkShow(tokens)
        default: throw QueryRefusal("Start with SELECT, WITH, SHOW or EXPLAIN. The app only reads.")
        }
        return text.clean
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
            guard isFine, !tokens.contains(where: { $0.isSymbol("(") || $0.isSymbol("@") || $0.isWord("select", "mysql", "performance_schema", "sys") }) else {
                throw QueryRefusal("The app runs only SHOW TABLES, COLUMNS, INDEX, TRIGGERS, TABLE STATUS and CREATE TABLE.")
            }
        case .sqlite: throw QueryRefusal("SQLite has no SHOW. Use the list of tables.")
        }
    }

    // MARK: Queries

    private func checkBody(_ tokens: [SQLToken]) throws {
        try checkWords(tokens)
        try checkFunctions(tokens)
        let shape = QueryShape(tokens)
        for table in shape.tables { try checkTable(table) }
        try checkHiddenNames(tokens, shape)
        try checkWholeRows(tokens, shape)
    }

    private func checkWords(_ tokens: [SQLToken]) throws {
        for (index, token) in tokens.enumerated() where token.kind == .word && !(index > 0 && tokens[index - 1].isSymbol(".")) {
            let next = index + 1 < tokens.count ? tokens[index + 1] : nil
            switch token.lower {
            // MySQL has functions named insert and replace.
            case "insert", "replace": if next?.isSymbol("(") == true { continue }; fallthrough
            case "update", "delete", "merge", "into":
                throw QueryRefusal("The app only reads, and \(token.text.uppercased()) changes something. If it's the name of a column, put it in quotes.")
            case "for": if next?.isWord("update", "share", "no", "key") == true { throw QueryRefusal("A look-up can't lock rows. Leave out FOR \((next?.text ?? "").uppercased()).") }
            case "lock": if next?.isWord("in") == true { throw QueryRefusal("A look-up can't lock rows. Leave out LOCK IN SHARE MODE.") }
            case "table": throw QueryRefusal("Write SELECT with the columns you need instead of TABLE.")
            case "current_user", "session_user", "system_user", "current_role": throw Self.aboutTheConnection
            case "user": if kind == .postgres { throw QueryRefusal("Put the name user in double quotes if it's a table or a column.") }
            default: break
            }
        }
        if kind == .mysql, zip(tokens, tokens.dropFirst()).contains(where: { ($0.isSymbol(":") && $1.isSymbol("=")) || ($0.isSymbol("@") && $1.isSymbol("@")) }) {
            throw QueryRefusal("A look-up can't set variables or read the server's settings.")
        }
    }
    private static let aboutTheConnection = QueryRefusal("The app doesn't show how it's connected.")

    /// They wait, stop others, reach files or other servers, change settings or counters, or run a query given as a text.
    private static let refusedFunctions: Set<String> = [
        "set_config", "nextval", "setval", "loread", "lowrite", "pg_notify", "pg_reload_conf", "pg_promote", "pg_prewarm", "pg_stat_file", "ts_stat",
        "crosstab", "crosstab2", "crosstab3", "crosstab4", "crosstabn", "connectby", "normal_rand", "query_to_xml", "query_to_xmlschema",
        "query_to_xml_and_xmlschema", "table_to_xml", "table_to_xmlschema", "table_to_xml_and_xmlschema", "cursor_to_xml", "cursor_to_xmlschema",
        "sleep", "benchmark", "load_file", "get_lock", "release_lock", "release_all_locks", "is_free_lock", "is_used_lock", "master_pos_wait",
        "source_pos_wait", "sys_exec", "sys_eval", "load_extension", "readfile", "writefile", "edit", "fts3_tokenizer", "zeroblob", "randomblob"]
    private static let refusedStarts = [
        "pg_sleep", "pg_terminate", "pg_cancel", "pg_rotate", "pg_read_", "pg_ls_", "pg_file_", "pg_advisory", "pg_try_advisory", "pg_logical", "pg_create_",
        "pg_drop_", "pg_copy_", "pg_switch_", "pg_start_", "pg_stop_", "pg_backup_", "pg_wal_", "pg_replication", "pg_export_", "pg_import_", "pg_stat_reset",
        "pg_stat_get_activity", "pg_stat_get_backend", "pg_sync_", "lo_", "dblink", "postgres_fdw", "schema_to_xml", "database_to_xml", "http", "wait_"]
    private static let connectionFunctions: Set<String> = [
        "current_setting", "inet_server_addr", "inet_server_port", "inet_client_addr", "inet_client_port", "user", "current_user", "session_user", "system_user",
        "current_role", "connection_id", "pg_show_all_settings"]
    private static let readingPragmas: Set<String> = [
        "pragma_table_info", "pragma_table_xinfo", "pragma_table_list", "pragma_foreign_key_list", "pragma_index_list", "pragma_index_info", "pragma_index_xinfo"]

    private func checkFunctions(_ tokens: [SQLToken]) throws {
        for (name, open) in zip(tokens, tokens.dropFirst()) where name.isName && open.isSymbol("(") {
            if Self.connectionFunctions.contains(name.lower) { throw Self.aboutTheConnection }
            if Self.refusedFunctions.contains(name.lower) || Self.refusedStarts.contains(where: name.lower.hasPrefix) {
                throw QueryRefusal("The app doesn't run the function \(name.lower), because it does more than read rows.")
            }
        }
    }

    private func checkTable(_ table: QueryShape.Table) throws {
        let name = table.path.last ?? "", schema = table.path.dropLast().last ?? ""
        // They hold examples of values from other tables, other people's queries, or how users sign in.
        let isRefused = switch kind {
        case .postgres:
            ["pg_stats", "pg_stats_ext", "pg_stats_ext_exprs", "pg_statistic", "pg_statistic_ext_data", "pg_authid", "pg_shadow", "pg_user_mapping",
             "pg_user_mappings", "user_mapping_options", "pg_largeobject", "pg_stat_activity", "pg_stat_statements", "pg_stat_ssl", "pg_stat_replication",
             "pg_hba_file_rules", "pg_file_settings", "pg_settings", "pg_subscription", "pg_foreign_server", "foreign_server_options", "pg_user", "pg_roles"].contains(name)
        case .mysql: ["mysql", "performance_schema", "sys"].contains(schema) || (schema == "information_schema" && ["column_statistics", "processlist"].contains(name))
        case .sqlite: name.hasPrefix("sqlite_stat") || (name.hasPrefix("pragma_") && !Self.readingPragmas.contains(name))
        }
        if isRefused { throw QueryRefusal("The app doesn't read \(name), because it can show what it hides elsewhere.") }
    }

    // MARK: Hidden columns

    private func checkHiddenNames(_ tokens: [SQLToken], _ shape: QueryShape) throws {
        for (index, token) in tokens.enumerated() where (token.isName || token.kind == .number) && !shape.places.contains(index) && hidden.hides(token.text) {
            if token.kind == .number, !token.text.contains(where: \.isLetter) { continue }
            let next = index + 1 < tokens.count ? tokens[index + 1] : nil
            // The name of a table or a function, or a label.
            if next?.isSymbol(".") == true || next?.isSymbol("(") == true || (index > 0 && tokens[index - 1].isWord("as")) { continue }
            throw QueryRefusal("The app hides what's in \(token.text). Leave that column out of the query.")
        }
        // A name inside JSON is a text: after an arrow, in square brackets, or in a function for JSON.
        var functions: [Bool] = []
        for (index, token) in tokens.enumerated() {
            let before = index > 0 ? tokens[index - 1] : nil
            if token.isSymbol("(") { functions.append(functions.last == true || (before?.isName == true && before?.lower.contains("json") == true)) }
            if token.isSymbol(")") { _ = functions.popLast() }
            guard token.kind == .text, functions.last == true || before?.isSymbol(">") == true || before?.isSymbol("[") == true else { continue }
            let names = token.text.split { !($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
            if names.count <= 8, let name = names.first(where: { hidden.hides(String($0)) }) {
                throw QueryRefusal("The app hides what's in \(name), inside JSON too. Leave it out of the query.")
            }
        }
    }

    /// These bring back rows of a table, and nothing in them is a column with a hidden name.
    private static let plainSources: Set<String> = [
        "generate_series", "generate_subscripts", "unnest", "json_each", "json_each_text", "jsonb_each", "jsonb_each_text", "json_array_elements",
        "json_array_elements_text", "jsonb_array_elements", "jsonb_array_elements_text", "json_object_keys", "jsonb_object_keys", "json_to_record",
        "jsonb_to_record", "json_to_recordset", "jsonb_to_recordset", "json_table", "json_tree", "string_to_table", "regexp_split_to_table", "regexp_matches",
        "rows", "values", "lateral"]
    private static let systemColumns: Set<String> = ["ctid", "xmin", "xmax", "cmin", "cmax", "tableoid", "oid", "rowid", "_rowid_"]

    /// A table with a hidden column may be read only in ways that keep each column's name, because the values are hidden by name.
    private func checkWholeRows(_ tokens: [SQLToken], _ shape: QueryShape) throws {
        let guarded = shape.tables.filter { hidesSomething($0, shape) }
        guard !guarded.isEmpty else { return }
        let advice = "\(guarded[0].path.last ?? "That table") has columns the app hides."
        if shape.renamesColumns { throw QueryRefusal("\(advice) Don't give its columns new names in a list. Name the ones you need.") }
        for star in shape.stars where !star.isPlain || star.depth > 0 || shape.combines {
            throw QueryRefusal("\(advice) Name the columns you need instead of *.")
        }
        let names = Set(guarded.compactMap { $0.alias ?? $0.path.last })
        var known = Set(outline.tables.flatMap(\.columns).map { $0.name.lowercased() }).union(Self.systemColumns)
        for (index, token) in tokens.enumerated().dropFirst() where token.isName && tokens[index - 1].isWord("as") { known.insert(token.lower) }
        for (index, token) in tokens.enumerated() where token.isName && names.contains(token.lower) && !shape.places.contains(index) {
            guard index + 1 < tokens.count, tokens[index + 1].isSymbol(".") else {
                if index > 0, tokens[index - 1].isSymbol(".") { continue }
                if index + 1 < tokens.count, tokens[index + 1].isSymbol("(") { continue }
                throw QueryRefusal("\(advice) Name the columns you need instead of the whole row \(token.text).")
            }
            // PostgreSQL also takes row.function for function(row).
            if index + 2 < tokens.count, tokens[index + 2].isName, !known.contains(tokens[index + 2].lower) {
                throw QueryRefusal("There's no column \(tokens[index + 2].text) in the list of tables.")
            }
        }
    }

    private func hidesSomething(_ table: QueryShape.Table, _ shape: QueryShape) -> Bool {
        let name = table.path.last ?? "", schema = table.path.dropLast().last
        if table.isFunction { return !Self.plainSources.contains(name) }
        if schema == nil, shape.common.contains(name) { return false }
        let found = outline.tables.filter { $0.name.lowercased() == name && (schema == nil || $0.schema.isEmpty || $0.schema.lowercased() == schema) }
        // One the app doesn't know may hold anything.
        return found.isEmpty || found.contains { $0.columns.contains { hidden.hides($0.name) } }
    }
}

/// Where a query names tables, gives them other names and takes whole rows. Not a parser of SQL: only what the check needs,
/// and where it's unsure it says more rather than less.
struct QueryShape {
    struct Table: Equatable {
        /// In small letters, such as ["public", "orders"].
        var path: [String]
        var alias: String?
        var isFunction = false
    }
    struct Star: Equatable {
        /// How many brackets it's in.
        var depth: Int
        /// It stands alone, as in SELECT *, and nothing is done with the row.
        var isPlain: Bool
    }
    private(set) var tables: [Table] = []
    /// The tokens that name a table or give one another name, so they're not columns.
    private(set) var places: Set<Int> = []
    /// Names given with WITH.
    private(set) var common: Set<String> = []
    private(set) var stars: [Star] = []
    /// A list of new column names after a table, as in users AS u (a, b, c).
    private(set) var renamesColumns = false
    /// UNION and its like, which name every column after the first part.
    private(set) var combines = false

    private let tokens: [SQLToken]

    private struct Frame {
        var isQuery: Bool
        var isInFrom = false
        var wantsTable = false
        /// The bracket that's open now stands where a table would, so another name can follow it.
        var wantsAlias = false
        /// Set when that bracket belongs to a function.
        var function: [String]?
    }

    private static let afterTable: Set<String> = [
        "where", "join", "inner", "left", "right", "full", "cross", "natural", "on", "using", "group", "order", "having", "limit", "offset", "fetch", "for",
        "union", "intersect", "except", "window", "tablesample", "straight_join", "use", "force", "ignore", "partition", "indexed", "not", "with", "lock", "select"]
    private static let afterStar: Set<String> = ["from", "where", "union", "intersect", "except", "limit", "order", "group", "having", "offset", "fetch", "window"]

    init(_ tokens: [SQLToken]) {
        self.tokens = tokens
        findCommon()
        walk()
    }

    private func token(_ index: Int) -> SQLToken? { tokens.indices.contains(index) ? tokens[index] : nil }

    /// name [(columns)] AS [NOT] [MATERIALIZED] ( SELECT …
    private mutating func findCommon() {
        for index in tokens.indices.dropFirst() where tokens[index].isWord("as") {
            var next = index + 1
            if token(next)?.isWord("not") == true { next += 1 }
            if token(next)?.isWord("materialized") == true { next += 1 }
            guard token(next)?.isSymbol("(") == true, token(next + 1)?.isWord("select", "with", "values", "insert", "update", "delete", "merge", "table") == true
                    || token(next + 1)?.isSymbol("(") == true else { continue }
            var name = index - 1
            if tokens[name].isSymbol(")") {
                var depth = 0
                while name >= 0 {
                    if tokens[name].isSymbol(")") { depth += 1 }
                    if tokens[name].isSymbol("(") { depth -= 1 }
                    if depth == 0 { break }
                    name -= 1
                }
                name -= 1
                renamesColumns = true
            }
            guard let found = token(name), found.isName else { continue }
            common.insert(found.lower)
            places.insert(name)
        }
    }

    private mutating func walk() {
        var frames = [Frame(isQuery: true)], index = 0
        while index < tokens.count {
            let token = tokens[index], top = frames.count - 1
            if token.isSymbol("(") {
                let startsQuery = self.token(index + 1)?.isWord("select", "with", "values", "table") == true
                let isJoin = frames[top].wantsTable && !startsQuery
                if frames[top].wantsTable { frames[top].wantsTable = false; frames[top].wantsAlias = true }
                frames.append(Frame(isQuery: startsQuery || isJoin, isInFrom: isJoin, wantsTable: isJoin))
                index += 1
                continue
            }
            if token.isSymbol(")") {
                if frames.count > 1 { frames.removeLast() }
                let top = frames.count - 1
                index += 1
                if frames[top].wantsAlias {
                    frames[top].wantsAlias = false
                    let function = frames[top].function
                    frames[top].function = nil
                    let alias = readAlias(&index, isFunction: function != nil)
                    if let function { tables.append(Table(path: function, alias: alias, isFunction: true)) }
                }
                continue
            }
            if token.isSymbol("*") { noteStar(index, depth: top) }
            if token.isSymbol(","), frames[top].isInFrom { frames[top].wantsTable = true; index += 1; continue }
            if token.kind == .word, frames[top].isQuery, !(index > 0 && tokens[index - 1].isSymbol(".")) {
                switch token.lower {
                case "from" where !(index > 1 && tokens[index - 1].isWord("distinct") && tokens[index - 2].isWord("is", "not")), "join", "straight_join":
                    frames[top].isInFrom = true; frames[top].wantsTable = true
                    index += 1
                    continue
                case "lateral" where frames[top].wantsTable, "only" where frames[top].wantsTable:
                    index += 1
                    continue
                case "union", "intersect", "except", "minus":
                    combines = true
                    frames[top].isInFrom = false; frames[top].wantsTable = false
                case "select", "where", "group", "order", "having", "limit", "offset", "window", "fetch", "for":
                    frames[top].isInFrom = false; frames[top].wantsTable = false
                default: break
                }
            }
            if frames[top].wantsTable, token.isName { readTable(&index, &frames[top]); continue }
            index += 1
        }
    }

    private mutating func readTable(_ index: inout Int, _ frame: inout Frame) {
        var path = [tokens[index].lower]
        places.insert(index)
        index += 1
        while token(index)?.isSymbol(".") == true, let next = token(index + 1), next.isName {
            path.append(next.lower)
            places.insert(index + 1)
            index += 2
        }
        frame.wantsTable = false
        if token(index)?.isSymbol("(") == true {
            frame.wantsAlias = true
            frame.function = path
        } else {
            tables.append(Table(path: path, alias: readAlias(&index, isFunction: false)))
        }
    }

    private mutating func readAlias(_ index: inout Int, isFunction: Bool) -> String? {
        if token(index)?.isWord("as") == true { index += 1 } else {
            guard let next = token(index), next.isName, !next.isWord(in: Self.afterTable) else { return nil }
        }
        guard let name = token(index), name.isName else { return nil }
        places.insert(index)
        index += 1
        if !isFunction, token(index)?.isSymbol("(") == true { renamesColumns = true }
        return name.lower
    }

    /// Tells the star of a row from the one that multiplies, and from count(*).
    private mutating func noteStar(_ index: Int, depth: Int) {
        let before = token(index - 1), after = token(index + 1)
        if before?.isSymbol("(") == true, token(index - 2)?.isName == true, after?.isSymbol(")") == true { return }
        let endsThere = after == nil || after?.isSymbol(",") == true || after?.isSymbol(")") == true || after?.isWord(in: Self.afterStar) == true
        if endsThere || before?.isSymbol(".") == true { stars.append(Star(depth: depth, isPlain: endsThere)) }
    }
}
