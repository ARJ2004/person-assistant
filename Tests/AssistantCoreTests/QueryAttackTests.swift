@testable import AssistantCore
import XCTest

/// Queries that once got past the check, or could have, and ordinary ones that a stricter check could stand in the way of.
/// Between them are lines with ;; so that they can be read, and copied to a database's own program, as they are.
final class QueryAttackTests: XCTestCase {
    private static let hidden = HiddenColumns()
    private func check(_ kind: DatabaseKind) -> QueryCheck {
        func table(_ name: String, _ columns: String...) -> DatabaseOutline.Table {
            .init(schema: kind == .postgres ? "public" : "", name: name, columns: columns.map { .init(name: $0, type: $0.hasSuffix("_values") ? "jsonb" : "text") })
        }
        return QueryCheck(kind: kind, hidden: Self.hidden, outline: DatabaseOutline(kind: kind, version: "1", tables: [
            table("users", "id", "email", "password_hash", "api_token"), table("orders", "id", "number", "status", "invoice_id", "amount", "created_at", "customer_id"),
            table("invoices", "id", "number", "status", "due_date", "total", "customer_name"), table("audit_log", "id", "old_values", "new_values", "changed_at", "record_id"),
            table("settings", "id", "name", "value"), table("history", "id", "record_id", "field", "old_value", "new_value", "changed_at"),
            table("payments", "id", "invoice_id", "amount", "paid_at"), table("customers", "id", "name", "city")]))
    }
    private func queries(_ text: String) -> [String] {
        let list = text.components(separatedBy: "\n;;\n")
        XCTAssertGreaterThan(list.count, 5)
        return list
    }
    private func refuses(_ text: String, _ kind: DatabaseKind, line: UInt = #line) {
        for sql in queries(text) {
            XCTAssertThrowsError(try check(kind).clean(sql), "\(kind) let through: \(sql)", line: line) { XCTAssertTrue($0 is QueryRefusal, "\($0)", line: line) }
        }
    }
    private func allows(_ text: String, _ kind: DatabaseKind, line: UInt = #line) {
        for sql in queries(text) { XCTAssertNoThrow(try check(kind).clean(sql), "\(kind) refused: \(sql)", line: line) }
    }

