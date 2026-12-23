import Foundation

enum CSV {
    static func parse(_ text: String, separator: Character = ",") -> [[String]] {
        var rows: [[String]] = [], row: [String] = [], field = "", isQuoted = false
        var characters = Array(text.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\r", with: "\n"))
        if characters.last != "\n" { characters.append("\n") }
        var index = 0
        while index < characters.count {
            let character = characters[index]
            if isQuoted {
                if character == "\"" {
                    if index + 1 < characters.count, characters[index + 1] == "\"" { field.append("\""); index += 1 } else { isQuoted = false }
                } else { field.append(character) }
            } else if character == "\"" && field.isEmpty {
                isQuoted = true
            } else if character == separator {
                row.append(field); field = ""
            } else if character == "\n" {
                row.append(field); field = ""
                if !(row.count == 1 && row[0].isEmpty) { rows.append(row) }
                row = []
            } else { field.append(character) }
            index += 1
        }
        return rows
    }

    static func write(_ rows: [[String]]) -> String {
        rows.map { row in
            row.map { $0.contains(where: { ",\"\n".contains($0) }) ? "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"" : $0 }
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

    static func read(_ file: URL) throws -> [Sheet] {
        guard let book = part("xl/workbook.xml", of: file) else {
            throw AssistantError("This Excel file couldn't be opened. Save it again as .xlsx, or use CSV.")
        }
        let sheets = XMLRows.parse(book).filter { $0.name == "sheet" }
        let links = Dictionary((part("xl/_rels/workbook.xml.rels", of: file).map(XMLRows.parse) ?? []).compactMap { element in
            element.attributes["Id"].flatMap { id in element.attributes["Target"].map { (id, $0) } }
        }, uniquingKeysWith: { first, _ in first })
        let shared = part("xl/sharedStrings.xml", of: file).map { SheetReader.sharedStrings($0) } ?? []
        let dateStyles = part("xl/styles.xml", of: file).map(SheetReader.dateStyles) ?? []
        return try sheets.prefix(20).compactMap { sheet in
            guard let id = sheet.attributes["r:id"], let target = links[id] else { return nil }
            let path = target.hasPrefix("/") ? String(target.dropFirst()) : "xl/\(target)"
            guard let data = part(path, of: file) else { return nil }
            let rows = SheetReader.rows(data, shared: shared, dateStyles: dateStyles)
            guard rows.count <= 50_000 else { throw AssistantError("This sheet has over 50,000 rows. Send only the rows that matter.") }
            return rows.isEmpty ? nil : Sheet(name: sheet.attributes["name"] ?? "Sheet", rows: rows)
        }
    }

    private static func part(_ name: String, of file: URL) -> Data? {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/unzip")
        // Square brackets are patterns to unzip. No part we read has any.
        process.arguments = ["-p", file.path, name]
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        // Stops reading at 200 MB, so a file made to grow without end can't fill the memory.
        let data = (try? pipe.fileHandleForReading.read(upToCount: 200_000_000)) ?? Data()
        if process.isRunning && data.count >= 200_000_000 { process.terminate() }
        process.waitUntilExit()
        return data.isEmpty ? nil : data
    }
}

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
        elements.append(Element(name: name, attributes: attributes))
    }
}

private final class SheetReader: NSObject, XMLParserDelegate {
    private var strings: [String] = [], rows: [[String]] = [], row: [String] = []
    private var text = "", isReading = false, type = "", style = 0, column = 0
    private var shared: [String] = [], dateStyles: Set<Int> = []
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
    static func rows(_ data: Data, shared: [String], dateStyles: Set<Int>) -> [[String]] {
        let reader = SheetReader()
        reader.shared = shared; reader.dateStyles = dateStyles
        run(data, reader)
        while reader.rows.last?.allSatisfy(\.isEmpty) == true { reader.rows.removeLast() }
        return reader.rows
    }
    /// The cell styles that show a number as a date.
    static func dateStyles(_ data: Data) -> Set<Int> {
        var custom: Set<Int> = Set(14...17).union([22, 27, 30, 36, 50, 57]), result: Set<Int> = []
        let elements = XMLRows.parse(data)
        for element in elements where element.name == "numFmt" {
            let code = (element.attributes["formatCode"] ?? "").lowercased()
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
        switch name {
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
        case "v", "t": isReading = !isPhonetic; if name == "v" || type == "inlineStr" { text = "" }
        default: break
        }
    }
    func parser(_ parser: XMLParser, foundCharacters string: String) {
        guard isReading else { return }
        if isSharedStrings { current += string } else { text += string }
    }
    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        switch name {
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
            guard dateStyles.contains(style), let days = Double(text), days > 0, days < 2_958_466 else { return text }
            let date = Date(timeIntervalSince1970: (days - 25569) * 86400)
            let hasTime = days.truncatingRemainder(dividingBy: 1) > 0.00001
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "en_US_POSIX")
            formatter.timeZone = TimeZone(identifier: "UTC")
            formatter.dateFormat = hasTime ? "yyyy-MM-dd HH:mm" : "yyyy-MM-dd"
            return formatter.string(from: date)
        default: return text
        }
    }
    /// "BC12" is column 54, counting from 0.
    private static func column(_ reference: String) -> Int {
        reference.uppercased().unicodeScalars.prefix { ("A"..."Z").contains($0) }
            .reduce(0) { min($0, 100_000) * 26 + Int($1.value) - 64 } - 1
    }
}
