import Foundation

/// Made-up projects and requests, for looking at the app without real data and for its screen tests.
/// Used only with a data folder of its own, never with the user's.
public enum DemoData {
    public struct Ids: Sendable {
        public var portal = newID(), hr = newID()
        public var questions = newID(), stuck = newID(), brief = newID(), report = newID(), change = newID()
        public var working = newID(), preparing = newID()
        public var chat = newID(), meeting = newID()
    }

    @discardableResult
    public static func fill(_ assistant: Assistant) throws -> Ids {
        let ids = Ids(), store = assistant.store, now = Date()
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        func at(_ sql: String, _ date: Date, _ id: RowID) throws { try store.database.run(sql, [DBValue(date), .text(id)]) }

        let code = assistant.paths.root.appendingPathComponent("sample-code", isDirectory: true)
        try writeSampleCode(to: code)
        let change = try? sampleChange(in: code)
        try store.write {
            var settings = AppSettings()
            settings.finishedFirstStart = true
            settings.meetingOffer = .off
            try store.saveSetting("app", settings)
            try store.save(Project(id: ids.portal, name: "Orders Portal", words: "orders, purchase order, delivery, supplier",
                                   speechWords: ["GRN", "purchase order", "dispatch", "consignment", "Lakeside Packaging", "Meera", "OP number"],
                                   checkCommands: ["npm ci", "npm run test"]))
            try store.save(Project(id: ids.hr, name: "HR App", words: "leave, payslip, attendance, shift", replyLanguage: .hinglish))
            try store.setFolders([code.appendingPathComponent("orders-portal-web").path, code.appendingPathComponent("orders-portal-api").path],
                                 of: ids.portal)
            try store.setFolders([code.appendingPathComponent("hr-app").path], of: ids.hr)
            for skill in SetupFlow.starterSkills(for: ids.portal) { try store.save(skill) }

            func request(_ id: RowID, _ project: RowID, _ title: String, _ type: RequestType, _ state: RequestState, _ sender: String,
                         _ words: String, minutes: Double, channel: String = "WhatsApp", resume: RequestState? = nil) throws {
                try store.insert(Request(id: id, projectID: project, title: title, type: type, state: .draft, sender: sender, channel: channel,
                                         receivedAt: ago(minutes + 28), createdAt: ago(minutes + 20), updatedAt: ago(minutes)))
                try store.insert(Source(id: newID(), kind: .text, text: words, sha256: sha256(Data(words.utf8)), detail: "Pasted text",
                                        createdAt: ago(minutes + 20)), for: id)
                try store.setState(state, resume: resume, of: id)
                try at("UPDATE request SET updated_at = ? WHERE id = ?", ago(minutes), id)
                try store.log("draft", for: id)
                // Before what was looked up for it.
                try at("UPDATE event SET created_at = ? WHERE request_id = ?", ago(minutes + 20), id)
                try store.index(id)
            }
            func item(_ kind: AttentionKind, _ request: RowID, _ need: String, _ why: String, minutes: Double) throws -> RowID {
                let id = newID()
                try store.open(AttentionItem(id: id, requestID: request, projectID: try store.request(request)?.projectID, kind: kind, need: need,
                                             why: why, blocksWork: kind.blocksWork, payload: "{}", dedupeKey: "\(kind.rawValue):\(request)",
                                             createdAt: ago(minutes)))
                return id
            }

            // Waiting on answers.
            try request(ids.questions, ids.portal, "Change the delivery date on 12 orders", .dataChange, .needsAnswers, "Client, purchasing team",
                        deliveryWords, minutes: 80, resume: .preparing)
            try store.insert(Source(id: newID(), kind: .table, originalName: "orders-to-change.xlsx", sha256: "0", detail: "12 rows, 4 columns",
                                    createdAt: ago(80)), for: ids.questions)
            var asked = try store.request(ids.questions)
            asked?.context = GatherOutput(places: [
                Place(kind: "file", name: "order.service.ts", file: "src/orders/order.service.ts", line: 6, why: "Changes the date and sends the email"),
                Place(kind: "file", name: "due-date.ts", file: "src/invoices/due-date.ts", line: 3, why: "Works out the invoice due date"),
                Place(kind: "file", name: "nightly-due-dates.ts", file: "src/jobs/nightly-due-dates.ts", line: 4, why: "Works it out again every night")
            ], similar: [], guesses: ["The year is 2027"], questions: [])
            if let asked { try store.updateDetails(asked) }
            try at("UPDATE request SET updated_at = ? WHERE id = ?", ago(80), ids.questions)
            let ask = try item(.question, ids.questions,
                               "Three questions, starting with: should orders that already have an invoice change too?",
                               "Invoice due dates are worked out from the delivery date. The brief waits for your answers.", minutes: 80)
            for (index, draft) in questionDrafts.enumerated() {
                try store.insert(Question(id: newID(), itemID: ask, requestID: ids.questions, number: index + 1, text: draft.text,
                                          depends: draft.depends, choices: draft.choices, suggestion: draft.suggestion))
            }

            // Stuck, and a brief to check.
            try request(ids.stuck, ids.hr, "Attendance import fails for night shifts", .bug, .stuck, "Client, HR team",
                        "Night shift walon ka attendance import nahi ho raha since Monday. File same hai.", minutes: 48, resume: .preparing)
            _ = try item(.stuck, ids.stuck, "The folder hr-app-jobs has moved or been renamed. Choose it again in the settings of HR App.",
                         "What was found so far is saved.", minutes: 48)
            try request(ids.brief, ids.hr, "Show the leave balance on the payslip", .newFeature, .preparing, "Client, HR lead",
                        "Can the payslip also show how many leaves are left? People ask us every month.", minutes: 14, channel: "Email")
            try store.addBrief(BriefBody(
                goal: "Find out how to show each person's remaining leave on the monthly payslip, and what that would affect.",
                background: [.init(text: "The payslip is a PDF made from templates/payslip.html.", status: .known),
                             .init(text: "The balance should include leave carried over from last year.", status: .guess),
                             .init(text: "It should be the balance at the end of the payslip's month.", status: .guess)],
                limits: ["Read files and search only. Change nothing.", "Don't change how leave is counted."],
                finishedWhen: ["The six parts of a report, with a file and line for each claim", "Where the balance is worked out today"]),
                byUser: false, accepted: false, to: ids.brief)
            _ = try item(.brief, ids.brief, "Check the brief before the investigation starts.",
                         "It has 2 guesses. A wrong guess would send the investigation the wrong way.", minutes: 14)

            // A report to review, and an approved change on its branch.
            for (id, state, minutes) in [(ids.report, RequestState.reportReady, 185.0), (ids.change, .changeReady, 260.0)] {
                try request(id, ids.portal, id == ids.report ? "Move 9 orders to 15 January" : "Add scripts for the new delivery dates",
                            .dataChange, state, "Client, purchasing team", deliveryWords, minutes: minutes)
                try store.addBrief(BriefBody(goal: "Find out how to move the delivery date to 15 January 2027 on the 9 orders without an invoice.",
                                             background: [.init(text: "Orders Portal keeps one delivery date for each order.", status: .known)],
                                             limits: ["Leave the 3 invoiced orders out of every script."], finishedWhen: ["A count query"]),
                                   byUser: false, accepted: true, to: id)
                var body = try JSON.decode(ReportBody.self, from: reportJSON)
                if id == ids.report { body.data = databaseFindings }
                let report = Report(id: newID(), requestID: id, briefID: try store.briefs(of: id)[0].id, version: 1, body: body,
                                    sha256: sha256(Data(try JSON.encode(body).utf8)), createdAt: ago(minutes))
                let unsure: Set<String> = ["c5", "c9"]
                try store.insert(report, claims: body.claims.map { draft in
                    Claim(id: newID(), reportID: report.id, key: draft.id, text: draft.text, status: draft.status,
                          verdict: unsure.contains(draft.id) ? .notConfirmed : .confirmed,
                          note: unsure.contains(draft.id) ? "The rule is there, but nothing was found that calls it. It may be switched off."
                              : "Read again and it holds.",
                          evidence: draft.evidence.map { Evidence(file: $0.file, line: $0.line, quote: $0.quote, fromCheck: false, matches: true) }
                              + (id == ids.report && draft.id == "c9" ? [Evidence(file: "lookup:L2", line: 0, quote: "10 | 5", fromCheck: false, matches: true)] : []))
                })
                if id == ids.report {
                    for (index, var lookup) in reportLookups(id, ids.portal).enumerated() {
                        lookup.createdAt = ago(minutes + 12 - Double(index) * 4)
                        lookup.ranAt = lookup.createdAt.addingTimeInterval(2)
                        try store.insert(lookup, run: nil)
                    }
                }
                try store.markChecked(report.id)
                if id == ids.report {
                    _ = try item(.report, id, "The report is ready. 9 of the 12 orders can move with one small script.",
                                 "2 statements are not confirmed.", minutes: minutes)
                } else {
                    try store.insert(Decision(id: newID(), requestID: id, reportID: report.id, kind: .approve, option: 0, note: "",
                                              createdAt: ago(200)), shown: report.sha256)
                    try store.save(CodeChange(
                        id: newID(), requestID: id, folder: change?.folder ?? "",
                        branch: "assistant/delivery-date-9-orders", worktree: change?.folder ?? "",
                        baseCommit: change?.base ?? "", state: .ready,
                        summary: ChangeOutput(
                            summary: "Adds count, change and undo scripts for the 9 orders, and a test that runs them on made-up rows.",
                            notes: ["Get the purchasing manager's approval for the 5 orders that move by 10 days."], commandsNeeded: [],
                            pullRequestTitle: "Add scripts to move the delivery date on 9 orders",
                            pullRequestBody: "Moves 9 orders with no invoice to 15 January 2027. Saves the old dates first."),
                        checks: [CheckResult(command: "npm ci", exitCode: 0, output: "added 412 packages", seconds: 21),
                                 CheckResult(command: "npm run test", exitCode: 0, output: "Tests: 217 passed, 217 total", seconds: 38)],
                        createdAt: ago(150), updatedAt: ago(100)))
                    _ = try item(.change, id, "The change is ready on its own branch.", "Both checks passed.", minutes: 100)
                }
            }

            // Working, waiting for a slot because the demo has no engine.
            try request(ids.working, ids.portal, "Add a tax column to the order export", .newFeature, .investigating, "Client, finance team",
                        "Order export mein GST column bhi chahiye.", minutes: 11)
            try request(ids.preparing, ids.hr, "Let managers edit shift notes", .newFeature, .preparing, "Client, HR lead",
                        "Managers should be able to edit the note on a shift.", minutes: 2)

            // Finished ones.
            for (title, project, type, state, days) in [
                ("Rename \"Vendor\" to \"Supplier\" on the order screen", ids.portal, RequestType.newFeature, RequestState.done, 1.0),
                ("Remove the approval step for half-day leave", ids.hr, .newFeature, .declined, 1.3),
                ("Correct the joining date of two employees", ids.hr, .dataChange, .done, 6),
                ("Why do cancelled orders still show a balance?", ids.portal, .question, .done, 13),
                ("Let suppliers upload a delivery note", ids.portal, .newFeature, .cancelled, 20),
                ("Move delivery dates for one supplier", ids.portal, .dataChange, .done, 27)] {
                try request(newID(), project, title, type, state, "Client", title + ". Please check.", minutes: days * 1440)
            }

            // A chat.
            try store.save(ChatThread(id: ids.chat, projectID: ids.portal, title: "Where is the invoice due date worked out?",
                                      createdAt: ago(30), updatedAt: ago(28)))
            for (author, text, minutes) in [
                (ChatMessage.Author.user, "Where is the invoice due date worked out, and does anything else change it?", 30.0),
                (.assistant, """
                It's the delivery date plus the payment terms, in `src/invoices/due-date.ts:3`.

                One other thing changes it: a nightly job works it out again for every unpaid invoice, in `src/jobs/nightly-due-dates.ts:4`. So \
                moving an invoiced order also moves its due date that night.

                - **On the screen:** changing an order also emails the supplier.
                - **With a script:** no email goes out, but the job still runs.
                """, 29),
                (.user, "Can the job skip some invoices?", 28.5),
                (.assistant, "Not today. It takes every unpaid invoice, with no setting to leave one out. You'd need a flag on the invoice and one extra condition in the job's query.", 28),
                (.user, "Which of the 12 orders would it move tonight?", 27),
                (.assistant, "Three of them have an unpaid invoice, so their due dates would move:\n\n- OP-20431 to 14 February\n- OP-20437 to 14 February\n- OP-20440 to 1 March\n\nThe other 9 have no invoice.", 26)] {
                try store.insert(ChatMessage(id: newID(), chatID: ids.chat, author: author, text: text, createdAt: ago(minutes)))
            }
            try store.insert(Lookup(
                id: newID(), label: "L1", chatID: ids.chat, projectID: ids.portal, stage: .chat,
                sql: "SELECT o.order_no, i.invoice_no, i.due_date, i.payment_terms\nFROM orders o JOIN invoices i ON i.id = o.invoice_id\n"
                    + "WHERE i.paid_at IS NULL AND o.order_no IN ('OP-20431', 'OP-20437', 'OP-20440')\nORDER BY o.order_no\nLIMIT 50",
                why: "The orders with an unpaid invoice", state: .done, columns: ["order_no", "invoice_no", "due_date", "payment_terms"],
                rows: [["OP-20431", "INV-7731", "2027-02-04", "30"], ["OP-20437", "INV-7735", "2027-02-04", "30"], ["OP-20440", "INV-7738", "2027-02-22", "45"]],
                seconds: 0.06, createdAt: ago(26.5), ranAt: ago(26.4)), run: nil)

            // One project with its database, and one whose files say it has one. Nothing here is ever connected to.
            try store.save(DatabaseLink(
                projectID: ids.portal, kind: .postgres, host: "db.staging.example.com", port: 5432, database: "orders_portal", user: "assistant_reader",
                sshHost: nil, hiddenColumns: ["supplier_phone"], canWrite: false, isEncrypted: true, testedAt: ago(190)))
            try store.setDatabase(ids.portal, [
                ("guesses_json", .text(try JSON.encode([DatabaseGuess(kind: .postgres, name: "PostgreSQL", seenIn: ["docker-compose.yml", "db/schema.sql"])]))),
                ("guessed_at", DBValue(now))])
            try store.setDatabase(ids.hr, [
                ("guesses_json", .text(try JSON.encode([DatabaseGuess(kind: .mysql, name: "MySQL", seenIn: ["composer.json", ".env.example"],
                                                                     suggestion: "mysql://localhost:3306/hr_app")]))),
                ("guessed_at", DBValue(now)), ("asked_at", DBValue(ago(40)))])
            try store.open(AttentionItem(
                id: newID(), projectID: ids.hr, kind: .database, need: "Connect the MySQL database of HR App?",
                why: "Then reports also say what's in it now. The app only reads, and nothing waits for this.",
                blocksWork: false, payload: "{}", dedupeKey: DatabaseFlow.itemKey(ids.hr), createdAt: ago(40)))

            // A meeting with requests to sort.
            try store.save(Meeting(id: ids.meeting, title: "Weekly call", appName: "Google Meet", state: .sorted, projectIDs: [ids.portal, ids.hr],
                                   audioFolder: "meetings/demo", duration: 2040, startedAt: ago(150), endedAt: ago(116), textSetup: TextSetup(model: "best")))
            for (start, speaker, project, text) in [
                (372.0, "Client, purchasing team", ids.portal, "Woh jo 12 orders hain na, unki delivery date 15 January kar dena, supplier ne dispatch aage kar diya hai."),
                (384, "You", ids.portal, "Theek hai, list bhej dijiye, check karke batate hain."),
                (880, "Client, purchasing team", ids.portal, "Order ke print pe supplier ka phone number bhi aana chahiye, warehouse wale baar baar poochte hain."),
                (1265, "Client, HR lead", ids.hr, "HR App mein half-day leave ka report alag se mil sakta hai kya, har month?"),
                (1668, "Speaker 3", ids.portal, "Dashboard thoda slow lagta hai, kabhi dekh lena.")] {
                try store.save(Segment(id: newID(), meetingID: ids.meeting, start: start, end: start + 9, speaker: speaker, text: text,
                                       projectID: project, confirmed: false))
            }
            for (start, speaker, project, title, quote) in [
                (372.0, "Client, purchasing team", ids.portal, "Change the delivery date on 12 orders", "unki delivery date 15 January kar dena"),
                (880, "Client, purchasing team", ids.portal, "Show the supplier's phone number on the printed order", "Order ke print pe supplier ka phone number bhi aana chahiye"),
                (1265, "Client, HR lead", ids.hr, "A separate report for half-day leave", "half-day leave ka report alag se mil sakta hai kya, har month?"),
                (1668, "Speaker 3", ids.portal, "Find out why the dashboard is slow", "Dashboard thoda slow lagta hai, kabhi dekh lena.")] {
                try store.save(HeardRequest(id: newID(), meetingID: ids.meeting, projectID: project, title: title,
                                            summary: "\(title), as asked in the call.", quote: quote, speaker: speaker, start: start, state: .open))
            }
            try store.open(AttentionItem(id: newID(), meetingID: ids.meeting, projectID: ids.portal, kind: .heardRequests,
                                         need: "4 requests were heard in Weekly call.", why: "Keep the real ones. Each becomes a request of its own.",
                                         blocksWork: false, payload: "{}", dedupeKey: "heard:\(ids.meeting)", createdAt: ago(116)))
        }
        return ids
    }

