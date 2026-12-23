@testable import AssistantCore
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import XCTest

final class CSVTests: XCTestCase {
    func testReading() {
        XCTAssertEqual(CSV.parse("a,b\n1,2\n"), [["a", "b"], ["1", "2"]])
        XCTAssertEqual(CSV.parse("a,b\r\n1,2"), [["a", "b"], ["1", "2"]])
        XCTAssertEqual(CSV.parse("a\rb"), [["a"], ["b"]])
        XCTAssertEqual(CSV.parse("\"x, y\",\"say \"\"hi\"\"\",\"two\r\nlines\"\n"), [["x, y", "say \"hi\"", "two\nlines"]])
        XCTAssertEqual(CSV.parse("a,,\n\n,b\n"), [["a", "", ""], ["", "b"]])
        XCTAssertEqual(CSV.parse("5\" pipe,x"), [["5\" pipe", "x"]], "A quote inside a word is only a quote")
        XCTAssertEqual(CSV.parse("a,\"never closed\nb"), [["a", "never closed\nb"]])
        XCTAssertEqual(CSV.parse("a\tb,c", separator: "\t"), [["a", "b,c"]])
        XCTAssertEqual(CSV.parse(""), [])
        XCTAssertEqual(CSV.parse("क,ख\n"), [["क", "ख"]])
    }
    func testALargeFileIsReadQuickly() {
        let began = Date()
        XCTAssertEqual(CSV.parse(String(repeating: "1042,\"Supplier, one\",2027-01-15,open\r\n", count: 300_000)).count, 300_000)
        XCTAssertLessThan(Date().timeIntervalSince(began), 8)
    }
    func testWritingGivesTheSameBack() {
        let rows = [["plain", "with, comma", "with \"quotes\"", "two\nlines", "", " spaces "], ["=1+1", "हिन्दी", "'", ";", "\t", "0012"]]
        XCTAssertEqual(CSV.parse(CSV.write(rows)), rows)
    }
    func testDescribing() {
        XCTAssertEqual(CSV.describe([["a", "b"], ["1", "2"], ["3"]]), "2 rows, 2 columns")
        XCTAssertEqual(CSV.describe([["a"], ["1"]]), "1 row, 1 column")
        XCTAssertEqual(CSV.describe([]), "0 rows, 0 columns")
    }
}

final class IntakeTests: AppTestCase {
    private func file(_ name: String, _ data: Data) throws -> URL {
        let url = app.base.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }
    private func add(_ name: String, _ data: Data) async throws -> (Source, String) {
        let id = try app.assistant.saveDraft(nil, text: "", project: nil, sender: "", channel: "", receivedAt: nil)
        try app.assistant.addFile(file(name, data), to: id)
        let source = try XCTUnwrap(try app.store.sources(of: id).last)
        let copy = try Data(contentsOf: app.assistant.paths.absolute(XCTUnwrap(source.readablePath)))
        XCTAssertEqual(try Data(contentsOf: app.assistant.paths.absolute(XCTUnwrap(source.relativePath))), data, "The original is kept as it came")
        return (source, String(decoding: copy, as: UTF8.self))
    }

    // MARK: Text and tables

    func testTextFiles() async throws {
        var (source, copy) = try await add("orders.csv", Data("\u{FEFF}Order,Date\n1,2\n".utf8))
        XCTAssertEqual(copy, "Order,Date\n1,2\n", "Without the mark Excel puts in front")
        XCTAssertEqual(source.detail, "1 row, 2 columns")
        XCTAssertEqual(source.originalName, "orders.csv")
        (source, copy) = try await add("orders.TSV", Data("Order\tNote\n1\ta, b\n".utf8))
        XCTAssertEqual(copy, "Order,Note\n1,\"a, b\"\n")
        (source, copy) = try await add("unicode.csv", try XCTUnwrap("क,b\n".data(using: .utf16)))
        XCTAssertEqual(copy, "क,b\n")
        (source, copy) = try await add("old.csv", Data([0x63, 0x61, 0x66, 0xE9]))
        XCTAssertEqual(copy, "café")
        (source, copy) = try await add("mail.txt", Data("Hello, there".utf8))
        XCTAssertEqual(source.detail, "Text file")
        XCTAssertEqual(copy, "Hello, there")
    }

