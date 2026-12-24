import Foundation

/// Finds which databases a project uses, from the files that say so. Reads no real .env file, and gives back only the names
/// of files, and from examples a host, a port and a name.
enum DatabaseFinder {
    private struct Sign {
        var name: String
        var pattern: Regex<Substring>
    }
    /// Files where a kind of word counts, by their names in small letters.
    private struct Place {
        var files: Regex<Substring>
        var signs: [Sign]
    }

    static let kinds: [String: DatabaseKind] = ["PostgreSQL": .postgres, "MySQL": .mysql, "MariaDB": .mysql, "SQLite": .sqlite]

    nonisolated(unsafe) private static let places: [Place] = [
        Place(files: /package\.json/, signs: [
            Sign(name: "PostgreSQL", pattern: /"(?:pg|pg-promise|postgres|pg-native|@neondatabase\/serverless|@vercel\/postgres|slonik)"\s*:/),
            Sign(name: "MySQL", pattern: /"(?:mysql|mysql2|@planetscale\/database)"\s*:/), Sign(name: "MariaDB", pattern: /"mariadb"\s*:/),
            Sign(name: "SQLite", pattern: /"(?:sqlite3|better-sqlite3|sqlite|@libsql\/client)"\s*:/),
            Sign(name: "SQL Server", pattern: /"(?:mssql|tedious)"\s*:/), Sign(name: "MongoDB", pattern: /"(?:mongodb|mongoose)"\s*:/),
            Sign(name: "Oracle", pattern: /"oracledb"\s*:/)]),
        Place(files: /schema\.prisma|[a-z0-9_\-]+\.prisma/, signs: [
            Sign(name: "PostgreSQL", pattern: /provider\s*=\s*"(?:postgresql|postgres|cockroachdb)"/), Sign(name: "MySQL", pattern: /provider\s*=\s*"mysql"/),
            Sign(name: "SQLite", pattern: /provider\s*=\s*"sqlite"/), Sign(name: "SQL Server", pattern: /provider\s*=\s*"sqlserver"/),
            Sign(name: "MongoDB", pattern: /provider\s*=\s*"mongodb"/)]),
        Place(files: /pom\.xml|build\.gradle(?:\.kts)?|libs\.versions\.toml|(?:application|bootstrap)[a-z0-9_.\-]*\.(?:properties|ya?ml)|persistence\.xml|hibernate\.cfg\.xml/, signs: [
            Sign(name: "PostgreSQL", pattern: /org\.postgresql|jdbc:postgresql|r2dbc:postgresql|PostgreSQL\w*Dialect/),
            Sign(name: "MySQL", pattern: /mysql-connector|com\.mysql|jdbc:mysql|r2dbc:mysql|MySQL\w*Dialect/),
            Sign(name: "MariaDB", pattern: /mariadb-java-client|org\.mariadb|jdbc:mariadb/), Sign(name: "SQLite", pattern: /sqlite-jdbc|jdbc:sqlite/),
            Sign(name: "SQL Server", pattern: /mssql-jdbc|jdbc:sqlserver/), Sign(name: "Oracle", pattern: /ojdbc\d+|jdbc:oracle/),
            Sign(name: "MongoDB", pattern: /data-mongodb|mongodb-driver|mongodb(?:\+srv)?:\/\//)]),
        Place(files: /requirements[a-z0-9_.\-]*\.(?:txt|in)|pyproject\.toml|pipfile|setup\.(?:py|cfg)|poetry\.lock|settings[a-z0-9_]*\.py|(?:base|production|local|dev|config|database|db)\.py|alembic\.ini/, signs: [
            Sign(name: "PostgreSQL", pattern: /psycopg|asyncpg|pg8000|django\.db\.backends\.postgresql|django\.contrib\.gis\.db\.backends\.postgis|postgresql(?:\+\w+)?:\/\//),
            Sign(name: "MySQL", pattern: /mysqlclient|(?i:pymysql)|aiomysql|asyncmy|mysql-connector-python|django\.db\.backends\.mysql|mysql(?:\+\w+)?:\/\//),
            Sign(name: "SQLite", pattern: /django\.db\.backends\.sqlite3|aiosqlite|sqlite(?:\+\w+)?:\/\//), Sign(name: "SQL Server", pattern: /pymssql|mssql-django|mssql\+\w+:\/\//),
            Sign(name: "Oracle", pattern: /cx_Oracle|oracledb|django\.db\.backends\.oracle/), Sign(name: "MongoDB", pattern: /pymongo|mongoengine|\bmotor\b/)]),
        Place(files: /composer\.json|database\.php|doctrine\.ya?ml/, signs: [
            Sign(name: "PostgreSQL", pattern: /ext-(?:pdo_)?pgsql|pdo_pgsql|env\('DB_CONNECTION',\s*'pgsql'\)/),
            Sign(name: "MySQL", pattern: /ext-(?:pdo_mysql|mysqli)|pdo_mysql|env\('DB_CONNECTION',\s*'mysql'\)/),
            Sign(name: "MongoDB", pattern: /mongodb\/(?:mongodb|laravel-mongodb)|ext-mongodb/)]),
        Place(files: /gemfile|gemfile\.lock|database\.yml/, signs: [
            Sign(name: "PostgreSQL", pattern: /gem ['"]pg['"]|adapter:\s*["']?(?:postgresql|postgis)|\n {4}pg \(/),
            Sign(name: "MySQL", pattern: /gem ['"](?:mysql2|trilogy)['"]|adapter:\s*["']?(?:mysql2|trilogy)/),
            Sign(name: "SQLite", pattern: /gem ['"]sqlite3['"]|adapter:\s*["']?sqlite3/), Sign(name: "MongoDB", pattern: /gem ['"]mongoid['"]/)]),
        Place(files: /go\.mod/, signs: [
            Sign(name: "PostgreSQL", pattern: /lib\/pq\b|jackc\/pgx|gorm\.io\/driver\/postgres/), Sign(name: "MySQL", pattern: /go-sql-driver\/mysql|gorm\.io\/driver\/mysql/),
            Sign(name: "SQLite", pattern: /mattn\/go-sqlite3|modernc\.org\/sqlite|gorm\.io\/driver\/sqlite/), Sign(name: "SQL Server", pattern: /go-mssqldb|gorm\.io\/driver\/sqlserver/),
            Sign(name: "MongoDB", pattern: /mongo-driver/)]),
        Place(files: /ormconfig\.(?:json|js|ts|ya?ml)|[a-z0-9_.\-]*data-?source\.(?:ts|js)|knexfile\.(?:js|ts)|drizzle\.config\.(?:ts|js)|mikro-orm\.config\.(?:ts|js)|(?:app|database|db)\.(?:module|config)\.(?:ts|js)|sequelize\.(?:ts|js)/, signs: [
            Sign(name: "PostgreSQL", pattern: /(?:type|client|dialect|provider)["']?\s*:\s*["'](?:postgres|postgresql|pg)["']/),
            Sign(name: "MySQL", pattern: /(?:type|client|dialect|provider)["']?\s*:\s*["']mysql2?["']/), Sign(name: "MariaDB", pattern: /(?:type|client|dialect)["']?\s*:\s*["']mariadb["']/),
            Sign(name: "SQLite", pattern: /(?:type|client|dialect|provider)["']?\s*:\s*["'](?:sqlite3?|better-sqlite3)["']/),
            Sign(name: "SQL Server", pattern: /(?:type|client|dialect)["']?\s*:\s*["']mssql["']/), Sign(name: "MongoDB", pattern: /type["']?\s*:\s*["']mongodb["']/)]),
        Place(files: /(?:docker-)?compose[a-z0-9_.\-]*\.ya?ml/, signs: [
            Sign(name: "PostgreSQL", pattern: /image:\s*["']?[\w.\/\-]*(?:postgres|postgis|timescaledb|pgvector)/), Sign(name: "MySQL", pattern: /image:\s*["']?[\w.\/\-]*mysql/),
            Sign(name: "MariaDB", pattern: /image:\s*["']?[\w.\/\-]*mariadb/), Sign(name: "SQL Server", pattern: /image:\s*["']?[\w.\/\-]*mssql/),
            Sign(name: "MongoDB", pattern: /image:\s*["']?[\w.\/\-]*mongo/)]),
        Place(files: /[a-z0-9_.\-]+\.(?:cs|fs)proj|directory\.packages\.props|appsettings[a-z0-9_.\-]*\.json/, signs: [
            Sign(name: "PostgreSQL", pattern: /Npgsql/), Sign(name: "MySQL", pattern: /MySql\.|MySqlConnector|Pomelo\.EntityFrameworkCore/), Sign(name: "SQLite", pattern: /Microsoft\.Data\.Sqlite|EntityFrameworkCore\.Sqlite/),
            Sign(name: "SQL Server", pattern: /(?:Microsoft|System)\.Data\.SqlClient|EntityFrameworkCore\.SqlServer/), Sign(name: "Oracle", pattern: /Oracle\.ManagedDataAccess|Oracle\.EntityFrameworkCore/),
            Sign(name: "MongoDB", pattern: /MongoDB\.Driver/)]),
        Place(files: /[a-z0-9_.\-]+\.sql/, signs: [
            Sign(name: "PostgreSQL", pattern: /(?i:\bbigserial\b|\bserial\s+primary\b|\btimestamptz\b|\bjsonb\b|language\s+'?plpgsql)/),
            Sign(name: "MySQL", pattern: /(?i:engine\s*=\s*innodb|\bauto_increment\b)/), Sign(name: "SQLite", pattern: /(?i:\bautoincrement\b|\bpragma\s+foreign_keys)/)]),
        Place(files: example, signs: [
            Sign(name: "PostgreSQL", pattern: /(?i:DB_CONNECTION\s*=\s*["']?pgsql|DIALECT\s*=\s*["']?postgres|postgres(?:ql)?(?:\+\w+)?:\/\/)/),
            Sign(name: "MySQL", pattern: /(?i:DB_CONNECTION\s*=\s*["']?mysql|DIALECT\s*=\s*["']?mysql|mysql(?:\+\w+)?:\/\/)/), Sign(name: "MariaDB", pattern: /(?i:DB_CONNECTION\s*=\s*["']?mariadb|mariadb:\/\/)/),
            Sign(name: "SQLite", pattern: /(?i:DB_CONNECTION\s*=\s*["']?sqlite)/), Sign(name: "SQL Server", pattern: /(?i:DB_CONNECTION\s*=\s*["']?sqlsrv|sqlserver:\/\/)/),
            Sign(name: "MongoDB", pattern: /mongodb(?:\+srv)?:\/\//)])
    ]
    /// Files made to be shared, with no real values in them.
    nonisolated(unsafe) private static let example = /\.?env[a-z0-9_\-]*\.(?:example|sample|template|dist)(?:\.[a-z0-9]+)?|(?:example|sample)\.env|\.env-(?:example|sample)/

    /// The most likely first. Runs on this Mac, with no AI.
    static func find(in folders: [URL]) -> [DatabaseGuess] {
        var seen: [String: [String]] = [:], suggestions: [String: String] = [:], looked = 0
        for folder in folders {
            guard let walker = FileManager.default.enumerator(at: folder, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey]) else { continue }
            let root = folder.standardizedFileURL.path
            for case let file as URL in walker {
                let values = try? file.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey])
                if values?.isDirectory == true {
                    if ProjectScanner.skipped.contains(file.lastPathComponent) || walker.level > 7 { walker.skipDescendants() }
                    continue
                }
                looked += 1
                if looked > 60_000 { break }
                let name = file.lastPathComponent.lowercased()
                guard values?.isSymbolicLink != true, (values?.fileSize ?? 0) < 600_000, name != ".env" else { continue }
                let matching = places.filter { name.wholeMatch(of: $0.files) != nil }
                guard !matching.isEmpty, let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
                let path = String(file.standardizedFileURL.path.dropFirst(root.count + 1))
                for sign in matching.flatMap(\.signs) where text.firstMatch(of: sign.pattern) != nil {
                    seen[sign.name, default: []].append(path)
                    if suggestions[sign.name] == nil, name.wholeMatch(of: example) != nil || name.contains("compose") {
                        suggestions[sign.name] = suggestion(for: sign.name, from: text)
                    }
                }
            }
        }
        // MariaDB is read as MySQL. Both names for one database would only confuse.
        if let maria = seen["MariaDB"], let mysql = seen.removeValue(forKey: "MySQL") {
            seen["MariaDB"] = maria + mysql
            suggestions["MariaDB"] = suggestions["MariaDB"] ?? suggestions["MySQL"]
        }
        func weight(_ name: String) -> Int {
            // SQLite is often there only for tests.
            (name == "SQLite" ? 0 : 1000) + min(seen[name]?.count ?? 0, 900)
        }
        return seen.keys.sorted { (weight($0), $1) > (weight($1), $0) }.map { name in
            var files: Set<String> = []
            let places = (seen[name] ?? []).sorted { ($0.components(separatedBy: "/").count, $0) < ($1.components(separatedBy: "/").count, $1) }
                .filter { files.insert($0).inserted }
            return DatabaseGuess(kind: kinds[name], name: name, seenIn: Array(places.prefix(6)), suggestion: suggestions[name])
        }
    }

    /// The host, port and name from an example file. Never a user or a password.
    static func suggestion(for name: String, from text: String) -> String? {
        guard let kind = kinds[name], kind != .sqlite else { return nil }
        let scheme = kind == .postgres ? "postgresql" : "mysql", usual = kind == .postgres ? 5432 : 3306
        func made(_ host: String, _ port: Int, _ database: String) -> String? {
            guard host.wholeMatch(of: /[A-Za-z0-9.\-]{1,100}/) != nil, database.wholeMatch(of: /[A-Za-z0-9_\-]{1,63}/) != nil, SecretFinder.find(in: "\(host) \(database)") == nil else { return nil }
            // A name with no dot is another container's, which this Mac reaches as itself.
            return "\(scheme)://\(host.contains(".") ? host : "localhost"):\(port)/\(database)"
        }
        for match in text.matches(of: /(?i:(?:postgres(?:ql)?|mysql|mariadb)(?:\+\w+)?:\/\/[^\s"'<>]+)/) {
            if let target = try? ConnectionText.read(String(match.output)), target.kind == kind, let result = made(target.host, target.port, target.database) { return result }
        }
        func value(_ names: String...) -> String? {
            for name in names {
                guard let pattern = try? Regex("(?im)^\\s*(?:-\\s*|export\\s+)?\(name)\\s*[:=]\\s*[\"']?([^\\s\"'#]+)", as: (Substring, Substring).self) else { continue }
                if let match = text.firstMatch(of: pattern), !match.output.1.hasPrefix("$") { return String(match.output.1) }
            }
            return nil
        }
        if let database = value("DB_DATABASE", "DB_NAME", "DATABASE_NAME", "PGDATABASE") {
            return made(value("DB_HOST", "DATABASE_HOST", "PGHOST") ?? "localhost", value("DB_PORT", "DATABASE_PORT", "PGPORT").flatMap { Int($0) } ?? usual, database)
        }
        if let database = value("POSTGRES_DB", "MYSQL_DATABASE", "MARIADB_DATABASE") {
            // As it's reached from this Mac, outside the containers.
            let port = text.firstMatch(of: kind == .postgres ? /["']?(\d{2,5}):5432\b/ : /["']?(\d{2,5}):3306\b/).flatMap { Int($0.output.1) }
            return made("localhost", port ?? usual, database)
        }
        return nil
    }
}