    private static let deliveryWords = """
    Hi, the supplier has moved the dispatch. Please change the delivery date to 15 January for the 12 orders in the attached sheet. \
    Some were for 5 Jan and some for 8 Jan. Kindly do it today, the warehouse is asking.
    """

    private static let databaseFindings = [
        ReportBody.DataFinding(text: "9 of the 12 orders have no invoice. OP-20431, OP-20437 and OP-20440 have one.", lookup: "L1"),
        ReportBody.DataFinding(text: "Of those 9, 5 are due on 5 January and would move by 10 days. The other 4 are due on 8 January.", lookup: "L2"),
        ReportBody.DataFinding(text: "The 3 invoices are unpaid, so tonight's job would move their due dates.", lookup: "L3")
    ]

    private static func reportLookups(_ request: RowID, _ project: RowID) -> [Lookup] {
        let all = "'OP-20418', 'OP-20419', 'OP-20422', 'OP-20425', 'OP-20426', 'OP-20429',\n  'OP-20431', 'OP-20433', 'OP-20435', 'OP-20437', 'OP-20439', 'OP-20440'"
        func lookup(_ label: String, _ stage: Stage, _ sql: String, _ why: String, _ columns: [String], _ rows: [[String?]], _ seconds: Double) -> Lookup {
            Lookup(id: newID(), label: label, requestID: request, projectID: project, stage: stage, sql: sql, why: why, state: .done, columns: columns,
                   rows: rows, seconds: seconds, createdAt: Date())
        }
        let early = "2027-01-05", late = "2027-01-08"
        let orders: [(String, String, String?)] = [
            ("OP-20418", early, nil), ("OP-20419", early, nil), ("OP-20422", late, nil), ("OP-20425", early, nil), ("OP-20426", late, nil), ("OP-20429", early, nil),
            ("OP-20431", early, "7731"), ("OP-20433", late, nil), ("OP-20435", early, nil), ("OP-20437", early, "7735"), ("OP-20439", late, nil), ("OP-20440", late, "7738")]
        return [
            lookup("L1", .gather, "SELECT order_no, delivery_date, dispatch_date, invoice_id\nFROM orders\nWHERE order_no IN (\(all))\nORDER BY order_no\nLIMIT 50",
                   "The 12 orders, their dates and invoices", ["order_no", "delivery_date", "dispatch_date", "invoice_id"],
                   orders.map { [$0.0, $0.1, nil, $0.2] }, 0.08),
            lookup("L2", .investigate, "SELECT DATE '2027-01-15' - delivery_date AS days, count(*) AS orders\nFROM orders\nWHERE invoice_id IS NULL AND order_no IN (\(all))\n"
                   + "GROUP BY 1\nORDER BY 1 DESC", "By how many days the orders without an invoice would move", ["days", "orders"], [["10", "5"], ["7", "4"]], 0.05),
            lookup("L3", .investigate, "SELECT invoice_no, order_no, due_date, paid_at\nFROM invoices i JOIN orders o ON o.invoice_id = i.id\n"
                   + "WHERE o.order_no IN ('OP-20431', 'OP-20437', 'OP-20440')\nORDER BY order_no\nLIMIT 50", "The invoices of the other 3",
                   ["invoice_no", "order_no", "due_date", "paid_at"],
                   [["INV-7731", "OP-20431", "2027-02-04", nil], ["INV-7735", "OP-20437", "2027-02-04", nil], ["INV-7738", "OP-20440", "2027-02-22", nil]], 0.06)
        ]
    }

