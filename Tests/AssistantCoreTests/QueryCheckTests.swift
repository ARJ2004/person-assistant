@testable import AssistantCore
import XCTest

final class QueryCheckTests: XCTestCase {
    private func outline(_ kind: DatabaseKind) -> DatabaseOutline {
        let schema = kind == .postgres ? "public" : ""
        func table(_ name: String, _ columns: String...) -> DatabaseOutline.Table { .init(schema: schema, name: name, columns: columns.map { .init(name: $0, type: "text") }) }
        return DatabaseOutline(kind: kind, version: "1", tables: [
            table("users", "id", "email", "password_hash", "api_token"), table("orders", "id", "number", "status", "invoice_id"),
            table("invoices", "id", "number", "status", "due_date"), table("audit_log", "id", "old_values", "changed_at")])
    }
    private func clean(_ sql: String, _ kind: DatabaseKind = .postgres, own: [String] = []) throws -> String {
        try QueryCheck(kind: kind, hidden: HiddenColumns(own: own), outline: outline(kind)).clean(sql)
    }
    private func refuses(_ list: [String], _ kind: DatabaseKind = .postgres, line: UInt = #line) {
        for sql in list {
            XCTAssertThrowsError(try clean(sql, kind), "\(kind) let through: \(sql)", line: line) { XCTAssertTrue($0 is QueryRefusal, "\($0)", line: line) }
        }
    }
    private func allows(_ list: [String], _ kind: DatabaseKind = .postgres, line: UInt = #line) {
        for sql in list { XCTAssertNoThrow(try clean(sql, kind), "\(kind) refused: \(sql)", line: line) }
    }

    func testOnlyReadingStarts() {
        for kind in DatabaseKind.allCases {
            refuses(["INSERT INTO orders VALUES (1)", "UPDATE orders SET status = 'x'", "DELETE FROM orders", "DROP TABLE orders", "TRUNCATE orders", "CREATE TABLE x (id int)",
                     "ALTER TABLE orders ADD x int", "BEGIN", "COMMIT", "SET x = 1", "GRANT ALL ON orders TO x", "CALL f()", "REPLACE INTO orders VALUES (1)", "ATTACH DATABASE 'x' AS y",
                     "PRAGMA journal_mode = DELETE", "HANDLER orders OPEN", "LOCK TABLES orders WRITE", "VALUES (1)", "TABLE orders", "(SELECT 1)", "", " ; ", "-- nothing", "\"SELECT\" 1",
                     "MERGE INTO orders USING invoices ON true WHEN MATCHED THEN DELETE"], kind)
            allows(["SELECT 1", "select id from orders where number = 'INV-1'", "SELECT count(*) FROM orders", "SELECT status, count(*) FROM orders GROUP BY status ORDER BY 2 DESC LIMIT 50",
                    "WITH late AS (SELECT id, status FROM orders WHERE status = 'late') SELECT * FROM late", "SELECT replace(status, 'a', 'b') FROM orders", "SELECT id * 2 FROM orders",
                    "SELECT o.*, i.status AS invoice_status FROM orders o JOIN invoices i ON i.id = o.invoice_id WHERE o.id IN (SELECT id FROM orders)",
                    "SELECT * FROM orders UNION ALL SELECT * FROM orders", "SELECT CAST(id AS decimal(10, 2)) FROM orders, invoices"], kind)
        }
        refuses(["COPY orders TO '/tmp/x'", "DO $$ BEGIN END $$", "VACUUM", "LISTEN x", "REFRESH MATERIALIZED VIEW x", "EXECUTE x"])
    }

