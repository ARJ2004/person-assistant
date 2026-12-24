import AssistantCore
import SwiftUI

/// Made-up databases for the pictures. Only `DemoMode` sets it, so the app people use never sees any of this.
/// Once the demo data itself has look-ups, this file, `AppModel.databasePreview` and the lines that read it can go.
@MainActor
struct DatabasePreview {
    var links: [RowID: DatabaseLink] = [:]
    var declined: Set<RowID> = []
    var guesses: [RowID: [DatabaseGuess]] = [:]
    /// By request or chat.
    var lookups: [RowID: [Lookup]] = [:]
    var findings: [RowID: [ReportBody.DataFinding]] = [:]
    var items: [AttentionItem] = []

    init(_ ids: DemoData.Ids) {
        links[ids.portal] = Self.link(ids.portal)
        guesses[ids.portal] = [Self.guess]
        guesses[ids.hr] = [DatabaseGuess(kind: .mysql, name: "MySQL", seenIn: ["application.yml", "pom.xml"], suggestion: "mysql://hr@localhost:3306/hr_app")]
        lookups[ids.report] = Self.lookups(ids.portal, request: ids.report)
        findings[ids.report] = Self.findings
        lookups[ids.working] = Array(Self.lookups(ids.portal, request: ids.working).prefix(2)) + [Self.waiting(ids.portal, request: ids.working)]
        lookups[ids.chat] = [Self.invoices(ids.portal, minutes: 29.5)]
        let item = #"{"id":"preview-database","projectID":"\#(ids.hr)","kind":"database","need":"HR App uses MySQL. Connect it so reports can say what's in it now.","why":"Seen in application.yml and pom.xml. The app only reads.","blocksWork":false,"payload":"{}","dedupeKey":"database:preview","createdAt":\#(Date().addingTimeInterval(-600).timeIntervalSinceReferenceDate)}"#
        do { items = [try JSON.decode(AttentionItem.self, from: item)] } catch { print("demo: \(error)") }
    }

