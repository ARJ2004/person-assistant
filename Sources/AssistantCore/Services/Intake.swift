import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Saves what a client sent. The original is kept as it came, outside every project folder, with a copy the
/// engine can read where the original isn't one.
struct Intake: Sendable {
    let store: Store
    let paths: AppPaths
    static let largestFile = 30_000_000

    func addText(_ text: String, to request: RowID) throws {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        try store.insert(Source(id: newID(), kind: .text, text: trimmed, sha256: sha256(Data(trimmed.utf8)), detail: "Pasted text",
                                createdAt: Date()), for: request)
    }

    /// Files first, then the row: a crash can leave a stray file, never a row that points to nothing.
    func addFile(_ url: URL, to request: RowID) throws {
        let name = url.lastPathComponent
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        guard size <= Self.largestFile else { throw AssistantError("\(name) is too large. The limit is 30 MB.") }
        guard let data = try? Data(contentsOf: url) else { throw AssistantError("\(name) couldn't be read.") }
        try addData(data, name: name, to: request)
    }

    func addData(_ data: Data, name: String, to request: RowID) throws {
        let id = newID()
        let ending = (name as NSString).pathExtension.lowercased()
        let safeName = "\(id.prefix(8)).\(ending.filter { $0.isLetter || $0.isNumber })"
        let original = paths.originals(of: request).appendingPathComponent(safeName)
        let material = paths.material(of: request)

        let kind: SourceKind, copy: URL, copyData: Data, detail: String
        switch ending {
        case "csv", "tsv", "txt":
            guard let text = Self.text(from: data) else { throw AssistantError("\(name) isn't text the app can read.") }
            kind = .table
            if ending == "txt" {
                (copyData, detail) = (Data(text.utf8), "Text file")
            } else {
                let rows = CSV.parse(text, separator: ending == "tsv" ? "\t" : ",")
                (copyData, detail) = (Data((ending == "tsv" ? CSV.write(rows) : text).utf8), CSV.describe(rows))
            }
            copy = material.appendingPathComponent("\(id.prefix(8)).\(ending == "txt" ? "txt" : "csv")")
        case "xlsx", "xlsm":
            let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("pa-\(id).xlsx")
            try AppPaths.writePrivate(data, to: scratch)
            defer { try? FileManager.default.removeItem(at: scratch) }
            let sheets = try Workbook.read(scratch)
            guard !sheets.isEmpty else { throw AssistantError("\(name) has no rows.") }
            let text = sheets.map { sheet in
                (sheets.count > 1 ? "# Sheet: \(sheet.name)\n" : "") + CSV.write(sheet.rows)
            }.joined(separator: "\n")
            (kind, copyData) = (.table, Data(text.utf8))
            copy = material.appendingPathComponent("\(id.prefix(8)).csv")
            detail = sheets.count == 1 ? CSV.describe(sheets[0].rows) : "\(sheets.count) sheets"
        case "xls":
            throw AssistantError("\(name) is an old Excel file. Open it in Excel or Numbers and save it as .xlsx or CSV.")
        case "png", "jpg", "jpeg", "heic", "tiff", "tif", "gif", "webp", "bmp":
            guard let png = Self.png(from: data) else { throw AssistantError("\(name) isn't a picture the app can open.") }
            (kind, copyData, detail) = (.image, png, "Picture")
            copy = material.appendingPathComponent("\(id.prefix(8)).png")
        default:
            throw AssistantError("\(name) can't be added. Use text, a picture, an .xlsx or a CSV file.")
        }
        try AppPaths.writePrivate(data, to: original)
        try AppPaths.writePrivate(copyData, to: copy)
        try store.insert(Source(
            id: id, kind: kind, originalName: name, relativePath: paths.relative(original), readablePath: paths.relative(copy),
            sha256: sha256(data), detail: detail, createdAt: Date()), for: request)
    }