    private static let questionDrafts = [
        QuestionDraft(text: "Three of the 12 orders already have an invoice. Should their delivery date change too?",
                      depends: "How many orders change, and whether finance is involved. A due date is the delivery date plus the payment terms.",
                      choices: ["Leave the 3 invoiced orders, change the other 9", "Change all 12 and keep the invoice due dates",
                                "Change all 12 and issue the 3 invoices again"],
                      suggestion: "Leave the 3 invoiced orders, change the other 9"),
        QuestionDraft(text: "Is 15 January the day the goods arrive, or the day the supplier sends them?",
                      depends: "Which column changes: delivery_date or dispatch_date.",
                      choices: ["The day they arrive at the warehouse", "The day the supplier sends them"],
                      suggestion: "The day they arrive at the warehouse"),
        QuestionDraft(text: "Should the supplier get the usual email about the new date?",
                      depends: "Whether this is done with a script or through the order screen.",
                      choices: ["No email, the supplier asked for this", "Yes, send the usual emails"],
                      suggestion: "No email, the supplier asked for this")
    ]

    public struct RareIds: Sendable {
        public var draft = newID(), approved = newID(), permission = newID(), transcript = newID(), problemChat = newID(), liveChat = newID()
        /// Meetings whose text was corrected, is being corrected, wasn't corrected because of a problem, and is from an older version.
        public var corrected = newID(), correcting = newID(), uncorrected = newID(), older = newID()
        /// A corrected line, to show with what was heard.
        public var correctedLine = newID()
    }

