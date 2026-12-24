import Foundation

/// Reads a connection string in the forms people have them in. What it says about a string that doesn't work never
/// repeats any part of it.
enum ConnectionText {
    static let forms = "Forms that work: postgresql://user:password@host:5432/name, mysql://user:password@host:3306/name, "
        + "jdbc:postgresql://…, jdbc:mysql://…, host=… dbname=…, or the path of an SQLite file."

    /// `folders` are where a relative SQLite path may start from.
    static func read(_ original: String, folders: [URL] = []) throws -> DatabaseTarget {
        var text = original.trimmingCharacters(in: .whitespacesAndNewlines)
        // Copied with its name and quotes from a settings file.
        if let match = text.firstMatch(of: /^(?:export\s+)?[A-Z][A-Z0-9_]*\s*=\s*/) { text.removeSubrange(match.range) }
        while text.hasSuffix(";") || text.hasSuffix(",") { text.removeLast() }
        for quote in ["\"", "'", "`"] where text.count > 1 && text.hasPrefix(quote) && text.hasSuffix(quote) { text = String(text.dropFirst().dropLast()) }
        guard !text.isEmpty else { throw AssistantError("Paste the connection string first. \(forms)") }
        guard !text.unicodeScalars.contains(where: { $0.value < 32 || $0.value == 127 }) else {
            throw AssistantError("The connection string has to be one line.")
        }
        var isJava = false
        if text.lowercased().hasPrefix("jdbc:") { text.removeFirst(5); isJava = true }

        if let scheme = text.firstMatch(of: /^([A-Za-z][A-Za-z0-9+.\-]*):(?:\/\/)?/) {
            let name = scheme.1.lowercased(), rest = String(text[scheme.range.upperBound...])
            let family = name.split(separator: "+").first.map(String.init) ?? name
            switch family {
            case "postgresql", "postgres", "postgis", "psql", "pgsql", "cockroachdb": return try server(.postgres, rest, isJava: isJava)
            case "mysql", "mysql2", "mariadb": return try server(.mysql, rest, isJava: isJava)
            case "sqlite", "sqlite3", "file": return try file(rest, isWhole: false, folders)
            case "mongodb", "sqlserver", "mssql", "oracle", "oracledb", "redis", "db2", "snowflake", "clickhouse", "cassandra":
                let label = ["mongodb": "MongoDB", "sqlserver": "SQL Server", "mssql": "SQL Server", "oracle": "Oracle", "oracledb": "Oracle",
                             "redis": "Redis", "db2": "Db2", "snowflake": "Snowflake", "clickhouse": "ClickHouse", "cassandra": "Cassandra"][family] ?? ""
                throw AssistantError("The app can't read \(label) yet. It reads PostgreSQL, MySQL, MariaDB and SQLite.")
            case "http", "https": throw AssistantError("That's the address of a web page, not a connection string. \(forms)")
            default: break
            }
        }
        if text.firstMatch(of: /(?:^|\s)(?:host|hostaddr|dbname|service)\s*=/) != nil { return try pairs(text) }
        let lower = text.lowercased()
        if text.hasPrefix("/") || text.hasPrefix("~") || text.hasPrefix("./") || text.hasPrefix("../")
            || [".db", ".db3", ".sqlite", ".sqlite3"].contains(where: lower.hasSuffix) { return try file(text, isWhole: true, folders) }
        throw AssistantError("The app doesn't recognise this connection string. \(forms)")
    }

    // MARK: Servers

