@testable import AssistantCore
import XCTest

final class EvidenceTests: XCTestCase {
    private var base: URL!
    private var checker: EvidenceChecker!
    private var project: URL { base.appendingPathComponent("project") }

    override func setUpWithError() throws {
        base = FileManager.default.temporaryDirectory.appendingPathComponent("evidence-\(newID())")
        for (path, text) in [
            "project/src/orders.py": TestApp.orders, "project/ten.txt": (1...10).map { "line number \($0)" }.joined(separator: "\n"),
            "project/windows.cs": (1...10).map { "line number \($0)" }.joined(separator: "\r\n"), "secret/key.txt": "TOP SECRET LINE",
            "project-two/other.txt": "another project"] {
            let file = base.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        checker = EvidenceChecker(folders: [project])
    }
    override func tearDown() { try? FileManager.default.removeItem(at: base) }

    func testPathsOutsideTheProjectOpenNothing() throws {
        let manager = FileManager.default
        try manager.createSymbolicLink(at: project.appendingPathComponent("link.txt"), withDestinationURL: base.appendingPathComponent("secret/key.txt"))
        try manager.createSymbolicLink(at: project.appendingPathComponent("folder"), withDestinationURL: base.appendingPathComponent("secret"))
        try manager.createSymbolicLink(at: project.appendingPathComponent("inside.py"), withDestinationURL: project.appendingPathComponent("src/orders.py"))
        for path in ["link.txt", "folder/key.txt", "../secret/key.txt", "src/../../secret/key.txt", base.path + "/secret/key.txt", "/etc/hosts", "~/.ssh/config",
                     "../project-two/other.txt", "secret/key.txt", "", ".", "src", "missing.py", "src/orders.py/../../../secret/key.txt", "file:///etc/hosts"] {
            XCTAssertNil(checker.resolve(path), path)
            XCTAssertFalse(checker.matches(file: path, line: 1, quote: "TOP SECRET LINE"), path)
        }
        for path in ["src/orders.py", "./src/orders.py", "project/src/orders.py", project.path + "/src/orders.py", "src/../src/orders.py", "inside.py"] {
            XCTAssertEqual(checker.resolve(path)?.lastPathComponent, "orders.py", path)
        }
    }

    func testAPathThatIsInTwoFoldersIsLookedForInBoth() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent("two-\(newID())")
        defer { try? FileManager.default.removeItem(at: base) }
        let folders = ["web", "api"].map { base.appendingPathComponent($0, isDirectory: true) }
        for (folder, text) in zip(folders, ["const page = 1", "const server = 2"]) {
            try FileManager.default.createDirectory(at: folder.appendingPathComponent("src"), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: folder.appendingPathComponent("src/index.ts"))
        }
        let checker = EvidenceChecker(folders: folders)
        for quote in ["const page = 1", "const server = 2"] {
            XCTAssertTrue(checker.matches(file: "src/index.ts", line: 1, quote: quote))
            XCTAssertTrue(checker.comparing([.init(file: "src/index.ts", line: 1, quote: quote)]).matches(file: "src/index.ts", line: 1, quote: quote))
        }
        XCTAssertFalse(checker.matches(file: "src/index.ts", line: 1, quote: "const other = 3"))
        XCTAssertEqual(checker.resolve("src/index.ts")?.deletingLastPathComponent().deletingLastPathComponent().lastPathComponent, "web")
    }

    func testAQuoteHasToBeWithinThreeLines() {
        for file in ["ten.txt", "windows.cs"] {
            for line in -5...20 {
                XCTAssertEqual(checker.matches(file: file, line: line, quote: "line number 5"), (2...8).contains(line), "\(file) \(line)")
            }
            XCTAssertTrue(checker.matches(file: file, line: 4, quote: "line number 4\nline number 5\nline number 6\n"))
            XCTAssertTrue(checker.matches(file: file, line: 1, quote: "line number 4\nline number 5"))
            XCTAssertFalse(checker.matches(file: file, line: 1, quote: "line number 5\nline number 6"))
            XCTAssertTrue(checker.matches(file: file, line: 13, quote: "line number 10"))
        }
    }