    func testFilesThatAreTurnedAway() async throws {
        let id = try app.assistant.saveDraft(nil, text: "x", project: nil, sender: "", channel: "", receivedAt: nil)
        for (name, data, words) in [
            ("old.xls", Data([0xD0, 0xCF]), "old.xls is an old Excel file. Open it in Excel or Numbers and save it as .xlsx or CSV."),
            ("report.pdf", Data("%PDF".utf8), "report.pdf can't be added. Use text, a picture, an .xlsx or a CSV file."),
            ("noending", Data("x".utf8), "noending can't be added. Use text, a picture, an .xlsx or a CSV file."),
            ("fake.png", Data("not a picture".utf8), "fake.png isn't a picture the app can open."),
            ("fake.xlsx", Data("not a zip".utf8), "This Excel file couldn't be opened. Save it again as .xlsx, or use CSV."),
            ("program.csv", Data([0x7F, 0x45, 0, 0, 1]), "program.csv isn't text the app can read."),
            ("big.csv", Data(count: 30_000_001), "big.csv is too large. The limit is 30 MB.")] {
            let found = await problem { try app.assistant.addFile(try file(name, data), to: id) }
            XCTAssertEqual(found, words)
        }
        let gone = await problem { try app.assistant.addFile(app.base.appendingPathComponent("gone.csv"), to: id) }
        XCTAssertEqual(gone, "gone.csv couldn't be read.")
        XCTAssertEqual(try app.store.sources(of: id).count, 1)
    }

    func testPictures() async throws {
        let context = try XCTUnwrap(CGContext(data: nil, width: 3000, height: 1000, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage()), data = NSMutableData()
        let writer = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(writer))
        let project = try await app.addProject(), id = try app.draft(in: project)
        try app.assistant.addFile(file("screen shot.JPG", data as Data), to: id)
        try app.assistant.addImage(data as Data, to: id)
        let sources = try app.store.sources(of: id).filter { $0.kind == .image }
        XCTAssertEqual(sources.map(\.originalName), ["screen shot.JPG", "Pasted picture.png"])
        for source in sources {
            let copy = app.assistant.paths.absolute(try XCTUnwrap(source.readablePath))
            let read = try XCTUnwrap(CGImageSourceCreateWithURL(copy as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetType(read) as String?, "public.png")
            XCTAssertEqual(CGImageSourceCreateImageAtIndex(read, 0, nil)?.width, 2400)
        }
        try app.assistant.removeSource(sources[0], from: id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: app.assistant.paths.absolute(try XCTUnwrap(sources[0].readablePath)).path))
        try await app.assistant.start(id)
        try await app.waitForItem(.brief, of: id)
        XCTAssertEqual(try app.store.runs(of: id).map(\.spec.images.count), [0, 1, 0])
        XCTAssertTrue(app.sent(with: Answers.gatherTask)[0].prompt.contains("came as Pasted picture.png"))
    }

    func testAVoiceNote() async throws {
        let id = try app.draft(in: try await app.addProject())
        try app.assistant.addVoiceNote(file("note.opus", Data([1, 2, 3])), text: "Date badal do", to: id)
        let source = try XCTUnwrap(try app.store.sources(of: id).last)
        XCTAssertEqual(source.kind, .audio)
        XCTAssertNil(source.readablePath)
        try await app.assistant.start(id)
        try await app.waitForItem(.brief, of: id)
        XCTAssertTrue(app.sent[0].prompt.contains("Date badal do"))
    }

    // MARK: Excel