    /// The part after the scheme. Passwords often hold signs that should have been encoded, so this looks for the ends
    /// that can only be ends, and doesn't leave it to a strict reader.
    private static func server(_ kind: DatabaseKind, _ rest: String, isJava: Bool) throws -> DatabaseTarget {
        var head = rest, query = ""
        if let mark = head.firstIndex(of: "?") {
            let after = String(head[head.index(after: mark)...]), before = String(head[..<mark])
            let holdsUser = after.lowercased().contains("user=") || after.lowercased().contains("password=")
            if before.contains("@") || !after.contains("@") || holdsUser {
                head = before; query = after
            } else if let at = head.lastIndex(of: "@") {
                // The question mark is in the password.
                let tail = head[at...]
                if let real = tail.firstIndex(of: "?") {
                    query = String(tail[tail.index(after: real)...])
                    head = String(head[..<real])
                }
            }
        }
        var options: [String: String] = [:]
        for pair in query.split(whereSeparator: { $0 == "&" }) {
            let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map { decoded(String($0)) }
            options[parts[0].lowercased()] = parts.count > 1 ? parts[1] : ""
        }
        var user = options["user"] ?? "", password = options["password"]
        if let at = head.lastIndex(of: "@") {
            let parts = head[..<at].split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map { decoded(String($0)) }
            user = parts[0]
            password = parts.count > 1 ? parts[1] : password
            head = String(head[head.index(after: at)...])
        }
        let slash = head.firstIndex(of: "/")
        let place = String(head[..<(slash ?? head.endIndex)])
        let database = decoded(slash.map { String(head[head.index(after: $0)...]) } ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        // Several servers can be named. The first is the one to try.
        let first = place.split(separator: ",").first.map(String.init) ?? ""
        var host = first, port: Int?
        if first.hasPrefix("[") {
            guard let end = first.firstIndex(of: "]") else { throw AssistantError("The server's address starts with [ and has no ].") }
            host = String(first[first.index(after: first.startIndex)..<end])
            let after = first[first.index(after: end)...]
            if after.hasPrefix(":") { port = try number(String(after.dropFirst())) }
        } else if let colon = first.lastIndex(of: ":") {
            host = String(first[..<colon])
            port = try number(String(first[first.index(after: colon)...]))
        }
        host = decoded(host)
        if host.isEmpty { host = options["host"] ?? "localhost" }
        if port == nil, let text = options["port"] { port = try number(text) }
        return try finished(DatabaseTarget(kind: kind, host: host, port: port ?? (kind == .postgres ? 5432 : 3306), database: database, user: user,
                                           password: password), options, isJava: isJava)
    }

    /// host=… dbname=…, with values in quotes where they hold spaces.
    private static func pairs(_ text: String) throws -> DatabaseTarget {
        var options: [String: String] = [:]
        var rest = Substring(text)
        while true {
            rest = rest.drop { $0.isWhitespace }
            guard !rest.isEmpty else { break }
            guard let equals = rest.firstIndex(of: "=") else { throw AssistantError("A part of the connection string has no = sign. \(forms)") }
            let name = rest[..<equals].trimmingCharacters(in: .whitespaces).lowercased()
            rest = rest[rest.index(after: equals)...].drop { $0.isWhitespace }
            var value = "", isQuoted = false
            if rest.first == "'" { isQuoted = true; rest = rest.dropFirst() }
            var isClosed = !isQuoted
            while let sign = rest.first {
                rest = rest.dropFirst()
                if sign == "\\", let next = rest.first { value.append(next); rest = rest.dropFirst(); continue }
                if isQuoted, sign == "'" { isClosed = true; break }
                if !isQuoted, sign.isWhitespace { break }
                value.append(sign)
            }
            guard isClosed else { throw AssistantError("A quote in the connection string isn't closed.") }
            options[name] = value
        }
        guard options["service"] == nil else { throw AssistantError("The app can't look up a service name. Give the host, the database and the user instead.") }
        let port = try options["port"].map(number) ?? 5432
        return try finished(DatabaseTarget(
            kind: .postgres, host: options["host"] ?? options["hostaddr"] ?? "localhost", port: port, database: options["dbname"] ?? "",
            user: options["user"] ?? "", password: options["password"]), options, isJava: false)
    }

    private static func finished(_ target: DatabaseTarget, _ options: [String: String], isJava: Bool) throws -> DatabaseTarget {
        var target = target
        guard !target.host.hasPrefix("/") else {
            throw AssistantError("The app reaches a server by its address, not through a socket file. Use localhost for a server on this Mac.")
        }
        guard target.host.firstMatch(of: /^[A-Za-z0-9._:%\-]+$/) != nil, !target.host.hasPrefix("-") else {
            throw AssistantError("The server's address has signs that don't belong in one. If the password holds @, :, / or ?, write it percent-encoded, such as %40 for @.")
        }
        guard !target.database.isEmpty else { throw AssistantError("The connection string doesn't say which database. Add its name after the server, such as /orders.") }
        // A server on this Mac often takes whoever is signed in to the Mac, as psql does.
        if target.user.isEmpty, target.kind == .postgres, ["localhost", "127.0.0.1", "::1"].contains(target.host) { target.user = NSUserName() }
        if target.password?.isEmpty == true { target.password = nil }
        guard !target.user.isEmpty else { throw AssistantError("The connection string has no user name.") }
        guard !["sslcert", "ssl-cert", "ssl_cert", "sslkey", "ssl-key", "ssl_key"].contains(where: { options[$0] != nil }) else {
            throw AssistantError("This string signs in with a certificate of its own, and the app can't do that yet. Use a user with a password.")
        }
        target.tls = try tls(options, target.kind, isJava: isJava)
        let certificate = options["sslrootcert"] ?? options["ssl-ca"] ?? options["ssl_ca"] ?? options["sslca"]
        target.rootCertificate = certificate.flatMap { $0.isEmpty || $0 == "system" ? nil : ($0 as NSString).expandingTildeInPath }
        if let file = target.rootCertificate, !FileManager.default.isReadableFile(atPath: file) {
            throw AssistantError("The certificate file that the string names isn't there, or can't be read.")
        }
        // As with libpq, a certificate to check against is a wish to check.
        if target.rootCertificate != nil, target.tls == .require || (target.kind == .mysql && target.tls == .prefer) { target.tls = .checkAuthority }
        if certificate == "system", target.tls != .off { target.tls = .checkAll }
        if target.kind == .postgres {
            let path = options["currentschema"] ?? options["schema"] ?? options["search_path"]
                ?? options["options"]?.firstMatch(of: /search_path(?:=|\s+)([A-Za-z0-9_,$]+)/).map { String($0.1) }
            target.searchPath = path.flatMap { $0.firstMatch(of: /^[A-Za-z0-9_$, "]+$/) == nil ? nil : $0 }
        }
        return target
    }

    /// How sure of the server the string wants to be. A value the app doesn't know is refused, because going on without
    /// encryption, or without the check, would be the opposite of what was asked for.
    private static func tls(_ options: [String: String], _ kind: DatabaseKind, isJava: Bool) throws -> DatabaseTarget.TLS {
        /// Nil when the option isn't there.
        func isOn(_ name: String) throws -> Bool? {
            guard let value = options[name]?.lowercased() else { return nil }
            guard let known = switches[value] else { throw unknownValue(of: name) }
            return known
        }
        for name in ["sslmode", "ssl-mode", "ssl_mode"] {
            guard let value = options[name] else { continue }
            guard let mode = modes[plain(value)] else { throw unknownValue(of: name) }
            return mode
        }
        if let value = options["sslaccept"]?.lowercased() {
            guard ["strict", "accept_invalid_certs"].contains(value) else { throw unknownValue(of: "sslaccept") }
            if value == "strict" { return .checkAll }
        }
        for name in ["verifyservercertificate", "ssl-verify-server-cert", "ssl_verify_identity"] { if try isOn(name) == true { return .checkAll } }
        if try isOn("ssl_verify_cert") == true { return .checkAuthority }
        if try isOn("requiressl") == true { return .require }
        for name in ["ssl", "usessl", "tls"] {
            guard let value = options[name] else { continue }
            if value.hasPrefix("{") { return try json(value, kind, name) }
            // PostgreSQL's Java driver checks everything when ssl is on. Others only encrypt.
            if let isOn = switches[value.lowercased()] { return !isOn ? .off : isJava && name == "ssl" && options["sslfactory"] == nil ? .checkAll : .require }
            guard let mode = modes[plain(value)] else { throw unknownValue(of: name) }
            return mode
        }
        return .prefer
    }

    private static let switches = ["": true, "true": true, "1": true, "yes": true, "on": true, "false": false, "0": false, "no": false, "off": false]
    private static let modes: [String: DatabaseTarget.TLS] = [
        "disable": .off, "disabled": .off, "allow": .prefer, "prefer": .prefer, "preferred": .prefer, "require": .require, "required": .require, "no-verify": .require,
        "skip-verify": .require, "trust": .require, "verify-ca": .checkAuthority, "verify-full": .checkAll, "verify-identity": .checkAll]
    private static func plain(_ value: String) -> String { value.lowercased().replacingOccurrences(of: "_", with: "-") }
    private static func unknownValue(of name: String) -> AssistantError {
        AssistantError("The app doesn't know the value of \(name) in this string, so it didn't connect. Use sslmode=require to encrypt, "
                       + "sslmode=verify-full to also check the server, or sslmode=disable for neither.")
    }

    /// The options that Node's drivers take, such as {"rejectUnauthorized":true}. They always encrypt.
    private static func json(_ text: String, _ kind: DatabaseKind, _ name: String) throws -> DatabaseTarget.TLS {
        guard let value = try? JSONSerialization.jsonObject(with: Data(text.utf8)), let settings = value as? [String: Any] else { throw unknownValue(of: name) }
        guard settings["rejectUnauthorized"] as? Bool == true else { return .require }
        // MySQL's driver checks who signed the certificate, and the host only when asked.
        return kind == .mysql && settings["verifyIdentity"] as? Bool != true ? .checkAuthority : .checkAll
    }

    private static func number(_ text: String) throws -> Int {
        guard let port = Int(text), (1...65535).contains(port) else {
            throw AssistantError("The port isn't a number from 1 to 65535. If the password holds @, :, / or ?, write it percent-encoded, such as %40 for @.")
        }
        return port
    }
    /// A sign that isn't part of an encoding stays as it is.
    private static func decoded(_ text: String) -> String { text.removingPercentEncoding ?? text }

    // MARK: Files

    private static func file(_ text: String, isWhole: Bool, _ folders: [URL]) throws -> DatabaseTarget {
        var path = decoded(String(text.prefix { $0 != "?" }))
        // sqlite:////data/a.db is a whole path and sqlite:///a.db a relative one. People write either for both.
        if !isWhole, path.hasPrefix("/") {
            let whole = "/" + path.drop { $0 == "/" }
            path = FileManager.default.fileExists(atPath: whole) ? whole : String(path.drop { $0 == "/" })
        }
        guard path != ":memory:", !path.isEmpty else { throw AssistantError("That's a database in memory, so there's no file to read.") }
        path = (path as NSString).expandingTildeInPath
        let places = path.hasPrefix("/") ? [URL(fileURLWithPath: path)] : folders.map { $0.appendingPathComponent(path) }
        var isFolder: ObjCBool = false
        guard let found = places.first(where: { FileManager.default.fileExists(atPath: $0.path, isDirectory: &isFolder) && !isFolder.boolValue }) else {
            throw AssistantError(path.hasPrefix("/") ? "There's no file at that path." : "There's no such file in the project's folders. Give the whole path, starting with /.")
        }
        return DatabaseTarget(kind: .sqlite, database: found.resolvingSymlinksInPath().standardizedFileURL.path, tls: .off)
    }

    // MARK: SSH

    /// A name from the user's own SSH set-up, or user@host. It becomes an argument of ssh, so it can't look like an option.
    static func sshHost(_ text: String?) throws -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        guard !text.hasPrefix("-"), text.count <= 255, text.firstMatch(of: /^[A-Za-z0-9._@:%\-]+$/) != nil else {
            throw AssistantError("The SSH host has to be one name, such as the one after Host in your SSH settings.")
        }
        return text
    }
}