    func testNumbersThatMakeNoSense() {
        for line in [Int.min, Int.min + 3, -1000, 0, Int.max - 2, Int.max] {
            XCTAssertFalse(checker.matches(file: "ten.txt", line: line, quote: "line number 9"))
        }
    }

    func testSpacingDoesntCountButWordsDo() {
        XCTAssertTrue(checker.matches(file: "src/orders.py", line: 6, quote: "  def   move_delivery( order,day ):"))
        XCTAssertTrue(checker.matches(file: "src/orders.py", line: 6, quote: "def move_delivery(order, day):\n\torder.delivery_date=day"))
        XCTAssertFalse(checker.matches(file: "src/orders.py", line: 6, quote: "def move_deliveries(order, day):"))
        XCTAssertFalse(checker.matches(file: "src/orders.py", line: 6, quote: "DEF MOVE_DELIVERY(ORDER, DAY):"))
        for quote in ["", " ", "\n", "d", "()"] { XCTAssertFalse(checker.matches(file: "src/orders.py", line: 6, quote: quote), "Too short to prove anything") }
    }

    func testAFileThatIsntUTF8() throws {
        try Data([0x63, 0x61, 0x66, 0xE9, 0x20, 0x6F, 0x70, 0x65, 0x6E]).write(to: project.appendingPathComponent("old.txt"))
        XCTAssertTrue(checker.matches(file: "old.txt", line: 1, quote: "café open"))
    }

    func testComparingAtOnceGivesTheSameAnswers() {
        let good = Answers.quote, bad = ReportBody.ClaimDraft.Quote(file: "gone.py", line: 1, quote: "nothing here")
        let ready = checker.comparing([good, bad, good])
        try? FileManager.default.removeItem(at: project)
        XCTAssertTrue(ready.matches(file: good.file, line: good.line, quote: good.quote), "It was read before, not again")
        XCTAssertFalse(ready.matches(file: bad.file, line: bad.line, quote: bad.quote))
    }

    func testAllThreeHaveToHoldForConfirmed() {
        func claim(_ status: ClaimStatus = .found, _ quote: String = Answers.quote.quote) -> Claim {
            checker.checked(Claim(id: "x", reportID: "r", key: "c1", text: "t", status: status, verdict: .unchecked, note: "",
                                  evidence: [Evidence(file: "src/orders.py", line: 6, quote: quote, fromCheck: false)]))
        }
        func verdict(_ verdict: Verdict = .confirmed, _ quote: ReportBody.ClaimDraft.Quote? = Answers.quote) -> CheckOutput.Item {
            .init(claimID: "c1", verdict: verdict, note: "From the check", evidence: quote.map { [$0] } ?? [])
        }
        XCTAssertEqual(checker.judge(claim(), with: verdict()).verdict, .confirmed)
        XCTAssertEqual(checker.judge(claim(), with: verdict()).evidence.count, 2)
        let made = ReportBody.ClaimDraft.Quote(file: "src/orders.py", line: 6, quote: "def made_up():")
        for (claim, verdict, note) in [
            (claim(), nil, "The second check didn't cover this."), (claim(), verdict(.notConfirmed), "From the check"),
            (claim(), verdict(.confirmed, nil), "The second check gave no quote that matches the file."),
            (claim(), verdict(.confirmed, made), "The second check gave no quote that matches the file."),
            (claim(.found, "def made_up():"), verdict(), "The quote doesn't match the file, so check this yourself."),
            (claim(.guess), verdict(), "The report marks this as a guess."), (claim(.notFound), verdict(), "Searched for and not found.")] as [(Claim, CheckOutput.Item?, String)] {
            let result = checker.judge(claim, with: verdict)
            XCTAssertEqual(result.verdict, .notConfirmed, note)
            XCTAssertEqual(result.note, note)
        }
        // Judged again after a retry, the quotes of the first check don't pile up.
        let twice = checker.judge(checker.judge(claim(), with: verdict()), with: verdict())
        XCTAssertEqual(twice.evidence.count, 2)
        XCTAssertEqual(twice.verdict, .confirmed)
    }

    // MARK: Data changes