    /// States that last only a moment or go wrong, for the pictures alone.
    public static func addRareStates(to assistant: Assistant, _ ids: Ids) throws -> RareIds {
        let rare = RareIds(), store = assistant.store, now = Date()
        func ago(_ minutes: Double) -> Date { now.addingTimeInterval(-minutes * 60) }
        func request(_ id: RowID, _ title: String, _ state: RequestState, _ words: String) throws {
            try store.insert(Request(id: id, projectID: ids.portal, title: title, type: .newFeature, state: state, sender: "Client, finance team",
                                     channel: "WhatsApp", receivedAt: ago(30), createdAt: ago(30), updatedAt: ago(30)))
            try store.insert(Source(id: newID(), kind: .text, text: words, sha256: sha256(Data(words.utf8)), detail: "Pasted text", createdAt: ago(30)), for: id)
        }
        try store.write {
            try request(rare.draft, "", .draft, "Order export mein GST column bhi chahiye.\nPlease check.")
            for (id, state) in [(rare.approved, RequestState.approved), (rare.permission, .changing)] {
                try request(id, "Show the GST number on the order", state, "GST number bhi dikhao.")
                try store.addBrief(BriefBody(goal: "Show the GST number.", background: [], limits: [], finishedWhen: []), byUser: false, accepted: true, to: id)
                var body = try JSON.decode(ReportBody.self, from: reportJSON)
                body.dataChange = nil
                let report = Report(id: newID(), requestID: id, briefID: try store.briefs(of: id)[0].id, version: 1, body: body, sha256: id, createdAt: ago(20))
                try store.insert(report, claims: [])
                try store.markChecked(report.id)
                try store.insert(Decision(id: newID(), requestID: id, reportID: report.id, kind: .approve, option: 1, note: "", createdAt: ago(10)), shown: id)
            }
            let change = CodeChange(id: newID(), requestID: rare.permission, folder: "/", branch: "assistant/gst-number",
                                    worktree: "/Users/you/Library/Application Support/Personal Assistant/worktrees/gst-number", baseCommit: "",
                                    state: .editing, checks: [], createdAt: ago(5), updatedAt: ago(5))
            try store.save(change)
            try store.open(AttentionItem(
                id: newID(), requestID: rare.permission, projectID: ids.portal, kind: .permission, need: "Run a command?",
                why: "The new column needs a migration file made by the framework.", blocksWork: true,
                payload: try JSON.encode(CommandRequest(changeID: change.id, command: "npm run migration:create -- --name add-gst-number", why: "", folder: change.worktree)),
                dedupeKey: "demo-command", createdAt: ago(2)))

            try store.save(ChatThread(id: rare.problemChat, projectID: ids.hr, title: "How is leave counted?", createdAt: ago(300), updatedAt: ago(200)))
            let answer = "## In short\n\nLeave is counted in **half days**.\n\n1. Take the start and end\n2. Leave out weekends\n\n```ts\nexport function leaveDays(from: Date, to: Date): number {\n  return workDays(from, to) * 2 / 2;\n}\n```\n\n| Kind | Days |\n|---|---|\n| Casual | 12 |\n| Sick | 6 |\n\n> Carried over once a year."
            for (author, text) in [(ChatMessage.Author.user, "How is leave counted?"), (.assistant, answer), (.user, "And for night shifts?"),
                                   (.problem, "The AI service was too busy. Nothing is lost. Try again in a few minutes.")] {
                try store.insert(ChatMessage(id: newID(), chatID: rare.problemChat, author: author, text: text, createdAt: ago(200)))
            }
            try store.save(Meeting(id: rare.transcript, title: "Call in Google Chrome", appName: "Google Chrome", state: .ready, projectIDs: [ids.portal, ids.hr],
                                   audioFolder: "meetings/demo2", duration: 940, startedAt: ago(1500), endedAt: ago(1480), textSetup: TextSetup(model: "best")))
            for index in 0..<24 {
                let words = index % 4 == 0 ? "Invoice OP-20431 ka amount 2 lakh 40 hazaar hai, Friday tak bhej dena."
                    : "Haan theek hai, main check karke batata hoon, uske baad hum dekhte hain ki kya karna hai."
                try store.save(Segment(id: newID(), meetingID: rare.transcript, start: Double(index) * 38, end: Double(index) * 38 + 20,
                                       speaker: index % 3 == 0 ? "You" : "Caller \(index % 3)", text: words, projectID: index < 9 ? ids.portal : nil,
                                       confirmed: index == 4))
            }
            try addCorrections(to: assistant, ids, rare, startedAt: ago(1800))
            try store.save(ChatThread(id: rare.liveChat, projectID: ids.portal, title: "Does the calendar use the same date?", createdAt: ago(3), updatedAt: ago(1)))
            try store.insert(ChatMessage(id: newID(), chatID: rare.liveChat, author: .user, text: "Does the calendar use the same date?", createdAt: ago(1)))
            let run = Run(id: newID(), chatID: rare.liveChat, projectID: ids.portal, engine: .claudeCode, stage: .chat, attempt: 1, state: .running, priority: 5,
                          spec: RunSpec(access: .readProject, conversation: .oneOff, workingFolder: "/", prompt: "", rules: "", schema: nil, maxTurns: 1, timeout: 1),
                          queuedAt: ago(1))
            try store.insert(run)
            assistant.live.begin(run.id)
            assistant.live.append("Yes. The calendar places each order on `order.delivery_date`, in `src/pages/orders/DeliveryCalendar.tsx:2`.\n\n```tsx\n<Day key={order.id} date={order.delivery_date} />", to: run.id)
        }
        return rare
    }

