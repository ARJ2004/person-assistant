@testable import AssistantCore
import XCTest

final class StoreTests: XCTestCase {
    private var folder: URL!
    private var store: Store!
    /// Dates are saved to the millisecond.
    private let now = Date(timeIntervalSince1970: 1_800_000_000.125)

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("store-\(newID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        store = try Store(url: folder.appendingPathComponent("a.sqlite"))
    }
    override func tearDown() {
        store = nil
        try? FileManager.default.removeItem(at: folder)
    }

    private func addProject(_ id: RowID = newID(), name: String = "Orders Portal") throws -> RowID {
        try store.save(Project(id: id, name: name, createdAt: now))
        return id
    }
    private func addRequest(in project: RowID?, title: String = "Move orders", text: String? = nil, state: RequestState = .draft) throws -> RowID {
        let id = newID()
        try store.insert(Request(id: id, projectID: project, title: title, type: .bug, state: .draft, sender: "Client", channel: "Email",
                                 receivedAt: now, createdAt: now, updatedAt: now))
        if let text {
            try store.insert(Source(id: newID(), kind: .text, text: text, sha256: "0", detail: "", createdAt: now), for: id)
        }
        try store.setState(state, resume: nil, of: id)
        try store.index(id)
        return id
    }

    // MARK: Round trips

    func testProjectAndFolders() throws {
        let project = Project(name: "HR App", words: "leave, payslip", engine: .codex, guidePath: "/a/b.md", replyLanguage: .hinglish,
                              skipBriefForQuestions: false, editor: .zed, blockedFiles: ["*.pem"], checkCommands: ["npm test", "echo \"x\""],
                              archivedAt: now, createdAt: now)
        try store.save(project)
        XCTAssertEqual(try store.project(project.id), project)
        XCTAssertEqual(try store.projects(archived: true), [project])
        XCTAssertTrue(try store.projects().isEmpty)
        try store.setFolders(["/b", "/a", "/c"], of: project.id)
        let folders = try store.folders(of: project.id)
        XCTAssertEqual(folders.map(\.path), ["/b", "/a", "/c"])
        XCTAssertEqual(folders.map(\.isPrimary), [true, false, false])
        // Setting them again replaces them.
        try store.setFolders(["/d"], of: project.id)
        XCTAssertEqual(try store.folders(of: project.id).map(\.path), ["/d"])
    }

    func testRequestAndSources() throws {
        let project = try addProject()
        var request = Request(id: newID(), projectID: project, title: "Fix it", type: .dataChange, state: .draft, sender: "Client, HR",
                              channel: "WhatsApp", receivedAt: now, createdAt: now, updatedAt: now)
        try store.insert(request)
        XCTAssertEqual(try store.request(request.id), request)
        request.context = GatherOutput(places: [Place(kind: "table", name: "orders", file: nil, line: nil, why: "holds dates")],
                                       similar: [SimilarRequest(requestID: "x", why: "same")], guesses: ["2027"], questions: [Answers.question()])
        request.title = "नया नाम"
        try store.updateDetails(request)
        try store.setState(.stuck, resume: .investigating, of: request.id)
        let saved = try XCTUnwrap(try store.request(request.id))
        XCTAssertEqual(saved.context, request.context)
        XCTAssertEqual(saved.title, "नया नाम")
        XCTAssertEqual(saved.state, .stuck)
        XCTAssertEqual(saved.resumeState, .investigating)

        let sources = [SourceKind.text, .image, .table, .audio, .transcript].map {
            Source(id: newID(), kind: $0, originalName: "a.b", text: "words \u{0} after a zero", relativePath: "r/1", readablePath: "r/2",
                   sha256: "ab", detail: "4 rows", createdAt: now)
        }
        for source in sources { try store.insert(source, for: request.id) }
        XCTAssertEqual(try store.sources(of: request.id), sources)
    }