    func testWarningsForADataChange() {
        func warnings(_ script: String, undo: String = "update back") -> [String] {
            DataChangeCheck.warnings(for: .init(countQuery: "", depends: [], script: script, expectedRows: "", undoScript: undo))
        }
        XCTAssertEqual(warnings("""
            BEGIN;
            CREATE TABLE orders_backup_0115 AS SELECT * FROM orders WHERE id IN (1, 2);
            UPDATE orders SET delivery_date = '2027-01-15' WHERE id IN (1, 2);
            DO $$ BEGIN IF (SELECT count(*) FROM orders_backup_0115) <> 2 THEN RAISE EXCEPTION 'wrong'; END IF; END $$;
            COMMIT;
            """), [])
        XCTAssertEqual(warnings("BEGIN TRANSACTION; SELECT * INTO old FROM orders; UPDATE orders SET a = 1; IF @@ROWCOUNT <> 2 ROLLBACK; COMMIT"), [])
        XCTAssertEqual(warnings("UPDATE orders SET delivery_date = '2027-01-15'", undo: " \n").count, 4)
        XCTAssertEqual(warnings("begin; insert into old select * from orders; update orders set a = 1; commit"),
                       ["The script doesn't seem to stop when the row count is wrong."])
    }

    // MARK: Secrets

    func testSecretsAreFound() {
        for (text, name) in [
            ("-----BEGIN RSA PRIVATE KEY-----\nMIIE", "a private key"), ("-----BEGIN PRIVATE KEY-----", "a private key"),
            ("key AKIA" + "ABCDEFGHIJKLMNOP", "an AWS key"), ("gh" + "p_abcdefghijklmnopqrstuvwxyz0123456789", "a GitHub token"),
            ("xox" + "b-1234567890-abcdef", "a Slack token"), ("sk" + "-proj-abcdefghij0123456789", "an API key"),
            ("AIza" + "SyA1234567890abcdefghijklmnopqrstuv", "a Google key"), ("postgres://app:s3cretpass@db.example.com/orders", "a password in a web address"),
            ("redis://:s3cretpass@cache", "a password in a web address"), ("eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0NTYifQ.c2lnbmF0dXJlMTIz", "a sign-in token"),
            ("DB_PASSWORD=hunter2hunter2", "a password or key"), ("export AWS_SECRET_ACCESS_KEY=\"abcd1234/efgh\"", "a password or key"),
            ("\"clientSecret\": \"9f8e7d6c5b4a\"", "a password or key"), ("Password: Winter2026!", "a password or key"), ("api-key = 12345678abc", "a password or key"),
            ("use password: correct-horse-battery", "a password or key"),
            ("the pwd is pwd:Qwerty@12345 ok", "a password or key"), ("STRIPE_TOKEN: tok_live_12345678", "a password or key")] {
            XCTAssertEqual(SecretFinder.find(in: text), name, text)
        }
    }

    func testEverydayTextIsntASecret() {
        for text in [
            "Please reset my password, I forgot it.", "The password: required field is empty", "Password must be at least 8 characters",
            "Kya aap mera password reset kar denge? Login nahi ho raha.", "The token: expired yesterday", "Secret: nobody told the client yet",
            "api_key = os.environ[\"API_KEY\"]", "const token = process.env.TOKEN2", "password = getPassword(user1)", "PASSWORD=${DB_PASSWORD_1}", "API_KEY=your-api-key-here", "password: change-me-now", "the token: half-open state", "password=<your-password-1>",
            "Order PO-1042 for 15 January 2027, 12 rows at 4,500.00", "Meet at https://example.com:8080/orders?id=12", "Mail me at someone@example.com",
            "git@github.com:someone/project.git", "a risk-assessment-of-the-whole-order-process", "The secretary: Room number twelve", "sk-learn-is-a-library-for-python",
            "commit 1f2e3d4c5b6a79880123456789abcdef01234567", "डिलीवरी की तारीख 15 जनवरी कर दें", "tokens: 1200 in, 300 out", ""] {
            XCTAssertNil(SecretFinder.find(in: text), text)
        }
    }

    func testALongLineIsRead() {
        let began = Date()
        for line in [String(repeating: "a1b2c3", count: 40_000), String(repeating: "password", count: 20_000), String(repeating: "A", count: 200_000)] {
            _ = SecretFinder.find(in: line)
        }
        XCTAssertLessThan(Date().timeIntervalSince(began), 10)
    }
}