    /// A real repository with one commit on a branch, so the demo's change has something to show.
    /// What was heard, what it was put right to, and what the other speech model heard.
    private static let heardLines: [(speaker: String, heard: String, text: String?, other: String?, unclear: String?)] = [
        ("Client, warehouse", "Good morning. Kal ke truck ka jee are en abhi tak open hai, can you check?", "Good morning. Kal ke truck ka GRN abhi tak open hai, can you check?",
         "Good morning. Kal ke truck ka GRN abhi tak open hai. Can you check?", nil),
        ("You", "Haan, I'll look at it after this call.", nil, nil, nil),
        ("Client, warehouse", "The con sign meant from Lake side packaging came without a purchase odour, so nobody can close it.",
         "The consignment from Lakeside Packaging came without a purchase order, so nobody can close it.", nil, nil),
        ("Mira", "Us case mein this patch date bhi galat dikhti hai.", nil, "Us case mein dispatch date bhi galat dikhti hai.", "Could be \"dispatch\""),
        ("Client, warehouse", "Order ka total 2 lakh 14 hazaar tha, but the screen says something else.", "Order ka total 2 lakh 40 hazaar tha, but the screen says something else.",
         "Order ka total 2 lakh 40 hazaar tha, but the screen says something else.", "First heard as \"2 lakh 14 hazaar\""),
        ("Mira", "Woh sab line wala part pe nahin, phir wahi se aata hai.", nil, "So a line-wise part payment, then why does it say that?", "The first words make no sense here"),
        ("You", "Theek hai. We'll show the supplier's name on the print and check the total.", nil, nil, nil)
    ]

