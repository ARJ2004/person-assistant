@testable import AssistantCore
import XCTest

final class DatabaseFinderTests: XCTestCase {
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("finder-\(newID())", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    private func find(_ files: [String: String]) throws -> [DatabaseGuess] {
        try? FileManager.default.removeItem(at: folder)
        for (path, text) in files {
            let file = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        return DatabaseFinder.find(in: [folder])
    }

    func testEachKindOfProject() throws {
        for (path, text, name) in [
            ("package.json", #"{"dependencies": {"pg": "^8.0"}}"#, "PostgreSQL"), ("api/package.json", #"{"dependencies": {"mysql2": "^3"}}"#, "MySQL"),
            ("package.json", #"{"dependencies": {"mongoose": "8"}}"#, "MongoDB"), ("package.json", #"{"dependencies": {"mssql": "8"}}"#, "SQL Server"),
            ("prisma/schema.prisma", "datasource db {\n  provider = \"postgresql\"\n}", "PostgreSQL"), ("pom.xml", "<groupId>org.postgresql</groupId>", "PostgreSQL"),
            ("build.gradle", "runtimeOnly 'com.mysql:mysql-connector-j'", "MySQL"), ("src/main/resources/application-prod.yml", "url: jdbc:mariadb://x/y", "MariaDB"),
            ("src/main/resources/application.properties", "spring.datasource.url=jdbc:postgresql://localhost/x", "PostgreSQL"), ("requirements.txt", "Django==5\npsycopg2-binary==2.9", "PostgreSQL"),
            ("pyproject.toml", "asyncpg = \"^0.29\"", "PostgreSQL"), ("shop/settings.py", "'ENGINE': 'django.db.backends.mysql'", "MySQL"), ("composer.json", #"{"require": {"ext-pdo_pgsql": "*"}}"#, "PostgreSQL"),
            ("Gemfile", "gem 'pg', '~> 1.5'", "PostgreSQL"), ("config/database.yml", "default:\n  adapter: mysql2", "MySQL"), ("go.mod", "require github.com/jackc/pgx/v5 v5.6.0", "PostgreSQL"),
            ("src/data-source.ts", "new DataSource({ type: 'postgres' })", "PostgreSQL"), ("ormconfig.json", #"{"type": "mysql"}"#, "MySQL"), ("docker-compose.yml", "services:\n  db:\n    image: postgres:16", "PostgreSQL"),
            ("Api/Api.csproj", "<PackageReference Include=\"Npgsql\" />", "PostgreSQL"), ("Api/Api.csproj", "<PackageReference Include=\"Microsoft.Data.SqlClient\" />", "SQL Server"),
            ("db/migrations/001.sql", "CREATE TABLE a (id bigserial PRIMARY KEY, body jsonb)", "PostgreSQL"), (".env.example", "DB_CONNECTION=sqlite", "SQLite"), ("pom.xml", "<artifactId>ojdbc11</artifactId>", "Oracle")] {
            let guesses = try find([path: text])
            XCTAssertEqual(guesses.map(\.name), [name], path + " " + text)
            XCTAssertEqual(guesses.first?.seenIn, [path])
            XCTAssertEqual(guesses.first?.isSupported, ["PostgreSQL", "MySQL", "MariaDB", "SQLite"].contains(name))
        }
        XCTAssertEqual(try find(["README.md": "We use postgres", "src/a.ts": "import pg from 'pg'"]), [])
    }

    func testTheMostLikelyComesFirst() throws {
        let guesses = try find(["package.json": #"{"dependencies": {"pg": "8"}, "devDependencies": {"sqlite3": "5"}}"#, "db/schema.sql": "body jsonb", "test/package.json": #"{"dependencies": {"sqlite3": "5"}}"#,
                                "old/test.sql": "id integer primary key autoincrement"])
        XCTAssertEqual(guesses.map(\.name), ["PostgreSQL", "SQLite"], "SQLite is often there only for tests")
        XCTAssertEqual(guesses[0].seenIn, ["package.json", "db/schema.sql"])
        XCTAssertEqual(try find(["docker-compose.yml": "image: mariadb:11", "package.json": #"{"dependencies": {"mysql2": "3"}}"#]).map(\.name), ["MariaDB"])
    }

    func testRealSettingsAreNeverRead() throws {
        XCTAssertEqual(try find([".env": "DATABASE_URL=postgresql://u:SECRET@h/d", ".env.local": "DATABASE_URL=postgresql://u:SECRET@h/d", ".env.production": "DB_CONNECTION=pgsql", "node_modules/x/package.json": #"{"dependencies": {"pg": "8"}}"#]), [])
    }

    func testASuggestionHasNoSecret() throws {
        func suggestion(_ files: [String: String]) throws -> String? { try find(files).first?.suggestion }
        XCTAssertEqual(try suggestion([".env.example": "DATABASE_URL=postgresql://shop:hunter2hunter2@db.example.com:6543/shop?schema=public"]), "postgresql://db.example.com:6543/shop")
        XCTAssertEqual(try suggestion([".env.example": "DB_CONNECTION=mysql\nDB_HOST=127.0.0.1\nDB_PORT=3307\nDB_DATABASE=shop\nDB_PASSWORD=hunter2hunter2"]), "mysql://127.0.0.1:3307/shop")
        XCTAssertEqual(try suggestion(["docker-compose.yml": "services:\n  db:\n    image: postgres:16\n    environment:\n      POSTGRES_DB: shop\n      POSTGRES_PASSWORD: hunter2hunter2\n    ports:\n      - \"5433:5432\""]), "postgresql://localhost:5433/shop")
        XCTAssertNil(try suggestion([".env.example": "DATABASE_URL=postgresql://\nDB_NAME=${NAME}"]))
        let all = try find([".env.example": "DATABASE_URL=postgresql://shop:hunter2hunter2@db/shop", "docker-compose.yml": "image: postgres\nPOSTGRES_PASSWORD: hunter2hunter2"])
        XCTAssertFalse(try JSON.encode(all).contains("hunter2"))
        XCTAssertEqual(all.first?.suggestion, "postgresql://localhost:5432/shop", "Another container's name means this Mac")
    }
}