    func testAReplacedSourceKeepsAClearOrder() throws {
        let id = try addRequest(in: try addProject())
        let list = (0..<3).map { Source(id: newID(), kind: .text, text: "\($0)", sha256: "", detail: "", createdAt: now) }
        for source in list { try store.insert(source, for: id) }
        try store.removeSource(list[0].id, from: id)
        try store.insert(Source(id: newID(), kind: .text, text: "3", sha256: "", detail: "", createdAt: now), for: id)
        XCTAssertEqual(try store.sources(of: id).map(\.text), ["1", "2", "3"])
    }

    func testRunsAndSessions() throws {
        let project = try addProject(), request = try addRequest(in: project)
        let session = EngineSession(id: newID(), ownerID: request, engine: .claudeCode, externalID: newID(), purpose: "prepare",
                                    workingFolder: "/x", createdAt: now)
        try store.insert(session)
        XCTAssertEqual(try store.session(session.id), session)
        XCTAssertEqual(try store.session(of: request, purpose: "prepare"), session)
        XCTAssertNil(try store.session(of: request, purpose: "check"))
        let later = EngineSession(id: newID(), ownerID: request, engine: .claudeCode, externalID: newID(), purpose: "prepare",
                                  workingFolder: "/x", replacesID: session.id, createdAt: now)
        try store.insert(later)
        XCTAssertEqual(try store.session(of: request, purpose: "prepare"), later, "The newest counts, also in the same millisecond")

        let spec = RunSpec(access: .editCopy, conversation: .resume("abc"), workingFolder: "/x", extraFolders: ["/y"], prompt: "Do \"it\"",
                           rebuildPrompt: "All", rules: "r", schema: "{}", model: "haiku", maxTurns: 3, timeout: 5, quietTimeout: 6,
                           blockedFiles: [".env"], images: ["/i.png"])
        var run = Run(id: newID(), requestID: request, projectID: project, sessionID: later.id, engine: .claudeCode, stage: .brief, attempt: 2,
                      state: .queued, priority: 4, spec: spec, queuedAt: now)
        try store.insert(run)
        XCTAssertEqual(try store.run(run.id), run)
        run.state = .failed; run.failure = .planLimit(resets: now); run.pid = 42; run.pidStartedAt = 1_790_000_000_123_456
        run.engineVersion = "2.1.357"; run.codeState = "abc+changes"; run.startedAt = now; run.endedAt = now; run.result = "{}"
        try store.update(run)
        XCTAssertEqual(try store.run(run.id), run)
        XCTAssertEqual(try store.runs(of: request), [run])
        XCTAssertNil(try store.openRun(of: request))
    }

    func testEveryFailureCanBeSaved() throws {
        let all: [RunFailure] = [.notInstalled, .tooOld("1"), .signedOut, .notSubscription("api_key"), .cantConfirmSignIn("x"), .planLimit(resets: nil),
                                 .planLimit(resets: now), .serviceBusy, .noAnswer, .badAnswer("x"), .turnLimit, .timedOut, .conversationGone,
                                 .unsafeTools(["Bash"]), .notAllowed("x"), .crashed("x"), .other("x")]
        for failure in all {
            XCTAssertEqual(try JSON.decode(RunFailure.self, from: JSON.encode(failure)), failure)
            XCTAssertFalse(failure.localizedDescription.contains("RunFailure"), "\(failure) has words of its own")
        }
    }