    private static func addCorrections(to assistant: Assistant, _ ids: Ids, _ rare: RareIds, startedAt: Date) throws {
        let store = assistant.store
        for (id, title, state) in [(rare.corrected, "Call with the warehouse", Meeting.State.sorted), (rare.correcting, "Stock review", .correcting),
                                   (rare.uncorrected, "Planning call", .sorted), (rare.older, "Kick-off with the client", .sorted)] {
            // This one's project has no words for its calls yet.
            let project = id == rare.uncorrected ? ids.hr : ids.portal
            var meeting = Meeting(id: id, title: title, appName: "Google Meet", state: state, projectIDs: [project], audioFolder: "meetings/\(id)", duration: 1320,
                                  startedAt: startedAt, endedAt: startedAt.addingTimeInterval(1320))
            if id != rare.older {
                meeting.textSetup = TextSetup(model: "best")
                meeting.correction = CorrectionNote(engine: .claudeCode, parts: [.init(project: project, next: id == rare.correcting ? "\(id)-next" : nil, problem: id == rare.uncorrected
                    ? "The AI service was too busy. Nothing is lost. Try again in a few minutes." : nil)])
            }
            try store.save(meeting)
            for (index, line) in heardLines.enumerated() {
                let isCorrected = id == rare.corrected, start = Double(index) * 26 + 12
                try store.save(Segment(
                    id: isCorrected && index == 0 ? rare.correctedLine : id == rare.correcting && index == 4 ? "\(id)-next" : newID(), meetingID: id, start: start, end: start + 9, speaker: line.speaker,
                    text: isCorrected ? line.text ?? line.heard : line.heard, projectID: nil, confirmed: false, otherText: id == rare.older ? nil : line.other,
                    heardText: isCorrected && line.text != nil ? line.heard : nil, fix: isCorrected && line.text != nil ? .assistant : nil,
                    unclear: isCorrected ? line.unclear : nil))
            }
        }
        try store.saveSetting(SpeechWords.key(ids.portal), SpeechWords.Offers(open: ["part payment"]))
        let run = Run(id: newID(), meetingID: rare.correcting, projectID: ids.portal, engine: .claudeCode, stage: .correct, attempt: 1, state: .running, priority: 1,
                      spec: RunSpec(access: .readProject, conversation: .oneOff, workingFolder: "/", prompt: "", rules: "", schema: nil, maxTurns: 1, timeout: 1),
                      queuedAt: Date())
        try store.insert(run)
        assistant.live.begin(run.id)
    }

