import Foundation

/// What a change did to one file, line by line.
public struct FileDiff: Sendable, Hashable, Identifiable {
    public struct Line: Sendable, Hashable, Identifiable {
        public enum Kind: Sendable { case added, removed, same, heading }
        public var id: Int
        public var kind: Kind
        public var text: String
        public var number: Int?
    }
    public var path: String
    public var added: Int
    public var removed: Int
    public var lines: [Line]
    public var id: String { path }

    static func parse(_ text: String) -> [FileDiff] {
        var files: [FileDiff] = [], number = 0, old = 0, isInHunk = false
        // As bytes, because a carriage return and a new line count as one character in a Swift string.
        for bytes in text.utf8.split(separator: 0x0A, omittingEmptySubsequences: false) {
            let line = String(decoding: bytes, as: UTF8.self), rest = String(decoding: bytes.dropFirst(), as: UTF8.self)
            if line.hasPrefix("diff --git ") {
                let path = line.components(separatedBy: " b/").last ?? line
                files.append(FileDiff(path: path, added: 0, removed: 0, lines: []))
                isInHunk = false
                continue
            }
            guard let index = files.indices.last else { continue }
            func add(_ kind: Line.Kind, _ text: String, _ number: Int?) {
                files[index].lines.append(Line(id: files[index].lines.count, kind: kind, text: text, number: number))
            }
            if line.hasPrefix("@@"), let match = line.firstMatch(of: /@@ -(\d+)(?:,\d+)? \+(\d+)/) {
                old = Int(match.1) ?? 0; number = Int(match.2) ?? 0
                isInHunk = true
                add(.heading, line, nil)
            } else if !isInHunk {
                if line.hasPrefix("Binary files") { add(.heading, "Binary file", nil) }
            } else if bytes.first == UInt8(ascii: "+") {
                files[index].added += 1
                add(.added, rest, number); number += 1
            } else if bytes.first == UInt8(ascii: "-") {
                files[index].removed += 1
                add(.removed, rest, old); old += 1
            } else if bytes.first == UInt8(ascii: " ") {
                add(.same, rest, number); number += 1; old += 1
            }
        }
        return files
    }
}