    /// Puts the findings into a report, and a look-up behind one of its claims.
    func fill(_ details: inout RequestDetails?) {
        guard let id = details?.request.id, let found = findings[id], let last = details?.reports.indices.last else { return }
        details?.reports[last].body.data = found
        guard let place = details?.claims.firstIndex(where: { $0.key == "c4" }),
              let evidence = try? JSON.decode(Evidence.self, from: #"{"file":"lookup:L2","line":0,"quote":"OP-20431","fromCheck":false}"#) else { return }
        details?.claims[place].evidence.append(evidence)
    }

    /// Three days later, one order has an invoice and one is gone.
    func differences(of request: RowID) -> [LookupDifference] {
        (lookups[request] ?? []).filter { $0.state == .done }.map { before in
            var now = before
            now.ranAt = Date()
            if before.label == "L1" {
                now.rows[0][3] = "2027-01-15"
                now.rows[2][2] = "delivered"
                now.rows.remove(at: 6)
            }
            return LookupDifference(before: before, now: now)
        }
    }

    // MARK: The made-up content

    static func link(_ project: RowID, canWrite: Bool? = false, problem: String? = nil) -> DatabaseLink {
        DatabaseLink(projectID: project, kind: .postgres, host: "db.example.com", port: 5432, database: "orders", user: canWrite == true ? "orders_app" : "orders_reader",
                     hiddenColumns: ["salary", "gst_number"], canWrite: canWrite, testedAt: Date().addingTimeInterval(-7200), problem: problem)
    }
    static let guess = DatabaseGuess(kind: .postgres, name: "PostgreSQL", seenIn: ["package.json", "docker-compose.yml"], suggestion: "postgresql://orders@localhost:5432/orders")
    static let script = """
    CREATE ROLE orders_reader LOGIN PASSWORD 'choose-one-yourself';
    GRANT CONNECT ON DATABASE orders TO orders_reader;
    GRANT USAGE ON SCHEMA public TO orders_reader;
    GRANT SELECT ON ALL TABLES IN SCHEMA public TO orders_reader;
    ALTER ROLE orders_reader SET default_transaction_read_only = on;
    """

    static let findings = [
        ReportBody.DataFinding(text: "All 12 orders are still open. 9 of them have no invoice and can move.", lookup: "L1"),
        ReportBody.DataFinding(text: "Three invoices exist, and none is paid. The nightly job would move the due date of all three.", lookup: "L2")
    ]

    static func lookups(_ project: RowID, request: RowID) -> [Lookup] {
        let ran = Date().addingTimeInterval(-186 * 60)
        func lookup(_ number: Int, _ why: String, _ sql: String, columns: [String] = [], rows: [[String?]] = [], state: Lookup.State = .done,
                    isCut: Bool = false, hidden: [String] = [], problem: String? = nil) -> Lookup {
            Lookup(id: "\(request)-\(number)", label: "L\(number)", requestID: request, projectID: project, stage: .investigate, sql: sql, why: why, state: state,
                   columns: columns, rows: rows, isCut: isCut, hidden: hidden, problem: problem, seconds: 0.2, createdAt: ran.addingTimeInterval(Double(number)), ranAt: ran)
        }
        return [
            lookup(1, "Which of the 12 orders are open, and which have an invoice", "SELECT o.id, o.order_no, o.status, o.delivery_date, s.phone_pin, o.notes, o.invoice_id, o.amount, s.name AS supplier, o.dispatch_date, o.updated_at FROM orders o JOIN suppliers s ON s.id = o.supplier_id WHERE o.order_no IN ('OP-20418', 'OP-20419', 'OP-20422', 'OP-20425', 'OP-20426', 'OP-20429', 'OP-20431', 'OP-20433', 'OP-20435', 'OP-20437', 'OP-20439', 'OP-20440') ORDER BY o.order_no",
                   columns: ["id", "order_no", "status", "delivery_date", "phone_pin", "notes", "invoice_id", "amount", "supplier", "dispatch_date", "updated_at"],
                   rows: orders, hidden: ["phone_pin"]),
            lookup(2, "The invoices of those orders, and whether they're paid", "SELECT i.id, o.order_no, i.due_date, i.paid_at, i.amount\nFROM invoices i\nJOIN orders o ON o.invoice_id = i.id\nWHERE o.order_no IN ('OP-20431', 'OP-20437', 'OP-20440')",
                   columns: ["id", "order_no", "due_date", "paid_at", "amount"],
                   rows: [["8812", "OP-20431", "2027-02-07", nil, "240000.00"], ["8815", "OP-20437", "2027-02-07", nil, "18250.50"], ["8820", "OP-20440", "2027-02-04", nil, "96400.00"]]),
            lookup(3, "The last changes to delivery dates", "SELECT order_no, changed_at, old_value, new_value FROM order_history WHERE field = 'delivery_date' ORDER BY changed_at DESC",
                   columns: ["order_no", "changed_at", "old_value", "new_value"],
                   rows: (0..<50).map { ["OP-\(20418 - $0)", "2026-12-\(String(format: "%02d", 23 - $0 / 3)) 10:4\($0 % 10):00", $0 % 7 == 0 ? nil : "2027-01-05", "2027-01-08"] }, isCut: true),
            lookup(4, "Reminders already sent for these orders", "SELECT * FROM reminders", state: .failed, problem: "The server didn't answer within 15 seconds"),
            lookup(5, "Orders still in the old import table", "SELECT * FROM orders_import WHERE order_no = 'OP-20418'")
        ]
    }

    private static let orders: [[String?]] = ["OP-20418", "OP-20419", "OP-20422", "OP-20425", "OP-20426", "OP-20429", "OP-20431", "OP-20433", "OP-20435", "OP-20437", "OP-20439", "OP-20440"].enumerated().map { index, number in
        let invoice: String? = ["OP-20431": "8812", "OP-20437": "8815", "OP-20440": "8820"][number]
        let note: String? = index == 0 ? "सप्लायर ने बताया कि माल 15 जनवरी को गोदाम पहुँचेगा, इसलिए जिन ऑर्डर का इनवॉइस अभी नहीं बना है उनकी तारीख बदलनी है"
            : index == 1 ? "" : index % 4 == 2 ? "Call the warehouse before the truck leaves, the second gate is closed until the end of the month" : nil
        return ["\(51200 + index * 7)", number, index == 3 ? "in_progress" : "open", index % 2 == 0 ? "2027-01-05" : "2027-01-08", "(hidden)", note, invoice,
                "\(18250 + index * 3170).50", index % 2 == 0 ? "North Traders" : "Lakeside Packaging and Paper", "2027-01-0\(2 + index % 3)", "2026-12-2\(index % 4) 17:0\(index % 10):12"]
    }

    static func waiting(_ project: RowID, request: RowID) -> Lookup {
        Lookup(id: "\(request)-waiting", label: "L3", requestID: request, projectID: project, stage: .investigate, sql: "SELECT id, name, tax_code FROM products WHERE tax_code IS NULL",
               why: "Products that have no tax code yet", createdAt: Date())
    }

    static func invoices(_ project: RowID, minutes: Double) -> Lookup {
        var lookup = lookups(project, request: "chat")[1]
        lookup.why = "Unpaid invoices whose due date the job would change"
        lookup.createdAt = Date().addingTimeInterval(-minutes * 60)
        return lookup
    }
}

/// Every state of the database screens, for looking at.
@MainActor
enum DatabasePictures {
    static func views(_ model: AppModel, _ ids: DemoData.Ids) -> [(String, AnyView)] {
        let link = DatabasePreview.link(ids.portal), lookups = DatabasePreview.lookups(ids.portal, request: ids.report)
        let findings = DatabaseFindings(DatabasePreview.findings, lookups: lookups)
        var again = LookedAgain(at: Date())
        again.differences = model.databasePreview?.differences(of: ids.report) ?? []
        func report(width: CGFloat, height: CGFloat, again: LookedAgain = LookedAgain(), wanted: String? = nil) -> AnyView {
            AnyView(ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    ReportPart(title: "In the database now", note: "What the app's look-ups brought back. It only reads.") {
                        DatabaseNow(findings: findings, link: link, again: again, wanted: wanted)
                    }
                    ReportPart(title: "In the database now") { DatabaseMissing(reason: .notConnected("PostgreSQL")) {} }
                }.padding(.horizontal, 36)
            }.frame(width: width, height: height).background(Theme.window))
        }
        return [
            ("db-ask", AnyView(Ask(guesses: [DatabasePreview.guess]))),
            ("db-ask-problem", AnyView(Ask(guesses: [DatabasePreview.guess], problem: "The server at db.example.com didn't accept the password of orders_app. Check it, or ask for a new one.",
                                           text: "postgresql://orders_app:not-a-real-one@db.example.com:5432/orders?sslmode=require", isShown: true, usesSSH: true))),
            ("db-connecting", AnyView(Ask(guesses: [DatabasePreview.guess], phase: .connecting, text: "postgresql://orders_app:not-a-real-one@db.example.com/orders"))),
            ("db-unsupported", AnyView(Ask(guesses: [DatabaseGuess(kind: nil, name: "SQL Server", seenIn: ["appsettings.json"])]))),
            ("db-connected-write", AnyView(Ask(guesses: [], phase: .connected(DatabasePreview.link(ids.portal, canWrite: true), script: DatabasePreview.script)))),
            ("db-connected-look", AnyView(Ask(guesses: [], phase: .connected(link, script: ""), canLookAgain: true))),
            ("db-ask-dark", AnyView(Ask(guesses: [DatabasePreview.guess], text: "postgresql://hidden", usesSSH: true).preferredColorScheme(.dark))),
            ("db-report", report(width: 1048, height: 900)),
            ("db-report-dark", AnyView(report(width: 1048, height: 900).preferredColorScheme(.dark))),
            ("db-report-again", report(width: 1048, height: 980, again: again)),
            ("db-report-narrow", report(width: 668, height: 980, wanted: "L3")),
            ("db-settings", AnyView(Settings(link: DatabasePreview.link(ids.portal, canWrite: true)).frame(width: 1000, height: 900))),
            ("db-settings-problem", AnyView(Settings(link: DatabasePreview.link(ids.portal, problem: "The server at db.example.com can't be reached. If it needs a VPN, turn that on and test again."), isTesting: true)
                .frame(width: 668, height: 900))),
            ("db-rows", AnyView(Rows(lookups: lookups + [DatabasePreview.waiting(ids.portal, request: ids.report)]).frame(width: 780, height: 940)))
        ]
    }

    private struct Ask: View {
        let guesses: [DatabaseGuess]
        var phase = ConnectDatabaseForm.Phase.asking
        var problem: String?
        @State var text = ""
        @State var isShown = false
        @State var usesSSH = false
        var canLookAgain = false
        @State private var host = ""
        init(guesses: [DatabaseGuess], phase: ConnectDatabaseForm.Phase = .asking, problem: String? = nil, text: String = "", isShown: Bool = false,
             usesSSH: Bool = false, canLookAgain: Bool = false) {
            self.guesses = guesses
            self.phase = phase
            self.problem = problem
            self.canLookAgain = canLookAgain
            _text = State(initialValue: text)
            _isShown = State(initialValue: isShown)
            _usesSSH = State(initialValue: usesSSH)
        }
        var body: some View {
            ConnectDatabaseForm(project: "Orders Portal", guesses: guesses, subscription: "Claude", canLookAgain: canLookAgain, phase: phase, problem: problem,
                                text: $text, isShown: $isShown, sshHost: $host, usesSSH: $usesSSH)
        }
    }

    private struct Settings: View {
        let link: DatabaseLink
        var isTesting = false
        var body: some View {
            ScreenScroll(maxWidth: 1000) {
                SettingsSection(title: "Database", note: "The app looks things up in it by itself, and only reads.") {
                    ConnectedDatabase(link: link, script: DatabasePreview.script, isTesting: isTesting, test: {}, change: {}, disconnect: {}, hide: { _ in })
                }
                SettingsSection(title: "Database", note: "Not connected") { NoDatabase(project: "Orders Portal", guesses: [DatabasePreview.guess], isDeclined: false) {} }
                SettingsSection(title: "Database", note: "Declined") { NoDatabase(project: "HR App", guesses: [], isDeclined: true) {} }
            }
        }
    }

    private struct Rows: View {
        let lookups: [Lookup]
        var body: some View {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(lookups) { LookupRow(lookup: $0, isOpen: ["L1", "L4"].contains($0.label)) }
                    LookupHistory(lookups: lookups)
                }.padding(28)
            }.background(Theme.window)
        }
    }
}