    func testNothingThatWritesHidesInside() {
        refuses(["WITH gone AS (DELETE FROM orders RETURNING id) SELECT * FROM gone", "WITH x AS (SELECT 1) UPDATE orders SET status = 'a'", "WITH x AS (INSERT INTO orders VALUES (1) RETURNING id) SELECT id FROM x",
                 "WITH x AS (SELECT 1) DELETE FROM orders", "SELECT * INTO copy FROM orders", "SELECT id INTO TEMP copy FROM orders", "SELECT id FROM orders FOR UPDATE", "SELECT id FROM orders FOR NO KEY UPDATE",
                 "SELECT id FROM orders FOR SHARE", "EXPLAIN ANALYZE SELECT 1", "EXPLAIN (ANALYZE, BUFFERS) SELECT 1", "EXPLAIN ANALYSE SELECT 1", "explain (verbose, analyze true) select 1",
                 "EXPLAIN DELETE FROM orders", "EXPLAIN (VERBOSE) UPDATE orders SET id = 1"])
        refuses(["SELECT 1 INTO OUTFILE '/tmp/x'", "SELECT id INTO @a FROM orders", "SELECT id FROM orders LOCK IN SHARE MODE", "SELECT id FROM orders FOR UPDATE", "SELECT @a := 1",
                 "EXPLAIN ANALYZE SELECT 1", "EXPLAIN FOR CONNECTION 5"], .mysql)
        allows(["EXPLAIN SELECT 1", "EXPLAIN (VERBOSE, FORMAT JSON) SELECT id FROM orders", "SHOW server_version", "SHOW TIME ZONE", "SELECT \"update\" FROM orders", "SELECT substring(number FROM 1 FOR 3) FROM orders",
                "SELECT extract(year FROM due_date) FROM invoices", "SELECT id FROM orders WHERE status IS DISTINCT FROM 'x'"])
        allows(["EXPLAIN FORMAT=JSON SELECT id FROM orders", "SHOW TABLES", "SHOW FULL COLUMNS FROM orders", "SHOW CREATE TABLE orders", "SHOW INDEX FROM orders", "SHOW TABLE STATUS"], .mysql)
        allows(["EXPLAIN QUERY PLAN SELECT id FROM orders", "SELECT * FROM pragma_table_info('orders')"], .sqlite)
    }

    func testOneStatement() {
        for kind in DatabaseKind.allCases {
            refuses(["SELECT 1; DELETE FROM orders", "SELECT 1; SELECT 2", "SELECT 1;;DROP TABLE orders", "SELECT 'a'; DELETE FROM orders; --'", "SELECT 'it''s'; DELETE FROM orders",
                     "SELECT 1 /* a */; /* b */ DELETE FROM orders"], kind)
            XCTAssertEqual(try clean("SELECT 1; -- done", kind), "SELECT 1")
            XCTAssertEqual(try clean("SELECT /* a comment; DELETE */ 1 ;\n", kind).filter { $0 != " " }, "SELECT1")
            XCTAssertEqual(try clean("SELECT 'a; -- b /* c' AS words", kind), "SELECT 'a; -- b /* c' AS words")
            XCTAssertEqual(try clean("SELECT 'DELETE FROM orders' AS words", kind), "SELECT 'DELETE FROM orders' AS words")
        }
    }

    func testQuotesAndCommentsThatReadTwoWays() {
        refuses(["SELECT 'a\\'; DELETE FROM orders; --'", "SELECT $$a$$; DELETE FROM orders", "SELECT $x$ $$ $x$; DELETE FROM orders", "SELECT 1 /* /* */ ; DELETE FROM orders */", "SELECT 'open",
                 "SELECT \"open", "SELECT $$open", "SELECT 1 /* open", "SELECT U&\"\\0070assword_hash\" FROM users", "SELECT u&'\\0061'", "SELECT 1\u{0} ", "SELECT `id` FROM orders", "SELECT id FROM orders WHERE id = $1",
                 "SELECT 1 \\g /tmp/x"])
        allows(["SELECT E'a\\'; DELETE FROM orders; --'", "SELECT $$; DELETE FROM orders$$", "SELECT $x$ $$ ; $x$", "SELECT 'a\\b'"])
        refuses(["SELECT 'a\\'; DELETE FROM orders; -- '", "SELECT 'it\\'s'", "SELECT \"a\\\"; DELETE FROM orders; -- \"", "/*!50000 DELETE FROM orders */ SELECT 1", "SELECT /*!50000 1 */", "SELECT /*M! 1 */ 2",
                 "SELECT /*+ SET_VAR(max_execution_time=0) */ 1", "SELECT 1 --1", "SELECT 1 # comment\n; DELETE FROM orders"], .mysql)
        allows(["SELECT `status` FROM `orders` WHERE number = \"INV-1\"", "SELECT 1 # done; DELETE", "SELECT 1 -- done", "SELECT 'a\\\\b'"], .mysql)
        allows(["SELECT [status] FROM [orders]", "SELECT `status` FROM \"orders\""], .sqlite)
        // A carriage return doesn't end a comment for every database, so what follows it is left out of what's run.
        XCTAssertEqual(try clean("SELECT 1 -- a\r DELETE FROM orders"), "SELECT 1")
    }

