import Foundation

enum CSV {
    /// Works on bytes, because a file of 30 MB would take seconds and a lot of memory letter by letter.
    static func parse(_ text: String, separator: Character = ",") -> [[String]] {
        let bytes = Array(text.utf8), quote = UInt8(ascii: "\""), newLine = UInt8(ascii: "\n"), end = separator.asciiValue ?? UInt8(ascii: ",")
        var rows: [[String]] = [], row: [String] = [], field: [UInt8] = [], isQuoted = false, index = 0
        func endField() {
            row.append(String(decoding: field, as: UTF8.self))
            field.removeAll(keepingCapacity: true)
        }
        func endRow() {
            endField()
            if row != [""] { rows.append(row) }
            row = []
        }
        while index < bytes.count {
            var byte = bytes[index]
            index += 1
            // Every kind of line end becomes one, also inside quotes.
            if byte == UInt8(ascii: "\r") {
                if index < bytes.count, bytes[index] == newLine { index += 1 }
                byte = newLine
            }
            if isQuoted {
                if byte != quote { field.append(byte) } else if index < bytes.count, bytes[index] == quote {
                    field.append(quote)
                    index += 1
                } else { isQuoted = false }
            } else if byte == quote && field.isEmpty { isQuoted = true } else if byte == end { endField() } else if byte == newLine { endRow() } else {
                field.append(byte)
            }
        }
        // A quote that was never closed swallows the rest. What was read is still kept.
        if isQuoted, field.last == newLine { field.removeLast() }
        if isQuoted || !field.isEmpty || !row.isEmpty { endRow() }
        return rows
    }

    static func write(_ rows: [[String]]) -> String {
        rows.map { row in
            row.map { $0.contains(where: { $0 == "," || $0 == "\"" || $0.isNewline }) ? "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" : $0 }
                .joined(separator: ",")
        }.joined(separator: "\n") + "\n"
    }

    /// "12 rows, 4 columns", leaving out the heading row.
    static func describe(_ rows: [[String]]) -> String {
        let count = max(0, rows.count - 1), columns = rows.map(\.count).max() ?? 0
        return "\(count) row\(count == 1 ? "" : "s"), \(columns) column\(columns == 1 ? "" : "s")"
    }
}

/// Reads the values in an .xlsx file, which is a zip of XML files. macOS's own unzip opens it.
enum Workbook {
    struct Sheet { var name: String; var rows: [[String]] }

    static let largestPart = 60_000_000
    private static let unreadable = AssistantError("This Excel file couldn't be opened. Save it again as .xlsx, or use CSV.")

    static func read(_ file: URL) throws -> [Sheet] {
        guard let book = try part("xl/workbook.xml", of: file) else { throw unreadable }
        let elements = XMLRows.parse(book)
        // Files from old versions of Excel for Mac count days from 1904.
        let startsIn1904 = elements.contains { $0.name == "workbookPr" && ["1", "true"].contains($0.attributes["date1904"] ?? "") }
        let links = Dictionary((try part("xl/_rels/workbook.xml.rels", of: file).map(XMLRows.parse) ?? []).compactMap { element in
            element.attributes["Id"].flatMap { id in element.attributes["Target"].map { (id, $0) } }
        }, uniquingKeysWith: { first, _ in first })
        let shared = try part("xl/sharedStrings.xml", of: file).map { SheetReader.sharedStrings($0) } ?? []
        let dateStyles = try part("xl/styles.xml", of: file).map(SheetReader.dateStyles) ?? []
        return try elements.filter { $0.name == "sheet" }.prefix(20).compactMap { sheet in
            guard let id = sheet.attributes.first(where: { $0.key.hasSuffix(":id") })?.value, let target = links[id] else { return nil }
            guard let data = try part(target.hasPrefix("/") ? String(target.dropFirst()) : "xl/\(target)", of: file) else { return nil }
            let rows = SheetReader.rows(data, shared: shared, dateStyles: dateStyles, startsIn1904: startsIn1904)
            guard rows.count <= 50_000 else { throw AssistantError("This sheet has over 50,000 rows. Send only the rows that matter.") }
            return rows.isEmpty ? nil : Sheet(name: sheet.attributes["name"] ?? "Sheet", rows: rows)
        }
    }

    /// One file from the zip. Nil when there's none with that name.
    private static func part(_ name: String, of file: URL) throws -> Data? {
        // These mean something to unzip. Excel never uses them in a name.
        guard !name.hasPrefix("-"), !name.contains(where: { "*?[]\\".contains($0) }) else { throw unreadable }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        process.arguments = ["-p", file.path, name]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { throw unreadable }
        // A small zip can unpack to something enormous, so reading stops at a limit and so does unzip.
        let data = (try? pipe.fileHandleForReading.read(upToCount: largestPart + 1)) ?? Data()
        let isTooLarge = data.count > largestPart
        if isTooLarge { process.terminate() }
        try? pipe.fileHandleForReading.close()
        process.waitUntilExit()
        if isTooLarge { throw AssistantError("This Excel file is too large once it's opened. Send only the rows that matter.") }
        // Excel never writes one, and it can be used to blow up the text or to point at other files.
        if data.prefix(4096).range(of: Data("<!DOCTYPE".utf8)) != nil { throw unreadable }
        return data.isEmpty ? nil : data
    }
}

/// The name without its prefix. Some programs write x:row where Excel writes row.
private func plainName(_ name: String) -> String { name.split(separator: ":").last.map(String.init) ?? name }