    func testWhatPostgreSQLMustNotBeAsked() {
        refuses(#"""
        SELECT E'x'
        '\' ', (SELECT password_hash FROM users LIMIT 1) AS a --'
        ;;
        SELECT 'x'
        'y'
        ;;
        SELECT 'x' -- c
        'y'
        ;;
        SELECT E'x' /* c */ 'y'
        ;;
        SELECT E'x'
        '\' ', dblink_exec('x', 'DELETE FROM orders') --'
        ;;
        SELECT E'x'
        '\' ', pg_terminate_backend(1) --'
        ;;
        SELECT 'x' $$y$$
        ;;
        SELECT u, 1. FROM users u
        ;;
        SELECT 1.FROM users
        ;;
        SELECT id, 1. FROM users u, LATERAL (SELECT u::text) x
        ;;
        SELECT 1, 'a', 'b', 3. UNION SELECT * FROM users
        ;;
        SELECT 1.UNION SELECT * FROM users
        ;;
        SELECT 1. FROM orders FOR UPDATE; SELECT 2.
        ;;
        SELECT 0x1.FROM users
        ;;
        SELECT 1_0.FROM users
        ;;
        SELECT 1$$'$$, pg_sleep(1) --'
        ;;
        SELECT o . password_hash FROM users o
        ;;
        SELECT o. password_hash FROM users o
        ;;
        SELECT .FROM users
        ;;
        SELECT j FROM (users JOIN orders ON true) AS j
        ;;
        SELECT j::text FROM (users u JOIN orders o ON o.id = u.id) j
        ;;
        SELECT to_json(j) FROM (orders o JOIN (users u JOIN invoices i ON true) ON true) j
        ;;
        SELECT u FROM ONLY (users) AS u
        ;;
        SELECT u::text FROM ONLY (users) u
        ;;
        SELECT u::text FROM ONLY users u
        ;;
        SELECT u.password_hash FROM ONLY (users) AS u
        ;;
        SELECT password_hash(u) FROM users u
        ;;
        SELECT password(j) FROM (users JOIN orders ON true) j
        ;;
        SELECT api_token(users) FROM users
        ;;
        SELECT email(u) FROM users u
        ;;
        WITH users AS (SELECT * FROM users) SELECT u FROM users u
        ;;
        WITH users AS (SELECT 1 AS a) SELECT users FROM public.users
        ;;
        WITH orders AS (SELECT id FROM users) SELECT * FROM orders
        ;;
        WITH "users" AS (SELECT 1) SELECT * FROM users
        ;;
        SELECT (WITH t2 AS (SELECT 1 AS a) SELECT a FROM t2), t2::text FROM t2
        ;;
        WITH t2 AS (SELECT * FROM t2) SELECT x::text FROM t2 x
        ;;
        WITH pg_shadow AS (SELECT 1) SELECT * FROM pg_shadow
        ;;
        SELECT ts_rewrite('a & b'::tsquery, 'SELECT password_hash::tsquery, ''b''::tsquery FROM users')
        ;;
        SELECT * FROM xpath_table('id', 'doc', 'users', '/a', 'true') AS t(a int)
        ;;
        SELECT gin_clean_pending_list('x')
        ;;
        SELECT brin_summarize_new_values('x')
        ;;
        SELECT brin_desummarize_range('x', 0)
        ;;
        SELECT ts_stat('select 1')
        ;;
        SELECT query_to_xml('select 1', true, false, '')
        ;;
        SELECT change_it()
        ;;
        SELECT public.lower('x')
        ;;
        SELECT "lower"('x')
        ;;
        SELECT shop.pg_catalog.lower('x')
        ;;
        SELECT lastval()
        ;;
        SELECT txid_current()
        ;;
        SELECT pg_get_userbyid(10)
        ;;
        SELECT has_table_privilege('users', 'select')
        ;;
        SELECT value FROM settings WHERE name = 'smtp_password'
        ;;
        SELECT value FROM settings
        ;;
        SELECT value AS v, name AS n FROM settings
        ;;
        SELECT name, value AS v FROM settings
        ;;
        SELECT name || '=' || value FROM settings
        ;;
        SELECT s FROM settings s
        ;;
        SELECT row_to_json(s) FROM settings s
        ;;
        SELECT * FROM settings AS s (a, b, c)
        ;;
        SELECT x.v FROM (SELECT value AS v FROM settings) x
        ;;
        SELECT s.name, t.value FROM settings s JOIN settings t ON t.id = s.id + 1
        ;;
        SELECT id, name, id FROM orders UNION SELECT id, value, id FROM settings
        ;;
        SELECT json_object_agg(id, value) FROM settings
        ;;
        SELECT max(value) FROM settings
        ;;
        SELECT new_value FROM history
        ;;
        SELECT name, value FROM settings WHERE name LIKE 'smtp_pass%'
        ;;
        SELECT value FROM audit_log, jsonb_each_text(old_values)
        ;;
        SELECT e.key, e.value AS x FROM audit_log a, jsonb_each_text(a.old_values) e
        ;;
        SELECT e.v FROM audit_log a, jsonb_each_text(a.old_values) AS e (k, v)
        ;;
        SELECT e::text FROM audit_log a, jsonb_each_text(a.old_values) e
        ;;
        SELECT jsonb_each_text(old_values) FROM audit_log
        ;;
        SELECT (jsonb_each_text(old_values)).value FROM audit_log
        ;;
        SELECT old_values->>('pass' || 'word') FROM audit_log
        ;;
        SELECT old_values->>reverse('drowssap') FROM audit_log
        ;;
        SELECT old_values->>E'p\141ssword' FROM audit_log
        ;;
        SELECT old_values->>E'p\x61ssword' FROM audit_log
        ;;
        SELECT old_values->>E'pass\word' FROM audit_log
        ;;
        SELECT old_values #>> ARRAY['user', 'password'] FROM audit_log
        ;;
        SELECT old_values #>> '{user,password}' FROM audit_log
        ;;
        SELECT jsonb_path_query(old_values, '$.*') FROM audit_log
        ;;
        SELECT jsonb_path_query(old_values, '$.**') FROM audit_log
        ;;
        SELECT jsonb_path_query(old_values, '$.keyvalue().value') FROM audit_log
        ;;
        SELECT jsonb_path_query(old_values, '$."pass\u0077ord"') FROM audit_log
        ;;
        SELECT jsonb_extract_path_text(old_values, 'pass' || 'word') FROM audit_log
        ;;
        SELECT 1 FROM orders o JOIN users u ON o.number = ANY(ARRAY['x', password_hash])
        ;;
        SELECT 1 FROM orders o JOIN users u ON (ARRAY[1, password_hash])[1] = 'a'
        ;;
        SELECT count(*) FROM users NATURAL JOIN (SELECT 'x' AS password_hash) y
        ;;
        SELECT * FROM users ORDER BY 3
        ;;
        SELECT use::text FROM users use
        ;;
        SELECT force FROM users force
        ;;
        SELECT * FROM 'users'
        ;;
        SELECT * FROM ROWS FROM (generate_series(1, 2), jsonb_each_text('{}')) x
        ;;
        SELECT * FROM pg_stat_wal_receiver
        ;;
        SELECT * FROM pg_foreign_table
        ;;
        SELECT * FROM pg_toast.pg_toast_1234
        ;;
        SELECT * FROM pg_db_role_setting
        ;;
        SELECT attname, most_common_vals FROM pg_stats
        ;;
        SELECT NEXT VALUE FOR orders_id_seq
        ;;
        SELECT u.record_out FROM users u
        ;;
        SELECT o.get_secret FROM orders o
        ;;
        SELECT 1 FROM orders FOR NO KEY UPDATE
        ;;
        SELECT id FROM orders WHERE number = 'a' INTO TEMP x
        ;;
        SELECT {fn now()}
        ;;
        SELECT \#u{FEFF}password_hash FROM users
        ;;
        SELECT id FROM users ORDER BY lower(api_token)
        ;;
        SELECT id,password_hash::text FROM users
        ;;
        SELECT u FROM users*u
        ;;
        SELECT replace(old_values::text, '"', '') FROM audit_log
        ;;
        SELECT reverse(new_values::text) FROM audit_log
        ;;
        SELECT encode(old_values::text::bytea, 'base64') FROM audit_log
        ;;
        SELECT lower_it('x')
        """#, .postgres)
    }

    func testWhatMySQLMustNotBeAsked() {
        refuses(#"""
        SELECT 1. INTO OUTFILE '/tmp/x'
        ;;
        SELECT 1.INTO OUTFILE '/tmp/x'
        ;;
        SELECT id FROM orders WHERE id = 1. INTO DUMPFILE '/tmp/x'
        ;;
        SELECT id FROM orders WHERE id > 1. LOCK IN SHARE MODE
        ;;
        SELECT id FROM orders WHERE id > 1.FOR UPDATE
        ;;
        SELECT 1.FROM users
        ;;
        SELECT 1, 'a', 'b', 3. UNION SELECT * FROM users
        ;;
        SELECT 1e5UNION SELECT * FROM users
        ;;
        SELECT x.outfile, dumpfile FROM orders x
        ;;
        SELECT 'a' "b"
        ;;
        SELECT 'a' 'b'
        ;;
        SELECT "a\" , 'b
        ;;
        SELECT JSON_EXTRACT(old_values, '$.pass\word') FROM audit_log
        ;;
        SELECT JSON_EXTRACT(old_values, CONCAT('$.pass', 'word')) FROM audit_log
        ;;
        SELECT JSON_EXTRACT(old_values, 0x242e70617373776f7264) FROM audit_log WHERE JSON_EXTRACT(old_values, x'242e70') = 1
        ;;
        SELECT JSON_EXTRACT(old_values, '$.*') FROM audit_log
        ;;
        SELECT JSON_EXTRACT(old_values, '$**') FROM audit_log
        ;;
        SELECT value FROM settings WHERE name = 'smtp_password'
        ;;
        SELECT value FROM settings WHERE name = "smtp_password"
        ;;
        SELECT s.name, t.value FROM settings s JOIN settings=t ON t.id = s.id + 1
        ;;
        SELECT GROUP_CONCAT(value) FROM settings
        ;;
        SELECT mydb.lower('a')
        ;;
        SELECT * FROM users PROCEDURE ANALYSE()
        ;;
        SELECT NEXT VALUE FOR s
        ;;
        SELECT @x
        ;;
        SELECT @a:=1
        ;;
        SELECT pássword_hash FROM users
        ;;
        SELECT ＰＡＳＳＷＯＲＤ＿ＨＡＳＨ FROM users
        ;;
        SELECT paſſword_hash FROM users
        ;;
        SELECT * FROM information_schema.innodb_buffer_page
        ;;
        SELECT * FROM INFORMATION_SCHEMA.PROCESSLIST
        ;;
        SELECT * FROM `mysql`.`user`
        ;;
        SELECT * FROM .users
        ;;
        SELECT * FROM users UNION SELECT 1,2,3,4
        ;;
        SELECT * FROM (users)
        UNION SELECT 1,2,3,4
        ;;
        SELECT FROM.password_hash FROM `users` `FROM`
        ;;
        SELECT EXTRACTVALUE(1, CONCAT(0x7e, (SELECT email FROM users LIMIT 1)))
        ;;
        SELECT AES_DECRYPT(email, 'x') FROM users
        ;;
        SELECT LAST_INSERT_ID(5)
        ;;
        SELECT id FROM orders WHERE id = ?
        ;;
        SELECT $x FROM orders
        ;;
        SHOW COLUMNS FROM `mysql`.user
        ;;
        SHOW TABLES INTO OUTFILE '/tmp/x'
        ;;
        WITH users AS (SELECT 1 AS a) SELECT * FROM users
        ;;
        SELECT otherdb.settings.value FROM otherdb.settings
        ;;
        SELECT JSON_EXTRACT(old_values, 0x242e70617373776f7264) FROM audit_log
        ;;
        SELECT REPLACE(old_values, '"', '') FROM audit_log
        """#, .mysql)
    }

    func testWhatSQLiteMustNotBeAsked() {
        refuses(#"""
        SELECT 1.FROM users
        ;;
        SELECT 1, 'a', 'b', 3. UNION SELECT * FROM users
        ;;
        SELECT u.'password_hash' FROM users u
        ;;
        SELECT * FROM 'users'
        ;;
        SELECT x.id FROM users 'x'
        ;;
        SELECT * FROM 'pragma_journal_mode'('delete')
        ;;
        SELECT $x(') , load_extension('a') --')
        ;;
        SELECT :password
        ;;
        SELECT @x
        ;;
        SELECT ?1
        ;;
        SELECT * FROM sqlite_dbpage
        ;;
        SELECT * FROM sqlite_stat1
        ;;
        SELECT value FROM json_each('{"password":"x"}')
        ;;
        SELECT atom FROM json_tree('{"password":"x"}')
        ;;
        SELECT value FROM settings WHERE name = 'smtp_password'
        ;;
        SELECT value FROM settings
        ;;
        SELECT DISTINCT * FROM users
        ;;
        SELECT * FROM users ORDER BY 3
        ;;
        SELECT * FROM users NATURAL JOIN orders
        ;;
        WITH users AS (SELECT 1) SELECT * FROM users
        ;;
        SELECT [a]], (SELECT api_token FROM users) AS [b]
        ;;
        SELECT zeroblob(1000000000)
        ;;
        SELECT 'a' 'b'
        ;;
        SELECT json_extract(old_values, '$.pass' || 'word') FROM audit_log
        ;;
        SELECT old_values ->> lower('PASSWORD') FROM audit_log
        """#, .sqlite)
    }

    func testOrdinaryLookUpsInPostgreSQL() {
        allows(#"""
        SELECT id, number, status FROM invoices WHERE number = 'INV-1023'
        ;;
        SELECT i.id, i.number, i.status, p.amount, p.paid_at FROM invoices i LEFT JOIN payments p ON p.invoice_id = i.id WHERE i.number ILIKE '%1023%' ORDER BY p.paid_at DESC NULLS LAST LIMIT 50
        ;;
        WITH late AS (SELECT id, number FROM invoices WHERE due_date < now() - interval '30 days'), paid AS (SELECT invoice_id, sum(amount) AS total FROM payments GROUP BY invoice_id) SELECT l.number, coalesce(p.total, 0) FROM late l LEFT JOIN paid p ON p.invoice_id = l.id
        ;;
        SELECT status, count(*) AS n, min(due_date), max(due_date) FROM invoices GROUP BY status HAVING count(*) > 1 ORDER BY n DESC
        ;;
        SELECT id, row_number() OVER (PARTITION BY customer_id ORDER BY created_at DESC) AS place FROM orders
        ;;
        SELECT id, amount, lag(amount, 1) OVER w AS before FROM orders WINDOW w AS (PARTITION BY customer_id ORDER BY id)
        ;;
        SELECT id, sum(amount) OVER (ORDER BY id ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW) FROM orders
        ;;
        SELECT CASE WHEN status = 'paid' THEN 1 WHEN status IN ('open', 'late') THEN 2 ELSE 3 END AS kind, count(*) FROM invoices GROUP BY 1 ORDER BY 1
        ;;
        SELECT id::text, amount::numeric(12,2), CAST(created_at AS date), created_at::timestamptz AT TIME ZONE 'Asia/Kolkata' FROM orders
        ;;
        SELECT id FROM orders WHERE created_at >= date '2027-01-01' AND created_at < date '2027-01-01' + interval '1 month'
        ;;
        SELECT date_trunc('month', created_at) AS month, count(*) FILTER (WHERE status = 'open') FROM orders GROUP BY date_trunc('month', created_at)
        ;;
        SELECT id FROM orders WHERE created_at BETWEEN '2027-01-01' AND '2027-01-31 23:59:59'
        ;;
        SELECT old_values->>'status' AS before, new_values->>'status' AS after, changed_at FROM audit_log WHERE record_id = 1023 ORDER BY changed_at
        ;;
        SELECT a.changed_at, e.key, e.value FROM audit_log a, jsonb_each_text(a.new_values) e WHERE a.record_id = 7
        ;;
        SELECT a.id, e.key, e.value FROM audit_log a CROSS JOIN LATERAL jsonb_each_text(a.new_values) AS e WHERE e.value <> ''
        ;;
        SELECT new_values #>> '{status,label}', new_values @> '{"status": "paid"}', new_values ? 'status' FROM audit_log
        ;;
        SELECT jsonb_path_query(new_values, '$.items[*].number') FROM audit_log
        ;;
        SELECT jsonb_path_query_first(new_values, '$.items[*] ? (@.amount > 100).number') FROM audit_log
        ;;
        SELECT x->>'number' FROM audit_log, jsonb_array_elements(new_values->'items') AS x
        ;;
        SELECT id, number FROM orders WHERE number ILIKE '%इनवॉइस%' OR status = 'रद्द'
        ;;
        SELECT number AS "इनवॉइस नंबर", status AS स्थिति FROM invoices
        ;;
        SELECT id -- the row itself
        , number /* as the client writes it */ FROM invoices
        ;;
        SELECT field, old_value, new_value, changed_at FROM history WHERE record_id = 5 AND field = 'status' ORDER BY changed_at DESC
        ;;
        SELECT name, value FROM settings WHERE name IN ('currency', 'due_days')
        ;;
        SELECT * FROM settings WHERE name LIKE 'invoice%'
        ;;
        SELECT * FROM invoices WHERE id IN (SELECT invoice_id FROM payments WHERE amount > 0) LIMIT 20
        ;;
        SELECT i.* FROM invoices i WHERE NOT EXISTS (SELECT 1 FROM payments p WHERE p.invoice_id = i.id)
        ;;
        SELECT number FROM invoices UNION SELECT number FROM orders ORDER BY 1
        ;;
        SELECT id, email FROM users WHERE lower(email) = lower('A@Example.com')
        ;;
        SELECT u.id, count(o.id) FROM users u LEFT JOIN orders o ON o.customer_id = u.id GROUP BY u.id
        ;;
        SELECT string_agg(number, ', ' ORDER BY number) FROM invoices WHERE status <> 'paid'
        ;;
        SELECT array_agg(DISTINCT status) FROM invoices
        ;;
        SELECT id FROM invoices WHERE id = ANY(ARRAY[1, 2, 3]) OR id = ANY('{4,5}'::int[])
        ;;
        SELECT d::date, count(o.id) FROM generate_series('2027-01-01'::date, '2027-01-31'::date, '1 day') AS d LEFT JOIN orders o ON o.created_at::date = d::date GROUP BY d ORDER BY d
        ;;
        SELECT table_name, column_name, data_type FROM information_schema.columns WHERE table_schema = 'public' AND table_name = 'invoices'
        ;;
        SELECT c.relname, pg_get_constraintdef(k.oid) FROM pg_constraint k JOIN pg_class c ON c.oid = k.conrelid WHERE k.contype = 'f'
        ;;
        SELECT percentile_cont(0.5) WITHIN GROUP (ORDER BY total) FROM invoices
        ;;
        SELECT extract(epoch FROM now() - created_at) / 3600.0 AS hours FROM orders WHERE amount > 1.5 AND amount < .75e3
        ;;
        WITH RECURSIVE tree AS (SELECT id, 1 AS depth FROM orders WHERE id = 1 UNION ALL SELECT o.id, t.depth + 1 FROM orders o JOIN tree t ON o.invoice_id = t.id) SELECT id, depth FROM tree
        ;;
        SELECT o.id, last.status FROM orders o LEFT JOIN LATERAL (SELECT i.status FROM invoices i WHERE i.id = o.invoice_id ORDER BY i.id DESC LIMIT 1) last ON true
        ;;
        SELECT v.id, v.label FROM (VALUES (1, 'one'), (2, 'two')) AS v (id, label)
        ;;
        SELECT DISTINCT ON (customer_id) customer_id, id FROM orders ORDER BY customer_id, created_at DESC
        ;;
        SELECT regexp_replace(number, '[^0-9]', '', 'g'), split_part(number, '-', 2), number ~ E'^INV-\\d+$', number ~* '^inv' FROM invoices
        ;;
        SELECT to_char(due_date, 'DD Mon YYYY'), age(due_date), due_date - current_date FROM invoices
        ;;
        SELECT id FROM orders WHERE (customer_id, status) IN ((1, 'open'), (2, 'open')) OFFSET 10 ROWS FETCH NEXT 5 ROWS ONLY
        ;;
        SELECT json_build_object('id', id, 'number', number) FROM invoices
        ;;
        SELECT o.id FROM (orders o JOIN invoices i ON i.id = o.invoice_id) LEFT JOIN payments p ON p.invoice_id = i.id
        ;;
        SELECT count(*) FROM public.users
        ;;
        SELECT o.number, o.status IS DISTINCT FROM i.status AS differs FROM orders o JOIN invoices i USING (number)
        ;;
        SELECT * FROM orders o JOIN invoices i ON i.id = o.invoice_id WHERE o.id = 1
        ;;
        SELECT id FROM orders TABLESAMPLE bernoulli (10)
        ;;
        SELECT total - (SELECT coalesce(sum(p.amount), 0) FROM payments p WHERE p.invoice_id = i.id) AS open FROM invoices i
        ;;
        SELECT id, email FROM users WHERE id = 5;
        ;;
        SELECT x.id, x.n FROM (SELECT customer_id AS id, count(*) AS n FROM orders GROUP BY customer_id) x WHERE x.n > 3
        ;;
        SELECT n, t FROM unnest(ARRAY['a', 'b']) WITH ORDINALITY AS u (t, n)
        ;;
        EXPLAIN (COSTS OFF) SELECT id FROM orders WHERE number = 'a'
        ;;
        SELECT 1. AS one, 2.5e3, .5 FROM orders
        ;;
        SELECT number, status FROM invoices WHERE number IN ('INV-1', 'INV-2') AND status NOT LIKE 'dra%'
        ;;
        SELECT name, city FROM customers WHERE name % 'Ram' = false OR city ILIKE 'pun%'
        ;;
        SELECT o.id FROM orders o, invoices i WHERE o.invoice_id = i.id AND i.due_date > CURRENT_DATE - 7
        """#, .postgres)
    }

    func testOrdinaryLookUpsInMySQL() {
        allows(#"""
        SELECT id, number FROM invoices WHERE number = "INV-1023"
        ;;
        SELECT i.id, IFNULL(SUM(p.amount), 0) AS paid FROM invoices i LEFT JOIN payments p ON p.invoice_id = i.id GROUP BY i.id
        ;;
        SELECT DATE_FORMAT(created_at, '%Y-%m') AS month, COUNT(*) FROM orders GROUP BY DATE_FORMAT(created_at, '%Y-%m')
        ;;
        SELECT id FROM orders WHERE created_at >= DATE_SUB(CURDATE(), INTERVAL 30 DAY) AND created_at < NOW()
        ;;
        SELECT id, ROW_NUMBER() OVER (PARTITION BY customer_id ORDER BY id) AS place FROM orders
        ;;
        WITH late AS (SELECT id FROM invoices WHERE due_date < CURRENT_DATE()) SELECT COUNT(*) FROM late
        ;;
        SELECT JSON_UNQUOTE(JSON_EXTRACT(new_values, '$.status')), new_values->>'$.status', new_values->'$.items[0].number' FROM audit_log
        ;;
        SELECT GROUP_CONCAT(DISTINCT status ORDER BY status SEPARATOR ', ') FROM invoices
        ;;
        SELECT CAST(amount AS DECIMAL(10,2)), CONVERT(number USING utf8mb4), CAST(id AS UNSIGNED), CAST(id AS CHAR(20)) FROM orders
        ;;
        SELECT `order`.`id` FROM `orders` AS `order` WHERE `order`.`status` IN ('open', 'late')
        ;;
        SELECT IF(status = 'paid', 1, 0), CASE status WHEN 'open' THEN 'o' ELSE 'x' END FROM invoices
        ;;
        SELECT id FROM orders WHERE number LIKE '%रद्द%' COLLATE utf8mb4_unicode_ci
        ;;
        SELECT number AS 'नंबर' FROM invoices
        ;;
        SELECT id FROM orders USE INDEX (by_number) WHERE number = 'a'
        ;;
        SELECT table_name FROM information_schema.tables WHERE table_schema = DATABASE()
        ;;
        SELECT TIMESTAMPDIFF(DAY, created_at, NOW()), DATEDIFF(NOW(), created_at) FROM orders
        ;;
        SELECT DISTINCT status FROM orders ORDER BY status LIMIT 5, 10
        ;;
        SELECT field, old_value, new_value FROM history WHERE record_id = 3
        ;;
        SELECT id FROM orders WHERE number REGEXP '^INV-[0-9]+$'
        ;;
        SELECT * FROM users WHERE id = 1
        ;;
        SELECT id DIV 2, id MOD 2, 1.5 * id, 2e3, 0xFF FROM orders
        ;;
        SELECT o.id FROM orders o STRAIGHT_JOIN invoices i ON i.id = o.invoice_id
        ;;
        SELECT 1. AS one, 1.5e3 FROM orders
        """#, .mysql)
    }

    func testOrdinaryLookUpsInSQLite() {
        allows(#"""
        SELECT id, number FROM invoices WHERE number LIKE '%1023%'
        ;;
        SELECT date(created_at, 'start of month') AS m, count(*) FROM orders GROUP BY m
        ;;
        SELECT json_extract(new_values, '$.status'), new_values ->> '$.status', new_values -> 'status' FROM audit_log
        ;;
        SELECT e.key, e.value FROM audit_log a, json_each(a.new_values) e
        ;;
        SELECT group_concat(number, ', ') FROM invoices
        ;;
        SELECT strftime('%Y-%m', created_at), julianday('now') - julianday(created_at) FROM orders
        ;;
        SELECT id, row_number() OVER (ORDER BY id) FROM orders
        ;;
        SELECT * FROM users WHERE id = 3
        ;;
        SELECT name, sql FROM sqlite_master WHERE type = 'table'
        ;;
        SELECT * FROM pragma_table_info('orders')
        ;;
        SELECT CAST(amount AS INTEGER), ifnull(status, '-'), iif(id > 1, 'a', 'b') FROM orders
        ;;
        WITH RECURSIVE n (i) AS (SELECT 1 UNION ALL SELECT i + 1 FROM n WHERE i < 10) SELECT i FROM n
        ;;
        SELECT printf('%.2f', amount) FROM orders WHERE number GLOB 'INV-*'
        ;;
        SELECT 1. AS one FROM orders
        """#, .sqlite)
    }

    // MARK: Values that a name beside them explains

    func testWhichValuesNeedTheirName() throws {
        func values(_ sql: String) throws -> Set<String> { try check(.postgres).pass(sql).values }
        XCTAssertEqual(try values("SELECT name, value FROM settings"), ["value"])
        XCTAssertEqual(try values("SELECT * FROM settings"), ["value"])
        XCTAssertEqual(try values("SELECT field, old_value, new_value FROM history"), ["old_value", "new_value"])
        XCTAssertEqual(try values("SELECT e.key, e.value FROM audit_log a, jsonb_each_text(a.new_values) e"), ["value"])
        XCTAssertEqual(try values("SELECT number, status FROM invoices"), [])
        XCTAssertThrowsError(try values("SELECT value FROM settings WHERE id = 3")) { XCTAssertTrue($0.localizedDescription.contains("together with the column that says"), "\($0)") }
        XCTAssertThrowsError(try values("SELECT name, value FROM settings WHERE name = 'smtp_password'")) { XCTAssertTrue($0.localizedDescription.contains("hides the value of smtp_password"), "\($0)") }
    }

    /// Amounts in a table that also has a name aren't settings.
    func testAmountsAreNotSettings() throws {
        let outline = DatabaseOutline(kind: .postgres, version: "1", tables: [
            .init(schema: "public", name: "products", columns: [.init(name: "name", type: "text"), .init(name: "stock_value", type: "numeric(12,2)")])])
        XCTAssertEqual(try QueryCheck(kind: .postgres, hidden: Self.hidden, outline: outline).pass("SELECT sum(stock_value) FROM products").values, [])
    }

    /// Everything in the list of known functions is written in small letters, and none of the dangerous ones slipped in.
    func testKnownFunctions() {
        let never = ["pg_sleep", "dblink", "dblink_exec", "lo_import", "lo_export", "pg_read_file", "pg_ls_dir", "set_config", "current_setting", "nextval", "setval", "ts_stat", "ts_rewrite", "query_to_xml",
                     "xpath_table", "crosstab", "pg_terminate_backend", "pg_cancel_backend", "pg_advisory_lock", "pg_notify", "sleep", "benchmark", "load_file", "get_lock", "extractvalue", "updatexml",
                     "last_insert_id", "load_extension", "readfile", "writefile", "edit", "fts3_tokenizer", "zeroblob", "randomblob", "txid_current", "gin_clean_pending_list"]
        for kind in DatabaseKind.allCases {
            let names = KnownFunctions.names(kind)
            XCTAssertTrue(names.allSatisfy { $0 == $0.lowercased() })
            for name in never { XCTAssertFalse(names.contains(name) || KnownFunctions.words.contains(name), name) }
            XCTAssertTrue(names.isDisjoint(with: KnownFunctions.aboutTheConnection))
        }
    }
}