    func testFunctionsThatDoMoreThanRead() {
        refuses(["pg_sleep(100)", "PG_SLEEP(1)", "pg_catalog.pg_sleep(1)", "\"pg_sleep\"(1)", "pg_sleep /* x */ (1)", "pg_terminate_backend(1)", "pg_cancel_backend(1)", "pg_read_file('/etc/passwd')", "pg_ls_dir('/')",
                 "lo_import('/etc/passwd')", "lo_unlink(1)", "dblink('x', 'DELETE FROM orders')", "dblink_exec('x', 'y')", "set_config('default_transaction_read_only', 'off', false)", "nextval('orders_id_seq')",
                 "setval('orders_id_seq', 1)", "pg_advisory_lock(1)", "pg_notify('a', 'b')", "query_to_xml('select password_hash from users', true, false, '')", "current_setting('config_file')", "inet_server_addr()",
                 "pg_reload_conf()", "pg_logical_emit_message(false, 'a', 'b')", "ts_stat('select 1')", "current_user", "session_user"].map { "SELECT \($0)" } + ["SELECT * FROM dblink('x', 'y') AS t (a int)"])
        refuses(["sleep(5)", "SLEEP (5)", "benchmark(1000000000, md5('a'))", "load_file('/etc/passwd')", "get_lock('a', 10)", "sys_exec('id')", "user()", "current_user()", "@@hostname", "@@global.datadir"].map { "SELECT \($0)" }, .mysql)
        refuses(["SHOW GRANTS", "SHOW PROCESSLIST", "SHOW CREATE USER x", "SHOW VARIABLES", "SHOW MASTER STATUS"], .mysql)
        refuses(["load_extension('x')", "writefile('a', 'b')", "readfile('/etc/passwd')"].map { "SELECT \($0)" } + ["SELECT * FROM pragma_journal_mode('delete')", "SHOW TABLES"], .sqlite)
        refuses(["SHOW ALL", "SHOW config_file", "SHOW hba_file"])
        allows(["SELECT lower(number), length(status), coalesce(status, 'none') FROM orders", "SELECT now()", "SELECT * FROM generate_series(1, 5) AS n", "SELECT json_agg(x) FROM (SELECT id, status FROM orders) x"])
    }

    func testHiddenColumnsByEveryName() {
        for kind in DatabaseKind.allCases {
            refuses(["SELECT password_hash FROM users", "SELECT PASSWORD_HASH AS note FROM users", "SELECT u.password_hash FROM users u", "SELECT id FROM users WHERE password_hash LIKE 'a%'",
                     "SELECT lower(password_hash) FROM users", "SELECT id FROM users ORDER BY api_token", "SELECT max(api_token) FROM users", "SELECT id FROM users JOIN orders USING (api_token)",
                     "SELECT (SELECT api_token FROM users LIMIT 1) AS x", "SELECT CASE WHEN api_token IS NULL THEN 1 END FROM users"], kind)
            allows(["SELECT id, email FROM users", "SELECT * FROM users", "SELECT u.* FROM users u WHERE id = 1", "SELECT count(*) FROM users", "SELECT 1 AS token", "SELECT u.id FROM users u JOIN orders o ON o.id = u.id",
                    "SELECT x.email FROM (SELECT id, email FROM users) x"], kind)
        }
        refuses(["SELECT \"password_hash\" FROM users"])
        refuses(["SELECT `password_hash` FROM users", "SELECT pássword_hash FROM users"], .mysql)
        refuses(["SELECT [password_hash] FROM users"], .sqlite)
        XCTAssertThrowsError(try clean("SELECT note FROM orders", own: ["orders.Note"])) { XCTAssertTrue($0.localizedDescription.contains("hides what's in note"), $0.localizedDescription) }
        XCTAssertNoThrow(try clean("SELECT c.id FROM cards c JOIN tokens ON tokens.id = c.id"), "Tables may have such names")
    }