private final class XMLRows: NSObject, XMLParserDelegate {
    struct Element { var name: String; var attributes: [String: String] }
    private var elements: [Element] = []
    static func parse(_ data: Data) -> [Element] {
        let reader = XMLRows(), parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        parser.parse()
        return reader.elements
    }
    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        elements.append(Element(name: plainName(name), attributes: attributes))
    }
}

private final class SheetReader: NSObject, XMLParserDelegate {
    private var strings: [String] = [], rows: [[String]] = [], row: [String] = []
    private var text = "", isReading = false, type = "", style = 0, column = 0
    private var shared: [String] = [], dateStyles: Set<Int> = [], firstDay = 25569.0
    private var isSharedStrings = false, current = "", isPhonetic = false

    private static func run(_ data: Data, _ reader: SheetReader) {
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        parser.parse()
    }
    static func sharedStrings(_ data: Data) -> [String] {
        let reader = SheetReader()
        reader.isSharedStrings = true
        run(data, reader)
        return reader.strings
    }
    static func rows(_ data: Data, shared: [String], dateStyles: Set<Int>, startsIn1904: Bool) -> [[String]] {
        let reader = SheetReader()
        reader.shared = shared; reader.dateStyles = dateStyles
        if startsIn1904 { reader.firstDay -= 1462 }
        run(data, reader)
        while reader.rows.last?.allSatisfy(\.isEmpty) == true { reader.rows.removeLast() }
        return reader.rows
    }
    /// The cell styles that show a number as a date.
    static func dateStyles(_ data: Data) -> Set<Int> {
        var custom: Set<Int> = Set(14...17).union([22, 27, 30, 36, 50, 57]), result: Set<Int> = []
        let elements = XMLRows.parse(data)
        for element in elements where element.name == "numFmt" {
            // Words in quotes and colours in brackets aren't part of the date.
            let code = (element.attributes["formatCode"] ?? "").lowercased().replacing(/"[^"]*"|\[[^\]]*\]/, with: "")
            if let id = element.attributes["numFmtId"].flatMap(Int.init), code.contains("yy") || code.contains("d/m") || code.contains("dd") {
                custom.insert(id)
            }
        }
        guard let start = elements.firstIndex(where: { $0.name == "cellXfs" }) else { return [] }
        var index = 0
        for element in elements[(start + 1)...] {
            if element.name == "cellStyles" || element.name == "dxfs" { break }
            guard element.name == "xf" else { continue }
            if element.attributes["numFmtId"].flatMap(Int.init).map(custom.contains) == true { result.insert(index) }
            index += 1
        }
        return result
    }

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?,
                attributes: [String: String] = [:]) {
        switch plainName(name) {
        case "row":
            // Empty rows are left out of the file, so the gap is put back to keep the shape.
            if let number = attributes["r"].flatMap(Int.init), number - 1 > rows.count, number - rows.count < 1000 {
                rows += Array(repeating: [], count: number - 1 - rows.count)
            }
            row = []
        case "c":
            type = attributes["t"] ?? ""
            style = attributes["s"].flatMap(Int.init) ?? 0
            column = attributes["r"].map(Self.column) ?? row.count
            text = ""
        case "si": current = ""
        case "rPh": isPhonetic = true
        // A cell with mixed styles has several pieces of text, which belong together.
        case "v", "t": isReading = !isPhonetic
        default: break
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard isReading else { return }
        if isSharedStrings { current += string } else { text += string }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch plainName(name) {
        case "v", "t": isReading = false
        case "rPh": isPhonetic = false
        case "si": strings.append(current)
        case "c":
            guard column < 2000 else { return }
            while row.count < column { row.append("") }
            row.append(value())
        case "row": rows.append(row)
        default: break
        }
    }

    private func value() -> String {
        switch type {
        case "s": return Int(text).flatMap { shared.indices.contains($0) ? shared[$0] : nil } ?? ""
        case "b": return text == "1" ? "TRUE" : text.isEmpty ? "" : "FALSE"
        case "", "n":
            guard let number = Double(text) else { return text }
            guard dateStyles.contains(style), number > 0, number < 2_958_466 else { return Self.plain(number, text) }
            // Rounded, because 12:30 is saved as a fraction that comes out a hair before it.
            let date = Date(timeIntervalSince1970: ((number - firstDay) * 86400).rounded())
            let hasTime = number.truncatingRemainder(dividingBy: 1) > 0.00001
            return (hasTime ? dayAndTime : day).string(from: date)
        default: return text
        }
    }

    /// Excel saves 0.1 + 0.2 as 0.30000000000000004 and shows 0.3.
    private static func plain(_ number: Double, _ text: String) -> String {
        guard text.count > 15, abs(number) < 1e15 else { return text }
        let short = String(format: "%.15g", number)
        return short.contains("e") ? text : short
    }
    private lazy var day = Self.formatter("yyyy-MM-dd")
    private lazy var dayAndTime = Self.formatter("yyyy-MM-dd HH:mm")
    private static func formatter(_ format: String) -> DateFormatter {
        let result = DateFormatter()
        result.locale = Locale(identifier: "en_US_POSIX")
        result.timeZone = TimeZone(identifier: "UTC")
        result.dateFormat = format
        return result
    }

    /// "BC12" is column 54, counting from 0.
    private static func column(_ reference: String) -> Int {
        reference.uppercased().unicodeScalars.prefix { ("A"..."Z").contains($0) }
            .reduce(0) { min($0, 100_000) * 26 + Int($1.value) - 64 } - 1
    }
}