    /// Excel saves "Unicode text" as UTF-16, and puts a mark in front of UTF-8 that would end up in the first heading.
    private static func text(from data: Data) -> String? {
        if data.starts(with: [0xFF, 0xFE]) || data.starts(with: [0xFE, 0xFF]) { return String(data: data, encoding: .utf16) }
        guard !data.prefix(4096).contains(0) else { return nil }
        let text = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .isoLatin1)
        return text.map { $0.unicodeScalars.first == "\u{FEFF}" ? String($0.unicodeScalars.dropFirst()) : $0 }
    }

    /// Words from a voice note, with the audio kept beside them.
    func addVoiceNote(_ audio: URL, text: String, to request: RowID) throws {
        let id = newID()
        guard let data = try? Data(contentsOf: audio), data.count <= Self.largestFile else {
            throw AssistantError("\(audio.lastPathComponent) couldn't be read, or it's over 30 MB.")
        }
        let original = paths.originals(of: request).appendingPathComponent("\(id.prefix(8)).\(audio.pathExtension.lowercased())")
        try AppPaths.writePrivate(data, to: original)
        try store.insert(Source(
            id: id, kind: .audio, originalName: audio.lastPathComponent, text: text, relativePath: paths.relative(original),
            sha256: sha256(data), detail: "Voice note, turned into text on this Mac", createdAt: Date()), for: request)
    }

    private func copyFile(_ source: Source, to request: RowID) throws {
        var copy = source
        copy.id = newID()
        func place(_ path: String, in folder: URL) throws -> String {
            let from = paths.absolute(path)
            let to = folder.appendingPathComponent("\(copy.id.prefix(8)).\(from.pathExtension)")
            try AppPaths.writePrivate(try Data(contentsOf: from), to: to)
            return paths.relative(to)
        }
        copy.relativePath = try source.relativePath.map { try place($0, in: paths.originals(of: request)) }
        copy.readablePath = try source.readablePath.map { try place($0, in: paths.material(of: request)) }
        try store.insert(copy, for: request)
    }

    /// At most 2,400 points a side, which is plenty to read and keeps runs small.
    private static func png(from data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: 2400] as CFDictionary) else { return nil }
        let result = NSMutableData()
        guard let writer = CGImageDestinationCreateWithData(result, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(writer, image, nil)
        return CGImageDestinationFinalize(writer) ? result as Data : nil
    }

    /// Suggests a project by matching the message with each project's name and words. Uses no AI, because
    /// nothing may be sent before the user has chosen a project (PRJ-3).
    func suggestProject(for text: String) throws -> RowID? {
        let message = Self.words(text)
        guard !message.isEmpty else { return nil }
        let scores = try store.projects().map { project -> (RowID, Int) in
            let phrases = ([project.name] + project.words.components(separatedBy: CharacterSet(charactersIn: ",\n"))).map(Self.words)
            let score = phrases.filter { !$0.isEmpty }.reduce(0) { total, phrase in
                let found = phrase.filter(message.contains).count
                return total + (found == phrase.count ? 3 * phrase.count : 0)
            }
            return (project.id, score)
        }.sorted { $0.1 > $1.1 }
        guard let best = scores.first, best.1 > 0 else { return nil }
        // Two equally good matches aren't a suggestion.
        return scores.count > 1 && scores[1].1 == best.1 ? nil : best.0
    }
    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().components(separatedBy: CharacterSet.alphanumerics.union(.nonBaseCharacters).inverted)
            .filter { $0.count > 1 })
    }

    /// Splits one message into the parts the user marked, each a request of its own (INP-5).
    func split(_ id: RowID, into parts: [String]) throws -> [RowID] {
        try store.write {
            guard let request = try store.request(id), request.state == .draft else {
                throw AssistantError("Only a request that hasn't started can be split.")
            }
            let parts = parts.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
            guard parts.count > 1 else { throw AssistantError("Mark at least two parts.") }
            let shared = try store.sources(of: id).filter { $0.kind != .text }
            return try parts.enumerated().map { index, part in
                var target = id
                if index == 0 {
                    for text in try store.sources(of: id) where text.kind == .text { try store.removeSource(text.id, from: id) }
                } else {
                    target = newID()
                    var copy = request
                    copy.id = target; copy.createdAt = Date(); copy.updatedAt = Date()
                    try store.insert(copy)
                    // Copies, because each request can only be read, changed and deleted on its own.
                    for source in shared { try copyFile(source, to: target) }
                }
                try addText(part, to: target)
                try store.log("draft", "split from one message", for: target)
                return target
            }
        }
    }
}