    private static func sampleChange(in code: URL) throws -> (folder: String, base: String) {
        let folder = code.appendingPathComponent("orders-portal-api-change", isDirectory: true)
        try FileManager.default.copyItem(at: code.appendingPathComponent("orders-portal-api"), to: folder)
        func git(_ arguments: String...) throws -> String {
            let process = Process(), pipe = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["-c", "user.name=Demo", "-c", "user.email=demo@example.com", "-c", "commit.gpgsign=false", "-C", folder.path] + arguments
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            try process.run()
            let output = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: output, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        func write(_ name: String, _ text: String) throws {
            let file = folder.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        _ = try git("init", "-q", "-b", "main")
        try write("package.json", "{\n  \"name\": \"orders-portal-api\",\n  \"scripts\": {\n    \"test\": \"jest\"\n  }\n}\n")
        _ = try git("add", "-A")
        _ = try git("commit", "-qm", "Start")
        let base = try git("rev-parse", "HEAD")
        _ = try git("switch", "-qc", "assistant/delivery-date-9-orders")
        try write("package.json", "{\n  \"name\": \"orders-portal-api\",\n  \"scripts\": {\n    \"test\": \"jest\",\n    \"test:scripts\": \"jest scripts\"\n  }\n}\n")
        try write("scripts/2027-01-delivery-date/count.sql", "-- Read only. Expect 9.\nSELECT count(*) FROM orders\nWHERE order_no IN (SELECT order_no FROM orders_to_move)\n  AND invoice_id IS NULL;\n")
        try write("scripts/2027-01-delivery-date/undo.sql", "BEGIN;\nUPDATE orders o SET delivery_date = b.delivery_date\nFROM backup_delivery_20261224 b\nWHERE o.id = b.id AND o.delivery_date = DATE '2027-01-15';\nCOMMIT;\n")
        _ = try git("add", "-A")
        _ = try git("commit", "-qm", "Add scripts to move the delivery date on 9 orders")
        return (folder.path, base)
    }

    private static func writeSampleCode(to root: URL) throws {
        let files = [
            "orders-portal-api/src/orders/order.service.ts": """
            import { emailSupplier } from '../notifications/delivery-changed';

            export class OrderService {
              // Saves the new date and tells the supplier.
              async setDeliveryDate(id: number, date: Date) {
                await this.orders.update(id, { delivery_date: date });
                await emailSupplier(id, date);
              }
            }
            """,
            "orders-portal-api/src/invoices/due-date.ts": """
            // The due date is the delivery date plus the payment terms.
            export function dueDate(order: Order): Date {
              return addDays(order.delivery_date, order.payment_terms);
            }
            """,
            "orders-portal-api/src/jobs/nightly-due-dates.ts": """
            // Runs every night at 02:00.
            export async function nightlyDueDates() {
              const invoices = await db.query("SELECT * FROM invoices WHERE paid_at IS NULL");
              for (const invoice of invoices) await setDueDate(invoice.id, dueDate(invoice.order));
            }
            """,
            "orders-portal-api/src/approvals/rules.ts": """
            // Moving a date by more than 7 days needs a purchasing manager.
            export const needsApproval = (days: number) => Math.abs(days) > 7;
            """,
            "orders-portal-api/db/schema.sql": """
            CREATE TABLE orders (
              id serial PRIMARY KEY,
              order_no text NOT NULL,
              dispatch_date date,
              delivery_date date,
              invoice_id integer
            );
            """,
            "orders-portal-web/src/pages/orders/DeliveryCalendar.tsx": """
            export function DeliveryCalendar({ orders }: Props) {
              return orders.map((order) => <Day key={order.id} date={order.delivery_date} />);
            }
            """,
            "orders-portal-api/docker-compose.yml": "services:\n  db:\n    image: postgres:16\n    environment:\n      POSTGRES_DB: orders_portal\n    ports:\n      - \"5432:5432\"\n",
            "orders-portal-api/GLOSSARY.md": "# Glossary\n\n- **GRN**: the note the warehouse writes when goods arrive\n- **Part delivery**: a truck that brings only some of an order\n- **Credit note**: money the supplier gives back\n- **SKU**: the code of one product\n",
            "hr-app/README.md": "# HR App\n",
            "hr-app/composer.json": "{\n  \"require\": {\n    \"php\": \"^8.2\",\n    \"ext-pdo_mysql\": \"*\"\n  }\n}\n",
            "hr-app/.env.example": "DB_CONNECTION=mysql\nDB_HOST=127.0.0.1\nDB_PORT=3306\nDB_DATABASE=hr_app\nDB_USERNAME=\nDB_PASSWORD=\n"
        ]
        for (path, text) in files { try AppPaths.writePrivate(Data((text + "\n").utf8), to: root.appendingPathComponent(path)) }
    }

    static let reportJSON = #"""
    {"one_line":"Move the delivery date to 15 January 2027 on the 9 orders that have no invoice, out of the 12 in the sheet.",
     "claims":[
      {"id":"c1","text":"Each order has one delivery date. The dispatch date is a separate column.","status":"found","evidence":[{"file":"db/schema.sql","line":5,"quote":"delivery_date date,"}]},
      {"id":"c2","text":"Changing the date on the order screen saves it and emails the supplier, once for each order.","status":"found","evidence":[{"file":"src/orders/order.service.ts","line":7,"quote":"await emailSupplier(id, date);"}]},
      {"id":"c3","text":"An invoice due date is the delivery date plus the payment terms.","status":"found","evidence":[{"file":"src/invoices/due-date.ts","line":3,"quote":"return addDays(order.delivery_date, order.payment_terms);"}]},
      {"id":"c4","text":"A nightly job works out the due date again for every unpaid invoice. So moving an invoiced order also moves its due date that night.","status":"found","evidence":[{"file":"src/jobs/nightly-due-dates.ts","line":4,"quote":"await setDueDate(invoice.id, dueDate(invoice.order));"}]},
      {"id":"c5","text":"Moving a date by more than 7 days needs approval from a purchasing manager.","status":"found","evidence":[{"file":"src/approvals/rules.ts","line":2,"quote":"Math.abs(days) > 7"}]},
      {"id":"c6","text":"The delivery calendar shows each order on its delivery date.","status":"found","evidence":[{"file":"src/pages/orders/DeliveryCalendar.tsx","line":2,"quote":"date={order.delivery_date}"}]},
      {"id":"c7","text":"The supplier email is sent only from the order screen.","status":"found","evidence":[{"file":"src/orders/order.service.ts","line":1,"quote":"import { emailSupplier }"}]},
      {"id":"c8","text":"No other system or export that reads the delivery date was found. Both project folders were searched.","status":"not_found","evidence":[]},
      {"id":"c9","text":"5 of the 9 orders move by 10 days, which is over the 7-day rule.","status":"found","evidence":[{"file":"src/approvals/rules.ts","line":1,"quote":"more than 7 days"}]}],
     "today":["c1","c2","c3","c4","c5"],
     "changes":[
      {"area":"screen","text":"The order page and the delivery calendar show 15 January.","claims":["c6"]},
      {"area":"table","text":"9 rows in orders, one column.","claims":["c1"]},
      {"area":"email","text":"None, because a script doesn't go through the order screen.","claims":["c7"]},
      {"area":"approval","text":"5 of the 9 orders move by 10 days. A script goes past that rule, so ask the manager first.","claims":["c9"]}],
     "options":[
      {"title":"Change the 9 orders with no invoice","steps":["Run the count query and check that it says 9","A person runs the change script","Tell the client about the 3 invoiced orders"],"risk":"low","risk_why":"One column, old values saved first, easy to undo."},
      {"title":"Change all 12 and keep the 3 due dates","steps":["Add a way for the nightly job to skip an invoice","Release that change","Run the script for all 12"],"risk":"medium","risk_why":"The nightly job moves the due dates unless the code ships first."},
      {"title":"Change all 12 and issue 3 invoices again","steps":["Finance cancels and sends 3 invoices","Run the script for all 12"],"risk":"high","risk_why":"The supplier already has these invoices. Two versions could be paid."}],
     "test":["Run the count query. It should say 9.","Run the change script on a test copy, if there is one.","Open OP-20418 and the delivery calendar. Both should show 15 January.","Check that OP-20431 has not changed."],
     "undo":["Run the undo script. It puts the old dates back, and skips any order someone has changed since."],
     "open_questions":["Does the purchasing manager have to approve the 5 orders that move by 10 days?","Who runs the script on the live database, and when?"],
     "reply":{"english":"Hi, we can move the delivery date to 15 January for 9 of the 12 orders.\n\nThe other 3 (OP-20431, OP-20437 and OP-20440) already have invoices. Changing them would also move their payment due dates. Shall we leave those 3 as they are, or would you like finance to issue new invoices?","hinglish":"Hi, 12 mein se 9 orders ki delivery date hum 15 January kar sakte hain.\n\nBaaki 3 orders (OP-20431, OP-20437 aur OP-20440) ki invoice ban chuki hai. Unki date badalne se payment ki due date bhi badal jayegi. Kya un 3 ko waise hi rehne dein, ya finance se nayi invoice banwayein?"},
     "data_change":{"count_query":"-- Read only. Expect 9.\nSELECT count(*) FROM orders\nWHERE order_no IN ('OP-20418', 'OP-20419', 'OP-20422', 'OP-20425', 'OP-20426',\n                   'OP-20429', 'OP-20433', 'OP-20435', 'OP-20439')\n  AND invoice_id IS NULL;","depends":["c1","c3","c4"],"script":"BEGIN;\n\n-- 1. Save the old values\nCREATE TABLE backup_delivery_20261224 AS\nSELECT id, order_no, delivery_date FROM orders\nWHERE order_no IN ('OP-20418', 'OP-20419', 'OP-20422', 'OP-20425', 'OP-20426',\n                   'OP-20429', 'OP-20433', 'OP-20435', 'OP-20439')\n  AND invoice_id IS NULL;\n\n-- 2. Change, and stop unless exactly 9 rows match\nDO $$\nDECLARE n int;\nBEGIN\n  UPDATE orders o SET delivery_date = DATE '2027-01-15'\n  FROM backup_delivery_20261224 b WHERE o.id = b.id;\n  GET DIAGNOSTICS n = ROW_COUNT;\n  IF n <> 9 THEN RAISE EXCEPTION 'Expected 9 rows, got %', n; END IF;\nEND $$;\n\nCOMMIT;","expected_rows":"9","undo_script":"BEGIN;\nUPDATE orders o SET delivery_date = b.delivery_date\nFROM backup_delivery_20261224 b\nWHERE o.id = b.id AND o.delivery_date = DATE '2027-01-15';\nCOMMIT;"}}
    """#
}