    func testWholeRowsAndNewNames() {
        refuses(["SELECT u FROM users u", "SELECT users FROM users", "SELECT u::text FROM users u", "SELECT to_json(u) FROM users u", "SELECT row_to_json(u.*) FROM users u", "SELECT u.*::text FROM users u",
                 "SELECT (u).email FROM users u", "SELECT u.row_to_json FROM users u", "SELECT json_agg(users) FROM users", "SELECT array_agg(u) FROM public.users AS u", "SELECT ROW(u.*) FROM users u",
                 "SELECT \"u\" FROM users \"u\"", "SELECT u FROM orders o, users u", "SELECT u FROM orders o JOIN users u ON o.id = u.id, invoices", "SELECT u FROM (orders o JOIN users u ON true)",
                 "SELECT * FROM (SELECT * FROM users) AS x (a, b, c, d)", "SELECT d FROM users AS u (a, b, c, d)", "SELECT d FROM users u (a, b, c, d)", "WITH x (a, b, c, d) AS (SELECT * FROM users) SELECT d FROM x",
                 "WITH x AS (SELECT * FROM users) SELECT * FROM x", "SELECT 1, 'a', 'b', 'c' UNION ALL SELECT * FROM users", "SELECT 1 UNION TABLE users", "SELECT * FROM orders, LATERAL (SELECT users.* FROM users) x",
                 "SELECT trim(leading 'x' FROM u::text) FROM users u", "SELECT * FROM not_in_the_list UNION SELECT 1", "SELECT public.users.row_to_json FROM public.users", "SELECT get_users FROM get_users()",
                 "SELECT count(u.*) FROM users u", "SELECT * FROM pg_stats", "SELECT most_common_vals FROM pg_catalog.pg_stats", "SELECT * FROM pg_authid", "SELECT query FROM pg_stat_activity", "SELECT * FROM information_schema.user_mapping_options"])
        refuses(["SELECT 1, 'a', 'b', 'c' UNION ALL SELECT * FROM users", "SELECT * FROM (SELECT * FROM users) AS x", "SELECT * FROM mysql.user", "SELECT * FROM performance_schema.threads"], .mysql)
        refuses(["SELECT 1, 'a', 'b', 'c' UNION ALL SELECT * FROM users", "SELECT sample FROM sqlite_stat4"], .sqlite)
        allows(["SELECT u.email FROM users u", "SELECT DISTINCT ON (o.id) o.* FROM orders o", "SELECT o FROM orders o", "SELECT * FROM (SELECT * FROM orders) AS x (a, b, c, d)",
                "SELECT table_name, column_name FROM information_schema.columns WHERE column_name = 'password'"])
    }

    func testHiddenNamesInsideJSON() {
        refuses(["SELECT old_values->>'password' FROM audit_log", "SELECT old_values #>> '{user,api_key}' FROM audit_log", "SELECT jsonb_extract_path_text(old_values, 'token') FROM audit_log",
                 "SELECT old_values['password'] FROM audit_log", "SELECT jsonb_path_query(old_values, '$.user.otp') FROM audit_log"])
        refuses(["SELECT JSON_EXTRACT(old_values, '$.password') FROM audit_log", "SELECT old_values->'$.card' FROM audit_log"], .mysql)
        allows(["SELECT old_values->>'status' FROM audit_log WHERE changed_at > '2027-01-01'", "SELECT id FROM orders WHERE status = 'card'"])
    }

    func testAReasonTheAICanUse() {
        for (sql, words) in [("DELETE FROM orders", "Start with SELECT"), ("SELECT 1; SELECT 2", "One statement"), ("SELECT * FROM (SELECT * FROM users) x", "Name the columns you need"),
                             ("SELECT api_token FROM users", "Leave that column out"), ("SELECT pg_sleep(1)", "doesn't run the function pg_sleep"), ("SELECT id FROM orders FOR UPDATE", "can't lock rows")] {
            XCTAssertThrowsError(try clean(sql)) { XCTAssertTrue($0.localizedDescription.contains(words), $0.localizedDescription) }
        }
    }

    // MARK: Names and values

    func testWhichNamesAreHidden() {
        let hidden = HiddenColumns(own: ["Salary", "orders.margin"])
        for name in ["password", "user_password", "passwordHash", "PASSWORD_HASH", "userpassword", "client_secret", "clientsecret", "accessToken", "tokens", "otp", "otp_code", "pin", "PIN", "customerPin", "pan", "pan_number",
                     "card_no", "cardNumber", "cvv", "salt", "hash", "sha256_hash", "aadhaar_no", "aadhar", "account_number", "accountNo", "ifsc_code", "apiKey", "api_key", "privateKey", "x_api_key_2", "salary", "margin", "pässword"] {
            XCTAssertTrue(hidden.hides(name), name)
        }
        for name in ["shipping", "company", "span", "panel", "pinned", "opinion", "hashtag", "discard", "postcard", "status", "secretary_name", "account_notes", "account_type", "id", "salary_band", "expanded_at", ""] {
            XCTAssertFalse(hidden.hides(name), name)
        }
    }

