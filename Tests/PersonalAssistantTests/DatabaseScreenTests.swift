import AppKit
import SwiftUI
import XCTest
@testable import AssistantCore
@testable import PersonalAssistant

/// A window once ended the app by asking for another size while it was drawn, so what these screens ask for is fixed and tested.
@MainActor
final class DatabaseScreenTests: AssistantTestCase {
    private func find<Found: NSView>(_ type: Found.Type, in view: NSView?) -> Found? {
        (view as? Found) ?? view?.subviews.lazy.compactMap { self.find(type, in: $0) }.first
    }
    private func show(_ view: some View, width: CGFloat, height: CGFloat) -> NSWindow {
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: width, height: height), styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFrontRegardless()
        return window
    }
    private func lookup(columns: Int, rows: Int) -> Lookup {
        Lookup(id: "l", label: "L1", projectID: "p", stage: .investigate, sql: "SELECT *", why: "", state: .done, columns: (0..<columns).map { "column_\($0)" },
               rows: (0..<rows).map { row in (0..<columns).map { "\(row) जिन ऑर्डर का इनवॉइस बन चुका है उनकी तारीख \($0)" } }, createdAt: Date())
    }
    private func form(_ phase: ConnectDatabaseForm.Phase, problem: String? = nil) -> some View {
        ConnectDatabaseForm(project: String(repeating: "A long project name ", count: 20), guesses: [], subscription: "Claude", phase: phase, problem: problem,
                            text: .constant(String(repeating: "x", count: 4000)), isShown: .constant(true), sshHost: .constant(""), usesSSH: .constant(true))
    }

    func testTheSheetIsAlwaysTheSameSize() {
        let link = DatabaseLink(projectID: "p", kind: .postgres, host: String(repeating: "long.", count: 40), database: "orders", canWrite: true)
        let script = String(repeating: "GRANT SELECT ON ALL TABLES IN SCHEMA public TO reader;\n", count: 60)
        for phase in [ConnectDatabaseForm.Phase.asking, .connecting, .stopping, .connected(link, script: script)] {
            let host = NSHostingController(rootView: form(phase, problem: String(repeating: "It didn't work. ", count: 60)))
            for room in [CGSize(width: 400, height: 300), CGSize(width: 3000, height: 3000)] { XCTAssertEqual(host.sizeThatFits(in: room), ConnectDatabaseForm.size) }
        }
    }

    func testAWideTableStaysInItsRoom() async throws {
        let wide = lookup(columns: 60, rows: 50)
        let host = NSHostingController(rootView: LookupTable(content: .init(wide)))
        for width in [320.0, 640, 1400] { XCTAssertEqual(host.sizeThatFits(in: CGSize(width: width, height: 5000)).width, width) }

        let window = show(VStack(spacing: 0) { LookupTable(content: .init(wide)); Spacer(minLength: 0) }, width: 500, height: 400)
        defer { window.close() }
        var table: NSTableView?
        await eventually("There's no table") { table = find(NSTableView.self, in: window.contentView); return table?.numberOfRows == 50 }
        let scroll = try XCTUnwrap(table?.enclosingScrollView)
        await eventually("It isn't as wide as the page") { scroll.frame.width == 500 }
        XCTAssertGreaterThan(try XCTUnwrap(table).frame.width, 5000, "The rest is reached by scrolling")
        XCTAssertLessThan(scroll.frame.height, 270)
        XCTAssertEqual(window.frame.width, 500)
        XCTAssertNotNil(table?.headerView)
    }

    func testAFewRowsNeedNoScrolling() async throws {
        let window = show(VStack(spacing: 0) { LookupTable(content: .init(lookup(columns: 1, rows: 3))); Spacer(minLength: 0) }, width: 600, height: 400)
        defer { window.close() }
        var table: NSTableView?
        await eventually("There's no table") { table = find(NSTableView.self, in: window.contentView); return table?.numberOfRows == 3 && table?.enclosingScrollView?.frame.width == 600 }
        let scroll = try XCTUnwrap(table?.enclosingScrollView)
        scroll.tile()
        XCTAssertTrue(scroll.verticalScroller?.isHidden ?? true)
        XCTAssertTrue(scroll.horizontalScroller?.isHidden ?? true)
    }

    func testTheStringIsHiddenAndLeavesNoTrace() async throws {
        let box = SecretTyping(), window = show(SecretHost(box: box), width: 420, height: 100)
        defer { window.close() }
        var pair: SecretFieldPair?
        await eventually("There's no field") { pair = find(SecretFieldPair.self, in: window.contentView); return pair?.fields.first?.currentEditor() != nil }
        let fields = try XCTUnwrap(pair).fields
        XCTAssertTrue(fields[0] is NSSecureTextField)
        XCTAssertTrue(fields[1].isHidden)
        let editor = try XCTUnwrap(fields[0].currentEditor() as? NSTextView)
        editor.insertText("postgresql://a:b@c/d", replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertEqual(box.text, "postgresql://a:b@c/d")
        XCTAssertFalse(editor.allowsUndo)

        box.isShown = true
        await eventually("Show did nothing") { !fields[1].isHidden && fields[1].stringValue == box.text }
        XCTAssertEqual(fields[0].stringValue, "", "The field out of sight holds nothing")
        let plain = try XCTUnwrap(fields[1].currentEditor() as? NSTextView, "The cursor goes along")
        XCTAssertFalse(plain.allowsUndo)
        plain.doCommand(by: #selector(NSResponder.insertNewline(_:)))
        XCTAssertEqual(box.sent, 1)

        box.text = ""
        await eventually("The text stayed") { fields[1].stringValue.isEmpty }
        pair?.clear()
        XCTAssertTrue(fields.allSatisfy(\.stringValue.isEmpty))
    }

    func testAnItemOpensTheSheetAndHoldsUpNoRequest() throws {
        let ids = try DemoData.fill(assistant), model = AppModel(assistant: assistant)
        try assistant.store.open(AttentionItem(id: "db", requestID: ids.preparing, projectID: ids.hr, kind: .database, need: "Connect the database", why: "Seen in composer.json",
                                               blocksWork: false, payload: "{}", dedupeKey: "database", createdAt: Date()))
        model.refresh()
        XCTAssertTrue(model.working.contains { $0.id == ids.preparing }, "It doesn't wait for the database")
        let row = try XCTUnwrap(HomePage(model, project: nil).waiting.first { $0.id == "db" })
        XCTAssertEqual(row.title, "Connect the database")
        guard case .database(ids.hr) = row.action else { return XCTFail("It has no Connect button") }
        model.open(row.item)
        XCTAssertEqual(model.askingDatabase, DatabaseAsk(project: ids.hr))
        XCTAssertEqual(model.screen, .home)

        // With one that's connected, the item is about a problem.
        model.askingDatabase = nil
        try assistant.store.save(DatabaseLink(projectID: ids.hr, kind: .mysql, host: "db.example.com", port: 3306, database: "hr", problem: "Nothing answers."))
        model.open(row.item)
        XCTAssertNil(model.askingDatabase)
        XCTAssertEqual(model.screen, .projectSettings(ids.hr))
    }

    func testTheReportSaysWhenNobodyLooked() throws {
        let ids = try DemoData.fill(assistant)
        var details = try XCTUnwrap(RequestDetails.load(ids.report, from: assistant.store, items: []))
        details.reports[details.reports.count - 1].body.data = nil
        let guess = DatabaseGuess(kind: .postgres, name: "PostgreSQL", seenIn: ["package.json"]), other = DatabaseGuess(kind: nil, name: "Oracle", seenIn: ["pom.xml"])
        XCTAssertNil(DatabasePartState.of(details, guesses: [], isDeclined: false))
        XCTAssertNil(DatabasePartState.of(details, guesses: [other], isDeclined: false), "One that can't be read isn't offered")
        XCTAssertNil(DatabasePartState.of(details, guesses: [guess], isDeclined: true))
        XCTAssertEqual(DatabasePartState.of(details, guesses: [guess], isDeclined: false), .missing(.notConnected("PostgreSQL")))
        details.databaseLink = DatabaseLink(projectID: ids.portal, kind: .postgres, database: "orders")
        XCTAssertEqual(DatabasePartState.of(details, guesses: [guess], isDeclined: false), .missing(.notLookedAt))
        details.lookups = [lookup(columns: 1, rows: 1)]
        guard case .findings(let found)? = DatabasePartState.of(details, guesses: [], isDeclined: false) else { return XCTFail("The look-up isn't shown") }
        XCTAssertEqual(found.others.count, 1)
    }

    func testTheScreensShowWhatIsSavedAndNothingElse() throws {
        let model = AppModel(assistant: assistant), project = newID()
        try assistant.store.save(Project(id: project, name: "Orders Portal"))
        XCTAssertNil(model.databaseLink(of: project))
        XCTAssertFalse(model.isDatabaseDeclined(project))
        XCTAssertEqual(model.lookups(ofRequest: project), [])

        let ids = try DemoData.fill(assistant)
        XCTAssertEqual(model.databaseLink(of: ids.portal)?.database, "orders_portal")
        XCTAssertEqual(model.lookups(ofRequest: ids.report).map(\.label), ["L1", "L2", "L3"])
        XCTAssertEqual(model.lookups(ofChat: ids.chat).map(\.label), ["L1"])
        XCTAssertNil(model.databaseLink(of: ids.hr))
    }
}

@Observable private final class SecretTyping {
    var text = ""
    var isShown = false
    var sent = 0
}
private struct SecretHost: View {
    @Bindable var box: SecretTyping
    var body: some View {
        SecretField(label: "Connection string", prompt: "Paste it here", text: $box.text, isShown: $box.isShown, onSubmit: { box.sent += 1 }).frame(width: 400)
    }
}
