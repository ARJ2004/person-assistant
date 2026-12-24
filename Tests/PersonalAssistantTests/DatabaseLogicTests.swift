import XCTest
@testable import AssistantCore
@testable import PersonalAssistant

final class DatabaseWordsTests: XCTestCase {
    private func guess(_ kind: DatabaseKind?, _ name: String, _ files: [String]) -> DatabaseGuess { DatabaseGuess(kind: kind, name: name, seenIn: files) }

    func testItSaysWhatWasFoundAndWhere() {
        XCTAssertEqual(DatabaseWords.found([guess(.postgres, "PostgreSQL", ["package.json", "docker-compose.yml"])], in: "Orders Portal"),
                       "Orders Portal uses PostgreSQL, seen in package.json and docker-compose.yml.")
        XCTAssertEqual(DatabaseWords.found([guess(.mysql, "MySQL", ["a", "b", "c", "d"])], in: "HR App"), "HR App uses MySQL, seen in a, b and 2 other files.")
        XCTAssertTrue(DatabaseWords.found([], in: "HR App").contains("don't say which database"))
    }

    func testOneItCantReadIsSaidPlainlyAndOneItCanComesFirst() {
        let server = guess(nil, "SQL Server", ["appsettings.json"]), lite = guess(.sqlite, "SQLite", ["settings.py"])
        XCTAssertTrue(DatabaseWords.found([server], in: "HR App").contains("can't read SQL Server"))
        XCTAssertEqual(DatabaseWords.main(of: [server, lite]), lite)
        XCTAssertEqual(DatabaseWords.found([server, lite], in: "HR App"), "HR App uses SQLite, seen in settings.py. Its files also name SQL Server.")
    }

    func testTheExampleFitsTheKind() {
        XCTAssertTrue(DatabaseWords.example(for: .postgres).hasPrefix("postgresql://"))
        XCTAssertTrue(DatabaseWords.example(for: .mysql).hasPrefix("mysql://"))
        XCTAssertTrue(DatabaseWords.example(for: .sqlite).hasPrefix("/"))
    }

    func testAFileIsCalledByItsName() {
        XCTAssertEqual(DatabaseWords.name(of: DatabaseLink(projectID: "p", kind: .sqlite, database: "/data/app.db")), "app.db")
        XCTAssertEqual(DatabaseWords.name(of: DatabaseLink(projectID: "p", kind: .mysql, host: "db.example.com", database: "hr")), "hr on db.example.com")
    }

    func testEveryWordThatHidesAColumnIsShownAndHides() {
        let hidden = HiddenColumns()
        for word in HiddenColumns.names {
            XCTAssertTrue(DatabaseWords.alwaysHidden.contains(" \(word)"), word)
            for name in [word, "customer_\(word)", word.replacingOccurrences(of: "_", with: ""), "\(word)_2"] { XCTAssertTrue(hidden.hides(name), name) }
        }
    }

    func testTheWayToTheServerIsSaid() {
        func link(_ isEncrypted: Bool?, host: String = "db.example.com", ssh: String? = nil, kind: DatabaseKind = .postgres) -> DatabaseLink {
            DatabaseLink(projectID: "p", kind: kind, host: host, database: "orders", sshHost: ssh, isEncrypted: isEncrypted)
        }
        XCTAssertEqual(DatabaseWords.way(of: link(true)), "Encrypted")
        XCTAssertEqual(DatabaseWords.way(of: link(false)), "Not encrypted")
        XCTAssertTrue(link(false).isExposed)
        XCTAssertEqual(DatabaseWords.way(of: link(false, host: "localhost")), "Not encrypted, and it stays on this Mac")
        XCTAssertEqual(DatabaseWords.way(of: link(false, ssh: "bastion")), "Encrypted by SSH")
        XCTAssertNil(DatabaseWords.way(of: link(nil)), "Not tested since the app can tell")
        XCTAssertNil(DatabaseWords.way(of: link(false, host: "", kind: .sqlite)))
        for safe in [link(true), link(nil), link(false, host: "127.0.0.1"), link(false, ssh: "bastion"), link(false, host: "", kind: .sqlite)] { XCTAssertFalse(safe.isExposed) }
    }