    func testValuesAreTakenOut() {
        let hidden = HiddenColumns()
        let result = ReadResult(columns: [.init(name: "id"), .init(name: "password"), .init(name: "x", origin: "api_token"), .init(name: "note")],
                                rows: [["1", "a", "b", "fine"], ["2", nil, nil, #"{"pin": 1234, "a": 1}"#]], isCut: false)
        let (rows, names) = hidden.masked(result)
        XCTAssertEqual(rows, [["1", "(hidden)", "(hidden)", "fine"], ["2", "(hidden)", "(hidden)", #"{"pin": "(hidden)", "a": 1}"#]])
        XCTAssertEqual(names, ["password", "x", "note"])
        let settings = ReadResult(columns: [.init(name: "name"), .init(name: "value")], rows: [["smtp_password", "x"], ["smtp_host", "y"]], isCut: false)
        XCTAssertEqual(hidden.masked(settings).rows, [["smtp_password", "(hidden)"], ["smtp_host", "y"]])
        // The check found these to be values of something. With the name, a shorter word is enough, and without one nothing is shown.
        let known: Set<String> = ["value"]
        let named = ReadResult(columns: [.init(name: "name"), .init(name: "v", origin: "value")], rows: [["smtp_pass", "x"], ["due_days", "30"]], isCut: false)
        XCTAssertEqual(hidden.masked(named, values: known).rows, [["smtp_pass", "(hidden)"], ["due_days", "30"]])
        let renamed = ReadResult(columns: [.init(name: "n", origin: "name"), .init(name: "value")], rows: [["smtp_password", "x"]], isCut: false)
        XCTAssertEqual(hidden.masked(renamed, values: known).rows, [["smtp_password", "(hidden)"]])
        let alone = ReadResult(columns: [.init(name: "id"), .init(name: "value")], rows: [["1", "x"]], isCut: false)
        XCTAssertEqual(hidden.masked(alone, values: known).rows, [["1", "(hidden)"]])
        XCTAssertEqual(hidden.masked(alone).rows, [["1", "x"]], "A reading of a meter is no secret")
        let keys = ReadResult(columns: [.init(name: "body")], rows: [["-----BEGIN PRIVATE KEY----- abc"]], isCut: false)
        XCTAssertEqual(hidden.masked(keys).rows, [["(hidden)"]])
    }

    func testValuesInsideJSON() {
        let hidden = HiddenColumns()
        for (text, clean) in [
            (#"{"id": 1, "password": "a\"b", "card": {"number": "4111", "x": [1, 2]}, "name": "ok"}"#, #"{"id": 1, "password": "(hidden)", "card": "(hidden)", "name": "ok"}"#),
            (#"{"token": "abc"#, #"{"token": "(hidden)""#), (#""pin"=>"1234", "a"=>"b""#, #""pin"=>"(hidden)", "a"=>"b""#),
            (#"{"body": "{\"password\": \"x\"}"}"#, #"{"body": "{\"password\": \"(hidden)\"}"}"#), (#"[{"otp":null},{"id":2}]"#, #"[{"otp":"(hidden)"},{"id":2}]"#),
            (#"{"name": "smtp_password", "value": "x", "id": 1}"#, #"{"name": "smtp_password", "value": "(hidden)", "id": 1}"#),
            (#"[{"value":"x","key":"stripe_key"},{"key":"days","value":"3"}]"#, #"[{"value":"(hidden)","key":"stripe_key"},{"key":"days","value":"3"}]"#),
            (#"(1,"{""password"": ""x"", ""a"": 1}")"#, #"(1,{"password": "(hidden)", "a": 1}")"#), (#"{"a":"","password":"x"}"#, #"{"a":"","password":"(hidden)"}"#),
            (#"{"{\"password\": \"x\"}"}"#, #"{"{\"password\": \"(hidden)\"}"}"#), (#"{"name": "Asha", "value": "12"}"#, #"{"name": "Asha", "value": "12"}"#),
            (#"He said "password" to me: fine"#, #"He said "password" to me: fine"#), ("plain", "plain"), (#"{"a":""#, #"{"a":""#), (#"""#, #"""#)] {
            XCTAssertEqual(hidden.maskedInside(text), clean)
        }
    }
}