    func testQuestionsBriefsReportsAndDecisions() throws {
        let project = try addProject(), id = try addRequest(in: project), item = newID()
        try store.open(AttentionItem(id: item, requestID: id, kind: .question, need: "n", why: "w", blocksWork: true, payload: "{}",
                                     dedupeKey: "q", createdAt: now))
        let draft = Answers.question()
        for number in 1...3 {
            try store.insert(Question(id: "q\(number)", itemID: item, requestID: id, number: number, text: draft.text, depends: draft.depends,
                                      choices: draft.choices, suggestion: draft.suggestion))
        }
        try store.answer("q2", kind: .typed, text: "हाँ")
        let questions = try store.questions(of: id)
        XCTAssertEqual(questions.map(\.answer), [nil, "हाँ", nil])
        XCTAssertEqual(questions[1].answerKind, .typed)
        XCTAssertEqual(questions[0].choices, draft.choices)

        let body = try JSON.decode(BriefBody.self, from: Answers.brief())
        try store.addBrief(body, byUser: false, accepted: false, to: id)
        try store.addBrief(body, byUser: true, accepted: true, to: id)
        let briefs = try store.briefs(of: id)
        XCTAssertEqual(briefs.map(\.version), [1, 2])
        XCTAssertEqual(briefs.map { $0.acceptedAt != nil }, [false, true])
        XCTAssertEqual(briefs[1].body, body)

        let report = Report(id: newID(), requestID: id, briefID: briefs[1].id, version: 1, body: Answers.reportBody(), sha256: "h", codeState: "c",
                            createdAt: now)
        var claim = Claim(id: newID(), reportID: report.id, key: "c1", text: "t", status: .found, verdict: .unchecked, note: "",
                          evidence: [Evidence(file: "a", line: 1, quote: "q", fromCheck: false, matches: nil)])
        try store.insert(report, claims: [claim])
        XCTAssertEqual(try store.reports(of: id), [report])
        claim.verdict = .confirmed; claim.note = "yes"; claim.evidence[0].matches = true
        try store.update(claim)
        XCTAssertEqual(try store.claims(of: report.id), [claim])

        let decision = Decision(id: newID(), requestID: id, reportID: report.id, kind: .approve, option: 1, note: "ok", createdAt: now)
        try store.insert(decision, shown: "h")
        XCTAssertEqual(try store.decisions(of: id), [decision])
        try store.addFollowUp("Why?", to: id)
        try store.answerFollowUps("Because", of: id)
        XCTAssertEqual(try store.followUps(of: id).map(\.answer), ["Because"])
    }

    func testMeetingsSegmentsAndHeardRequests() throws {
        let one = try addProject(), two = try addProject(name: "HR App")
        var meeting = Meeting(id: newID(), title: "Weekly call", appName: "Meet", state: .ready, projectIDs: [two, one], audioFolder: "meetings/x",
                              duration: 12.5, problem: "p", startedAt: now, endedAt: now)
        try store.save(meeting)
        XCTAssertEqual(try store.meeting(meeting.id), meeting, "The order of the projects is kept")
        meeting.projectIDs = [one]; meeting.problem = nil; meeting.audioFolder = nil
        try store.save(meeting)
        XCTAssertEqual(try store.meetings(), [meeting])
        let segment = Segment(id: newID(), meetingID: meeting.id, start: 1.5, end: 2.5, speaker: "You", text: "Theek hai", projectID: one, confirmed: true)
        try store.replaceSegments([segment], of: meeting.id)
        XCTAssertEqual(try store.segments(of: meeting.id), [segment])
        let heard = HeardRequest(id: newID(), meetingID: meeting.id, projectID: one, title: "t", summary: "s", quote: "q", speaker: "You", start: 1.5, state: .open)
        try store.save(heard)
        try store.renameSpeaker("You", to: "Me", in: meeting.id)
        XCTAssertEqual(try store.heardRequests(of: meeting.id).map(\.speaker), ["Me"])
        XCTAssertEqual(try store.segments(of: meeting.id).map(\.speaker), ["Me"])
    }