    func testTheWarningAboutWriting() {
        func link(_ canWrite: Bool?, _ kind: DatabaseKind = .postgres) -> DatabaseLink { DatabaseLink(projectID: "p", kind: kind, host: "h", database: "orders", user: "app", canWrite: canWrite) }
        XCTAssertTrue(DatabaseWords.needsWarning(link(true)))
        XCTAssertTrue(DatabaseWords.needsWarning(link(nil)), "Not knowing isn't safe")
        XCTAssertFalse(DatabaseWords.needsWarning(link(false)))
        XCTAssertFalse(DatabaseWords.needsWarning(link(nil, .sqlite)))
        XCTAssertEqual(DatabaseWords.writeWarning(for: link(true)), "The user app could also change data")
        XCTAssertTrue(DatabaseWords.writeDetail.contains("Only a user that can't write is a real wall"))
    }

    func testASentenceEndsOnce() {
        XCTAssertEqual("It stopped".closed, "It stopped.")
        XCTAssertEqual("It stopped.".closed, "It stopped.")
        XCTAssertEqual("यह रुक गया।".closed, "यह रुक गया।")
    }
}

final class DatabaseResultTests: XCTestCase {
    private func lookup(_ label: String, columns: [String] = ["order_no", "status"], rows: [[String?]] = [["OP-1", "open"]], state: Lookup.State = .done,
                        problem: String? = nil, at seconds: Double = 0) -> Lookup {
        Lookup(id: label, label: label, projectID: "p", stage: .investigate, sql: "SELECT 1", why: "Why \(label)", state: state, columns: columns, rows: rows,
               problem: problem, createdAt: Date(timeIntervalSince1970: seconds), ranAt: Date(timeIntervalSince1970: seconds))
    }
    private func changes(_ before: [[String?]], _ now: [[String?]], columns: [String] = ["order_no", "status"]) -> RowChanges {
        RowChanges(LookupDifference(before: lookup("L1", columns: columns, rows: before), now: lookup("L1", columns: columns, rows: now)))
    }

    func testFindingsOfOneLookupShareItsRows() {
        let findings = DatabaseFindings([.init(text: "a", lookup: "L2"), .init(text: "b", lookup: "L1"), .init(text: "c", lookup: "L2"), .init(text: "d", lookup: "L9")],
                                        lookups: [lookup("L1"), lookup("L2"), lookup("L3"), lookup("L4", state: .failed, problem: "Too slow"), lookup("L5", state: .refused)])
        XCTAssertEqual(findings.groups.map(\.label), ["L2", "L1", "L9"])
        XCTAssertEqual(findings.groups[0].texts, ["a", "c"])
        XCTAssertNil(findings.groups[2].lookup)
        XCTAssertEqual(findings.others.map(\.label), ["L3"])
        XCTAssertEqual(findings.failed.map(\.failureWords), ["A look-up failed: Why L4. Too slow.", "The app didn't run a look-up: Why L5. It gave no reason."])
    }

    func testRowsSayWhenAndWhereTheyWereRead() {
        let link = DatabaseLink(projectID: "p", kind: .postgres, host: "db.example.com", port: 5432, database: "orders")
        var old = lookup("L1", at: 1000), now = lookup("L2", at: 2000)
        old.source = "staging on db.example.com, port 5432"
        now.source = link.source
        XCTAssertTrue(now.readWords(connected: link).hasPrefix("Read "))
        XCTAssertFalse(now.readWords(connected: link).contains("another database"))
        XCTAssertTrue(old.readWords(connected: link).hasSuffix("From another database than the one that's connected now: staging on db.example.com, port 5432."))
        XCTAssertFalse(old.readWords(connected: nil).contains("another database"))
        XCTAssertEqual(lookup("L3").readWords(connected: link).contains("another database"), false, "Saved before the app kept it")
        XCTAssertEqual(DatabaseFindings([], lookups: [now]).words(connected: link), "Read from orders on db.example.com while the report was written. It may have changed since.")
        XCTAssertTrue(DatabaseFindings([], lookups: [now, old]).words(connected: link).hasPrefix("Some of this was read from another database"))
        XCTAssertTrue(DatabaseFindings([], lookups: [old]).words(connected: link).hasPrefix("Read from another database"))
    }

    func testAChangedValueIsNamedAndMarked() {
        let found = changes([["OP-1", "open"], ["OP-2", nil]], [["OP-2", "done"], ["OP-1", "open"]])
        XCTAssertEqual(found.words, ["OP-2: status was empty, and is now done"])
        XCTAssertEqual(found.marked, [CellPlace(row: 0, column: 1)])
    }

