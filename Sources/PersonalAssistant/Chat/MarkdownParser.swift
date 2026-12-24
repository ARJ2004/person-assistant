import Foundation

/// The parts of an answer that change how it's laid out. Links, pictures and HTML aren't among them on purpose.
enum MarkdownBlock: Equatable {
    case paragraph(String)
    case heading(level: Int, String)
    case point(level: Int, marker: String, String)
    case quote(String)
    case code(language: String, String)
    case table([[String]])
    case rule
}

/// Reads Markdown for structure only. It also copes with an answer that's still arriving, such as an open code block.
enum MarkdownParser {
    static func blocks(_ text: String) -> [MarkdownBlock] {
        var reader = Reader()
        for line in text.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n") { reader.read(line) }
        return reader.finish()
    }

    private struct Fence { var mark: Character, length: Int, indent: Int, language: String, lines: [String] = [] }

    private struct Reader {
        private var blocks: [MarkdownBlock] = []
        private var paragraph: [String] = []
        private var quote: [String] = []
        private var fence: Fence?
        private var isAfterBlank = false

        mutating func read(_ line: String) {
            if fence != nil { return readCode(line) }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            defer { isAfterBlank = trimmed.isEmpty }
            if trimmed.isEmpty { return flush() }
            if let opened = Self.fence(in: line) {
                flush()
                fence = opened
            } else if trimmed.hasPrefix(">") {
                flushParagraph()
                quote.append(String(trimmed.dropFirst()).trimmingCharacters(in: .whitespaces))
            } else if let match = trimmed.wholeMatch(of: #/(#{1,6})\s+(.+?)\s*#*/#) {
                flush()
                blocks.append(.heading(level: match.1.count, String(match.2)))
            } else if trimmed.wholeMatch(of: #/(?:-\s*){3,}|(?:\*\s*){3,}|(?:_\s*){3,}/#) != nil {
                flush()
                blocks.append(.rule)
            } else if let match = line.wholeMatch(of: #/(\s*)([-*+•]|\d{1,4}[.)])\s+(.+)/#) {
                flush()
                let indent = match.1.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }
                let marker = match.2.first?.isNumber == true ? String(match.2) : "•"
                blocks.append(.point(level: min(4, indent / 2), marker: marker, String(match.3)))
            } else if trimmed.hasPrefix("|"), trimmed.dropFirst().contains("|") {
                flush()
                readRow(trimmed)
            } else if line.first?.isWhitespace == true, !isAfterBlank, paragraph.isEmpty, case .point(let level, let marker, let text)? = blocks.last {
                // A point that goes on in the next line.
                blocks[blocks.count - 1] = .point(level: level, marker: marker, text + "\n" + trimmed)
            } else {
                flushQuote()
                paragraph.append(trimmed)
            }
        }

        private static func fence(in line: String) -> Fence? {
            let indent = line.prefix { $0 == " " || $0 == "\t" }.count, rest = line.dropFirst(indent)
            guard let mark = rest.first, mark == "`" || mark == "~" else { return nil }
            let length = rest.prefix { $0 == mark }.count
            let language = rest.dropFirst(length).trimmingCharacters(in: .whitespaces)
            // Three backticks around words on one line are inline code.
            guard length >= 3, !language.contains("`") else { return nil }
            return Fence(mark: mark, length: length, indent: indent, language: language)
        }

        private mutating func readCode(_ line: String) {
            guard var open = fence else { return }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.count >= open.length, trimmed.allSatisfy({ $0 == open.mark }) {
                blocks.append(.code(language: open.language, open.lines.joined(separator: "\n")))
                fence = nil
                return
            }
            let extra = line.prefix(open.indent).prefix { $0 == " " || $0 == "\t" }.count
            open.lines.append(String(line.dropFirst(extra)))
            fence = open
        }

        private mutating func readRow(_ line: String) {
            var inside = line.dropFirst()
            if inside.hasSuffix("|") { inside = inside.dropLast() }
            let cells = inside.replacingOccurrences(of: "\\|", with: "\u{1}").components(separatedBy: "|")
                .map { $0.replacingOccurrences(of: "\u{1}", with: "|").trimmingCharacters(in: .whitespaces) }
            let isLine = cells.allSatisfy { !$0.isEmpty && $0.allSatisfy { "-: ".contains($0) } }
            if !isAfterBlank, case .table(let rows)? = blocks.last {
                if !isLine { blocks[blocks.count - 1] = .table(rows + [cells]) }
            } else if !isLine { blocks.append(.table([cells])) }
        }

        private mutating func flushParagraph() {
            if !paragraph.isEmpty { blocks.append(.paragraph(paragraph.joined(separator: "\n"))) }
            paragraph = []
        }
        private mutating func flushQuote() {
            if !quote.isEmpty { blocks.append(.quote(quote.joined(separator: "\n"))) }
            quote = []
        }
        private mutating func flush() { flushParagraph(); flushQuote() }

        mutating func finish() -> [MarkdownBlock] {
            flush()
            if let open = fence { blocks.append(.code(language: open.language, open.lines.joined(separator: "\n"))) }
            fence = nil
            return blocks
        }
    }
}

/// A file and line written as `src/orders/order.service.ts:212`.
struct FileReference: Hashable {
    let path: String
    let line: Int

    private static let scheme = "assistant-file"
    /// These end like files but are addresses.
    private static let hosts: Set<String> = ["com", "org", "net", "io", "dev", "local", "localhost", "in"]

    init?(_ text: String) {
        guard text.count < 400,
              let match = text.wholeMatch(of: #/(?:\./)?([^\s:'"`<>|*?]+):(\d{1,7})(?:[-:]\d{1,7})?/#),
              let line = Int(match.2), line > 0 else { return nil }
        let path = String(match.1), name = path.split(separator: "/").last.map(String.init) ?? ""
        guard !path.contains("//"), !name.isEmpty else { return nil }
        let ending = name.split(separator: ".").count > 1 || name.hasPrefix(".") ? name.split(separator: ".").last.map(String.init) ?? "" : ""
        let isNamed = ["Dockerfile", "Makefile", "Gemfile", "Rakefile", "Podfile", "Procfile", "Jenkinsfile"].contains(name)
        guard isNamed || ending.first?.isLetter == true else { return nil }
        if !path.contains("/"), Self.hosts.contains(ending.lowercased()) { return nil }
        self.path = path
        self.line = line
    }

    /// The app's own link, so a press comes back to the app and never to a browser.
    var link: URL? {
        var parts = URLComponents()
        parts.scheme = Self.scheme
        parts.path = "open"
        parts.queryItems = [URLQueryItem(name: "path", value: path), URLQueryItem(name: "line", value: String(line))]
        return parts.url
    }

    init?(link: URL) {
        guard link.scheme == Self.scheme, let items = URLComponents(url: link, resolvingAgainstBaseURL: false)?.queryItems,
              let path = items.first(where: { $0.name == "path" })?.value,
              let line = items.first(where: { $0.name == "line" })?.value.flatMap(Int.init) else { return nil }
        self.path = path
        self.line = line
    }

    /// Every file named in an answer, each once, in order.
    static func all(in text: String) -> [FileReference] {
        var seen: Set<FileReference> = []
        return text.matches(of: #/`([^`\n]+)`/#).compactMap { FileReference(String($0.1)) }.filter { seen.insert($0).inserted }
    }
}