    func testChatsSkillsScoresChangesAndSettings() throws {
        let project = try addProject(), request = try addRequest(in: project)
        let chat = ChatThread(id: newID(), projectID: project, title: "Hi", requestID: request, createdAt: now, updatedAt: now)
        try store.save(chat)
        let messages = [ChatMessage.Author.user, .assistant, .problem].map {
            ChatMessage(id: newID(), chatID: chat.id, author: $0, text: "x", runID: nil, createdAt: now)
        }
        for message in messages { try store.insert(message) }
        XCTAssertEqual(try store.messages(of: chat.id), messages, "Messages from the same moment stay in order")
        XCTAssertEqual(try store.chat(chat.id), chat)

        let skill = ProjectSkill(projectID: project, name: "Trace", stages: [.gather, .check], body: "b", isOn: false)
        try store.save(skill)
        XCTAssertEqual(try store.skills(of: project), [skill])
        let test = ScoreCase(id: newID(), projectID: project, title: "t", message: "m", expected: ["orders"], createdAt: now)
        try store.save(test)
        XCTAssertEqual(try store.scoreCases(of: project), [test])
        let score = ScoreResult(id: newID(), caseID: test.id, setup: .full, found: ["orders"], score: 0.5, createdAt: now)
        try store.save(score)
        XCTAssertEqual(try store.scoreResults(of: test.id), [score])

        let change = CodeChange(id: newID(), requestID: request, folder: "/f", branch: "b", worktree: "/w", baseCommit: "c", state: .ready,
                                summary: try JSON.decode(ChangeOutput.self, from: Answers.change(["make"])),
                                checks: [CheckResult(command: "x", exitCode: 1, output: "o", seconds: 0.5)], pullRequestURL: "https://x", createdAt: now, updatedAt: now)
        try store.save(change)
        var saved = try XCTUnwrap(try store.change(change.id))
        saved.updatedAt = now
        XCTAssertEqual(saved, change)

        var settings = AppSettings()
        settings.programPaths = [.codex: "/c"]; settings.runsAtOnce = 5; settings.editor = .zed
        try store.saveSetting("app", settings)
        XCTAssertEqual(store.appSettings(), settings)
        // Something from another version neither breaks the rest nor gets past the limits.
        try store.database.run("UPDATE setting SET value_json = ? WHERE key = 'app'", [#"{"runsAtOnce":99,"editor":"emacs","engine":"codex","new":1}"#])
        XCTAssertEqual(store.appSettings().runsAtOnce, 6)
        XCTAssertEqual(store.appSettings().editor, .vscode)
        XCTAssertEqual(store.appSettings().engine, .codex)
    }

    // MARK: Rules the database keeps

    func testConstraints() throws {
        let project = try addProject(), id = try addRequest(in: project)
        func run(_ state: RunState) -> Run {
            Run(id: newID(), requestID: id, projectID: project, engine: .claudeCode, stage: .sort, attempt: 1, state: state, priority: 0,
                spec: RunSpec(access: .nothing, conversation: .oneOff, workingFolder: "/", prompt: "", rules: "", schema: nil, maxTurns: 1, timeout: 1),
                queuedAt: now)
        }
        try store.insert(run(.queued))
        XCTAssertThrowsError(try store.insert(run(.running)), "One open run for each request")
        XCTAssertNoThrow(try store.insert(run(.failed)))
        let homeless = try addRequest(in: nil)
        XCTAssertThrowsError(try store.setState(.preparing, resume: nil, of: homeless), "Work needs a project")
        XCTAssertThrowsError(try store.database.run("UPDATE request SET state = 'lost' WHERE id = ?", [.text(id)]))
        XCTAssertThrowsError(try store.database.run("DELETE FROM project WHERE id = ?", [.text(project)]), "A project with requests stays")
        XCTAssertThrowsError(try store.insert(Question(id: "q", itemID: "none", requestID: id, number: 1, text: "", depends: "", choices: [], suggestion: "")))
        XCTAssertThrowsError(try addRequest(in: "no such project"))
    }

    func testAnItemOpensOnceAndMakesWayForAnotherKind() throws {
        func item(_ kind: AttentionKind, _ need: String) -> AttentionItem {
            AttentionItem(id: newID(), kind: kind, need: need, why: "", blocksWork: kind.blocksWork, payload: "{}", dedupeKey: "same", createdAt: now)
        }
        let first = try store.open(item(.stuck, "one"))
        XCTAssertEqual(try store.open(item(.stuck, "two")), first)
        XCTAssertEqual(try store.attention().map(\.need), ["two"])
        XCTAssertNotEqual(try store.open(item(.guide, "three")), first)
        XCTAssertEqual(try store.attention().map(\.kind), [.guide])
    }

    func testWhatBlocksWorkComesFirstThenWhatWaitedLongest() throws {
        for (kind, age) in [(AttentionKind.report, 50.0), (.question, 10), (.stuck, 30), (.guide, 90)] {
            try store.open(AttentionItem(id: newID(), kind: kind, need: "", why: "", blocksWork: kind.blocksWork, payload: "{}", dedupeKey: kind.rawValue,
                                         createdAt: now.addingTimeInterval(-age)))
        }
        XCTAssertEqual(try store.attention().map(\.kind), [.stuck, .question, .guide, .report])
    }

    // MARK: Search

    func testSearch() throws {
        let portal = try addProject(), hr = try addProject(name: "HR App")
        let date = try addRequest(in: portal, title: "Change the delivery date", text: "ऑर्डर की डिलीवरी तारीख बदलनी है, PO-1042")
        let leave = try addRequest(in: hr, title: "Leave balance", text: "Show ज़रूरी leave on the payslip. Café closed.")
        func found(_ text: String, _ project: RowID? = nil) throws -> Set<RowID> { Set(try store.search(text, project: project).map(\.id)) }
        XCTAssertEqual(try found("delivery"), [date])
        XCTAssertEqual(try found("DELIV"), [date], "The start of a word is enough")
        XCTAssertEqual(try found("डिलीवरी"), [date])
        XCTAssertEqual(try found("डिली"), [date])
        XCTAssertEqual(try found("की तारीख"), [date])
        XCTAssertEqual(try found("1042"), [date])
        XCTAssertEqual(try found("cafe"), [leave])
        XCTAssertEqual(try found("delivery leave"), [], "Every word has to be there")
        XCTAssertEqual(try found("leave", portal), [])
        XCTAssertEqual(try found("leave", hr), [leave])
        // The same letter written as one sign or as two.
        XCTAssertEqual(try found("\u{095B}\u{0930}\u{0942}\u{0930}\u{0940}"), [leave])
        XCTAssertEqual(try found("\u{091C}\u{093C}\u{0930}\u{0942}\u{0930}\u{0940}"), [leave])
        XCTAssertEqual(try store.search("delivery", type: .question).count, 0)
        XCTAssertEqual(try store.search("delivery", type: .bug, state: .draft).count, 1)
    }

    func testHostileSearchIsOnlyWords() throws {
        let project = try addProject(), id = try addRequest(in: project, title: "Order export", text: "tax column")
        for text in ["\" OR 1=1 --", "title:order", "order*", "(((", "NEAR(order export)", "'; DROP TABLE request; --", "\u{0}order", "-order", "order AND NOT export",
                     "^order", "{title words}: order", String(repeating: "\"", count: 500), String(repeating: "order ", count: 3000), "🙂", "", "   ", "\\"] {
            XCTAssertNoThrow(try store.search(text), text)
            XCTAssertNoThrow(try store.similar(to: text, project: project, excluding: "x"), text)
            XCTAssertNoThrow(try store.quotes(for: text, project: project), text)
        }
        XCTAssertEqual(try store.search("order\" export").map(\.id), [id])
    }

    func testSimilarRequestsStayInTheirProject() throws {
        let portal = try addProject(), hr = try addProject(name: "HR App")
        let past = try addRequest(in: portal, title: "Change the delivery date", state: .done)
        _ = try addRequest(in: hr, title: "Change the delivery date", state: .done)
        _ = try addRequest(in: portal, title: "Change the delivery date", state: .cancelled)
        XCTAssertEqual(try store.similar(to: "delivery date again", project: portal, excluding: "x").map(\.id), [past])
        XCTAssertEqual(try store.similar(to: "delivery date again", project: portal, excluding: past), [])
    }

    // MARK: Writing

    func testAThrownErrorUndoesEverything() throws {
        let project = newID()
        XCTAssertThrowsError(try store.write {
            try store.save(Project(id: project, name: "A"))
            throw AssistantError("no")
        })
        XCTAssertNil(try store.project(project))
        XCTAssertNoThrow(try addProject())
    }

    func testANestedWriteThatThrowsUndoesOnlyItself() throws {
        let kept = newID(), undone = newID(), after = newID()
        try store.write {
            try store.save(Project(id: kept, name: "Kept"))
            try? store.write {
                try store.save(Project(id: undone, name: "Undone"))
                try store.write { throw AssistantError("no") }
            }
            try store.save(Project(id: after, name: "After"))
        }
        XCTAssertNotNil(try store.project(kept))
        XCTAssertNil(try store.project(undone))
        XCTAssertNotNil(try store.project(after))
    }

    func testObserversHearOnlyAboutWhatWasSaved() throws {
        let count = Counter()
        let id = store.database.observe { count.add() }
        try store.write { try store.save(Project(name: "A")); try store.save(Project(name: "B")) }
        XCTAssertEqual(count.value, 1)
        XCTAssertThrowsError(try store.write { throw AssistantError("no") })
        XCTAssertEqual(count.value, 1)
        store.database.stopObserving(id)
        try store.save(Project(name: "C"))
        XCTAssertEqual(count.value, 1)
    }

    func testTwoWritersOnOneFile() throws {
        let other = try Store(url: folder.appendingPathComponent("a.sqlite")), first = try XCTUnwrap(store)
        let project = try addProject(), id = try addRequest(in: project)
        DispatchQueue.concurrentPerform(iterations: 40) { index in
            let store = index % 2 == 0 ? first : other
            do { try store.write { try store.log("n", "\(index)", for: id) } } catch { XCTFail("\(error)") }
        }
        XCTAssertEqual(Set(try store.timeline(of: id).map(\.detail)), Set((0..<40).map(String.init)))
    }

    // MARK: Versions and backups

    func testTheDataFolderIsForOneProgramAtATime() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("lock-\(newID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let paths = try AppPaths(root: root)
        var first: DataLock? = try paths.claim()
        XCTAssertNotNil(first)
        XCTAssertThrowsError(try paths.claim()) { XCTAssertTrue($0.localizedDescription.hasPrefix("Personal Assistant is open on the same data.")) }
        first = nil
        XCTAssertNoThrow(try paths.claim())
    }

    func testANewerDatabaseIsLeftAlone() throws {
        try store.database.script("PRAGMA user_version = 99")
        store = nil
        XCTAssertThrowsError(try Store(url: folder.appendingPathComponent("a.sqlite"))) {
            XCTAssertTrue($0.localizedDescription.contains("newer version"))
        }
    }

    func testAMigrationKeepsACopyFromBefore() throws {
        let project = try addProject()
        try Schema.migrate(store.database, backupFolder: folder, steps: Schema.steps + ["CREATE TABLE extra (id TEXT)"])
        XCTAssertNoThrow(try store.database.query("SELECT * FROM extra"))
        let copy = folder.appendingPathComponent("before-version-\(Schema.steps.count + 1).sqlite")
        let before = try Store(url: copy)
        XCTAssertEqual(try before.projects().map(\.id), [project])
        XCTAssertThrowsError(try before.database.query("SELECT * FROM extra"))
        let mode = try FileManager.default.attributesOfItem(atPath: copy.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testAFailedMigrationChangesNothing() throws {
        XCTAssertThrowsError(try Schema.migrate(store.database, backupFolder: nil, steps: Schema.steps + ["CREATE TABLE one (id TEXT); CREATE BROKEN"]))
        XCTAssertEqual(try store.database.query("PRAGMA user_version").first?.int("user_version"), Schema.steps.count)
        XCTAssertThrowsError(try store.database.query("SELECT * FROM one"))
    }

    func testADamagedOrImpossibleFileIsAnErrorAndNotACrash() throws {
        let file = folder.appendingPathComponent("bad.sqlite")
        try Data(repeating: 65, count: 5000).write(to: file)
        XCTAssertThrowsError(try Store(url: file))
        XCTAssertThrowsError(try Store(url: folder), "A folder isn't a database")
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var number = 0
    var value: Int { lock.withLock { number } }
    func add() { lock.withLock { number += 1 } }
}