    func testARowIsCalledByWhatPeopleKnow() {
        let found = changes([["71", "OP-1", "open"], ["72", "OP-2", "open"]], [["71", "OP-1", "done"], ["72", "OP-2", "open"]], columns: ["id", "order_no", "status"])
        XCTAssertEqual(found.words, ["OP-1: status was open, and is now done"])
    }

    func testNewAndMissingRows() {
        let found = changes([["OP-1", "open"], ["OP-2", "open"]], [["OP-1", "open"], ["OP-3", "open"]])
        XCTAssertEqual(found.words, ["1 new row: OP-3", "1 row no longer there: OP-2"])
        XCTAssertEqual(found.marked, [CellPlace(row: 1, column: 0), CellPlace(row: 1, column: 1)])
    }

    func testASingleRowIsComparedValueByValue() {
        XCTAssertEqual(changes([["9"]], [["8"]], columns: ["count"]).words, ["count was 9, and is now 8"])
    }

    func testRowsWithNothingToNameThem() {
        let found = changes([["open", "a"], ["open", "a"]], [["open", "a"], ["open", "b"], ["open", "b"]])
        XCTAssertEqual(found.words, ["There were 2 rows, and now there are 3.", "2 rows weren't there before."])
    }

    func testAnotherOrderIsNotCalledAChangeOfData() {
        XCTAssertEqual(changes([["OP-1", "open"], ["OP-2", "open"]], [["OP-2", "open"], ["OP-1", "open"]]).words, ["Only the order of the rows is different."])
        XCTAssertEqual(changes([["OP-1", "open"]], [["OP-1", "open"]]).words, [])
    }

    func testAFailureNowIsSaid() {
        let difference = LookupDifference(before: lookup("L1"), now: lookup("L1", state: .failed, problem: "The server can't be reached"))
        XCTAssertEqual(RowChanges(difference).words, ["This look-up didn't work now. The server can't be reached."])
        XCTAssertEqual(LookedAgain(at: Date(), differences: [difference]).words?.hasSuffix("1 of 1 look-up shows something else now."), true)
    }

    func testRowsShorterThanTheColumnsDoNoHarm() {
        XCTAssertEqual(changes([["OP-1"], ["OP-2"]], [["OP-1", "open"], ["OP-2"]]).marked, [])
        XCTAssertFalse(changes([[], ["OP-2"]], [["OP-1", "open"], ["OP-2"]]).words.isEmpty)
    }

    func testTheHistoryPutsLookupsWhereTheyHappened() {
        func event(_ id: Int64, _ seconds: Double) -> TimelineEvent {
            TimelineEvent(id: id, requestID: "r", kind: "report_ready", detail: "", createdAt: Date(timeIntervalSince1970: seconds))
        }
        let entries = HistoryEntry.all([event(1, 10), event(2, 20)], [lookup("L1", at: 12), lookup("L2", at: 13), lookup("L3", at: 30)])
        XCTAssertEqual(entries.map(\.id), ["event:1", "lookups:L1", "event:2", "lookups:L3"])
        XCTAssertEqual(HistoryEntry.all([], []).count, 0)
    }

    func testAChatShowsLookupsBetweenItsMessages() {
        func message(_ id: String, _ author: ChatMessage.Author, _ text: String, _ seconds: Double) -> ChatMessage {
            ChatMessage(id: id, chatID: "c", author: author, text: text, createdAt: Date(timeIntervalSince1970: seconds))
        }
        let query = "```lookup\nSELECT 1\n```"
        let items = ChatItem.all([message("1", .user, "Which?", 1), message("2", .assistant, "Let me look.\n\n\(query)", 2), message("3", .assistant, query, 4), message("4", .assistant, "Nine.", 6)],
                                 [lookup("L1", at: 2), lookup("L2", at: 5), lookup("L3", at: 7)])
        XCTAssertEqual(items.map(\.id), ["1", "2", "L1", "L2", "4", "L3"])
    }

    func testQueriesForTheAppAreNotShownAsText() {
        XCTAssertEqual(ChatText.shown("Let me look.\n\n```lookup\nSELECT 1\n```\nThen this."), "Let me look.\n\nThen this.")
        XCTAssertEqual(ChatText.shown("Let me look.\n````lookup why\nSELECT 1\n```"), "Let me look.", "Also while it still arrives")
        XCTAssertEqual(ChatText.shown("A lookup in code:\n```sql\nSELECT 1\n```"), "A lookup in code:\n```sql\nSELECT 1\n```")
    }
}