    /// Zips the parts of a workbook the way Excel lays them out.
    private func workbook(_ parts: [String: String]) async throws -> Data {
        let folder = app.base.appendingPathComponent("book-\(newID())"), zip = app.base.appendingPathComponent("\(newID()).zip")
        for (path, text) in parts {
            let part = folder.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: part)
        }
        let made = try await Command.run("/usr/bin/zip", ["-qr", zip.path, "."], folder: folder)
        XCTAssertTrue(made.succeeded, made.errors)
        return try Data(contentsOf: zip)
    }
    private func book(_ sheets: [(String, String)], shared: String = "", styles: String = "", start: String = "") async throws -> Data {
        var list = "", links = ""
        for (index, sheet) in sheets.enumerated() {
            let id = "rId\(index + 1)", place = index == 1 ? "/xl/worksheets" : "worksheets"
            list += "<sheet name=\"\(sheet.0)\" sheetId=\"\(index + 1)\" r:id=\"\(id)\"/>"
            links += "<Relationship Id=\"\(id)\" Target=\"\(place)/sheet\(index + 1).xml\"/>"
        }
        var parts: [String: String] = [:]
        parts["xl/workbook.xml"] = "<workbook xmlns:r=\"r\"><workbookPr\(start)/><sheets>\(list)</sheets></workbook>"
        parts["xl/_rels/workbook.xml.rels"] = "<Relationships>\(links)</Relationships>"
        if !shared.isEmpty { parts["xl/sharedStrings.xml"] = "<sst>\(shared)</sst>" }
        if !styles.isEmpty { parts["xl/styles.xml"] = "<styleSheet>\(styles)</styleSheet>" }
        for (index, sheet) in sheets.enumerated() { parts["xl/worksheets/sheet\(index + 1).xml"] = "<worksheet xmlns:x=\"x\"><sheetData>\(sheet.1)</sheetData></worksheet>" }
        return try await workbook(parts)
    }

    func testAWorkbook() async throws {
        let styles = """
            <numFmts><numFmt numFmtId="164" formatCode="dd\\-mmm\\-yyyy"/><numFmt numFmtId="165" formatCode="0 &quot;added&quot;"/><numFmt numFmtId="166" formatCode="[Red]0.00"/></numFmts>
            <cellStyleXfs><xf numFmtId="14"/></cellStyleXfs>
            <cellXfs><xf numFmtId="0"/><xf numFmtId="14"/><xf numFmtId="164"/><xf numFmtId="165"/><xf numFmtId="22"/><xf numFmtId="166"/></cellXfs>
            """
        let shared = "<si><t>Order</t></si><si><r><t>Deli</t></r><r><t xml:space=\"preserve\">very date</t></r></si><si><t>東京</t><rPh><t>とうきょう</t></rPh></si>"
        let first = """
            <row r="1"><c r="A1" t="s"><v>0</v></c><c r="B1" t="s"><v>1</v></c><c r="D1" t="s"><v>2</v></c></row>
            <row r="3"><c r="A3"><v>1042</v></c><c r="B3" s="1"><v>46402</v></c><c r="C3" s="2"><v>46402</v></c><c r="D3" t="inlineStr"><is><r><t>two </t></r><r><t>parts</t></r></is></c></row>
            <row r="4"><c r="A4" t="b"><v>1</v></c><c r="B4" t="str"><f>A1&amp;"x"</f><v>made, up</v></c><c r="C4" s="3"><v>5</v></c><c r="D4" s="4"><v>46402.520833333336</v></c><c r="E4"><v>0.30000000000000004</v></c><c r="F4" s="5"><v>7</v></c></row>
            <row r="9"><c r="A9"/></row>
            """
        let second = "<row><c t=\"inlineStr\"><is><t>No places given</t></is></c><c><v>2</v></c></row>"
        let (source, copy) = try await add("orders.xlsx", try await book([("To change", first), ("Notes", second)], shared: shared, styles: styles))
        XCTAssertEqual(copy, """
            # Sheet: To change
            Order,Delivery date,,東京

            1042,2027-01-15,2027-01-15,two parts
            TRUE,"made, up",5,2027-01-15 12:30,0.3,7

            # Sheet: Notes
            No places given,2

            """)
        XCTAssertEqual(source.detail, "2 sheets")
    }

    func testDaysFrom1904AndPrefixes() async throws {
        let styles = "<cellXfs><xf numFmtId=\"14\"/></cellXfs>", row = "<x:row r=\"1\"><x:c r=\"A1\"><x:v>44940</x:v></x:c></x:row>"
        let (source, copy) = try await add("mac.xlsx", try await book([("A", row)], styles: styles, start: " date1904=\"1\""))
        XCTAssertEqual(copy, "2027-01-15\n")
        XCTAssertEqual(source.detail, "0 rows, 1 column")
    }

    func testAZipBombIsTurnedAwayQuickly() async throws {
        // 120 MB of spaces zip to about 120 KB.
        let data = try await book([("A", String(repeating: " ", count: 120_000_000))])
        XCTAssertLessThan(data.count, 1_000_000)
        let id = try app.assistant.saveDraft(nil, text: "x", project: nil, sender: "", channel: "", receivedAt: nil), bomb = try file("bomb.xlsx", data), began = Date()
        let words = await problem { try app.assistant.addFile(bomb, to: id) }
        XCTAssertEqual(words, "This Excel file is too large once it's opened. Send only the rows that matter.")
        XCTAssertLessThan(Date().timeIntervalSince(began), 10)
    }

    func testTricksInAWorkbook() async throws {
        let id = try app.assistant.saveDraft(nil, text: "x", project: nil, sender: "", channel: "", receivedAt: nil)
        let entities = "<!DOCTYPE a [<!ENTITY x \"boom\"><!ENTITY y SYSTEM \"file:///etc/hosts\">]><workbook xmlns:r=\"r\"><sheets><sheet name=\"&x;&y;\" r:id=\"1\"/></sheets></workbook>"
        let trick = await problem { try app.assistant.addFile(try file("a.xlsx", try await workbook(["xl/workbook.xml": entities])), to: id) }
        XCTAssertEqual(trick, "This Excel file couldn't be opened. Save it again as .xlsx, or use CSV.")
        let flags = try await workbook([
            "xl/workbook.xml": "<workbook xmlns:r=\"r\"><sheets><sheet name=\"a\" r:id=\"1\"/></sheets></workbook>",
            "xl/_rels/workbook.xml.rels": "<Relationships><Relationship Id=\"1\" Target=\"/-x*\"/></Relationships>"])
        let refused = await problem { try app.assistant.addFile(try file("b.xlsx", flags), to: id) }
        XCTAssertEqual(refused, "This Excel file couldn't be opened. Save it again as .xlsx, or use CSV.")
        let empty = await problem { try app.assistant.addFile(try file("c.xlsx", try await book([("A", "")])), to: id) }
        XCTAssertEqual(empty, "c.xlsx has no rows.")
    }

    // MARK: Splitting and choosing a project

    func testSplittingGivesEachPartItsOwnFiles() async throws {
        let project = try await app.addProject(), id = try app.draft("One and two", in: project)
        try app.assistant.addFile(file("list.csv", Data("a\n1\n".utf8)), to: id)
        let few = await problem { _ = try app.assistant.split(id, into: ["One", "  "]) }
        XCTAssertEqual(few, "Mark at least two parts.")
        let ids = try app.assistant.split(id, into: [" One ", "Two", "Three"])
        XCTAssertEqual(ids.count, 3)
        XCTAssertEqual(ids[0], id)
        XCTAssertEqual(try ids.map { try app.store.sources(of: $0).compactMap(\.text) }, [["One"], ["Two"], ["Three"]])
        XCTAssertEqual(try ids.map { try app.store.request($0)?.projectID }, [project.id, project.id, project.id])
        for id in ids {
            let table = try XCTUnwrap(try app.store.sources(of: id).first { $0.kind == .table })
            XCTAssertTrue(try XCTUnwrap(table.readablePath).contains(id), "In the only folder this request's runs may read")
        }
        try await app.assistant.deleteRequest(id)
        for id in ids.dropFirst() {
            let table = try XCTUnwrap(try app.store.sources(of: id).first { $0.kind == .table })
            XCTAssertTrue(FileManager.default.fileExists(atPath: app.assistant.paths.absolute(try XCTUnwrap(table.readablePath)).path))
        }
        try await app.assistant.start(ids[1])
        let late = await problem { _ = try app.assistant.split(ids[1], into: ["a", "b"]) }
        XCTAssertEqual(late, "Only a request that hasn't started can be split.")
    }

    func testSuggestingAProject() async throws {
        let portal = try await app.addProject(words: "delivery, purchase order\nसप्लायर"), hr = try await app.addProject("HR App", words: "payslip, leave", files: ["a": ""])
        XCTAssertEqual(app.assistant.suggestProject(for: "Purchase order ka delivery date badal do"), portal.id)
        XCTAssertEqual(app.assistant.suggestProject(for: "सप्लायर ने बोला है"), portal.id)
        XCTAssertEqual(app.assistant.suggestProject(for: "The PAYSLIP is wrong"), hr.id)
        XCTAssertEqual(app.assistant.suggestProject(for: "hr app is slow"), hr.id)
        XCTAssertNil(app.assistant.suggestProject(for: "The delivery of the payslip"), "Two equal matches aren't a suggestion")
        XCTAssertNil(app.assistant.suggestProject(for: "The order is wrong"), "Half of a phrase doesn't count")
        XCTAssertNil(app.assistant.suggestProject(for: "  "))
        try app.assistant.setArchived(true, hr.id)
        XCTAssertNil(app.assistant.suggestProject(for: "payslip"))
        XCTAssertTrue(app.sent.isEmpty)
    }
}
