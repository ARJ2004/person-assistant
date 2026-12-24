import AssistantCore
import Foundation

/// A cell of a result, by its place.
struct CellPlace: Hashable { var row: Int, column: Int }

/// What's different between two results of the same query, in words and as cells to mark in the newer one.
struct RowChanges: Equatable {
    private(set) var words: [String] = []
    private(set) var marked: Set<CellPlace> = []
    private static let most = 6

    init(_ difference: LookupDifference) {
        let before = difference.before, now = difference.now
        guard difference.hasChanged else { return }
        if now.state != .done {
            words = ["This look-up didn't work now. \((now.problem ?? "It gave no reason.").closed)"]
            return
        }
        guard before.columns == now.columns else {
            words = ["The columns are different now."]
            return
        }
        if before.rows.count == 1, now.rows.count == 1 {
            words = changes(before.rows[0], now.rows[0], at: 0, columns: now.columns, name: "")
        } else if let key = Self.key(before.rows, now.rows, columns: now.columns) {
            compare(before.rows, now.rows, key: key, columns: now.columns)
        } else {
            let old = Set(before.rows), new = now.rows.indices.filter { !old.contains(now.rows[$0]) }
            for row in new { mark(row, columns: now.columns.count) }
            words = [before.rows.count == now.rows.count ? "" : "There were \(Counted.of(before.rows.count, "row")), and now there are \(now.rows.count).",
                     new.isEmpty ? "" : "\(Counted.of(new.count, "row")) \(new.count == 1 ? "wasn't" : "weren't") there before."].filter { !$0.isEmpty }
        }
        if words.isEmpty { words = [before.isCut != now.isCut ? "The number of rows is different." : "Only the order of the rows is different."] }
        if words.count > Self.most { words = words.prefix(Self.most) + ["And \(words.count - Self.most) more."] }
    }

    /// The column that names a row in both results: no empty values, none twice, and the most in common. Of several,
    /// one people know, such as order_no, comes before an id.
    private static func key(_ before: [[String?]], _ now: [[String?]], columns: [String]) -> Int? {
        func isName(_ column: String) -> Bool {
            let name = column.lowercased()
            return ["_no", "number", "code", "name", "reference"].contains { name.hasSuffix($0) }
        }
        func values(_ rows: [[String?]], _ column: Int) -> Set<String>? {
            let all = rows.compactMap { $0.indices.contains(column) ? $0[column] : nil }
            let unique = Set(all)
            return all.count == rows.count && unique.count == all.count ? unique : nil
        }
        var best: (column: Int, shared: Int)?
        for column in columns.indices {
            guard let old = values(before, column), let new = values(now, column) else { continue }
            let shared = old.intersection(new).count
            let isKnown = isName(columns[column])
            if shared > best?.shared ?? 0 || (shared == best?.shared && isKnown && best.map { !isName(columns[$0.column]) } == true) { best = (column, shared) }
        }
        return best?.column
    }

    private mutating func compare(_ before: [[String?]], _ now: [[String?]], key: Int, columns: [String]) {
        let old = Dictionary(before.compactMap { row in row[key].map { ($0, row) } }, uniquingKeysWith: { first, _ in first })
        var new: [String] = [], seen: Set<String> = [], found: [String] = []
        for (index, row) in now.enumerated() {
            guard let name = row[key] else { continue }
            seen.insert(name)
            if let earlier = old[name] { found += changes(earlier, row, at: index, columns: columns, name: name) } else {
                new.append(name)
                mark(index, columns: columns.count)
            }
        }
        let gone = before.compactMap { $0[key] }.filter { !seen.contains($0) }
        words = found
        if !new.isEmpty { words.append("\(Counted.of(new.count, "new row")): \(Self.list(new))") }
        if !gone.isEmpty { words.append("\(Counted.of(gone.count, "row")) no longer there: \(Self.list(gone))") }
    }

    private mutating func changes(_ before: [String?], _ now: [String?], at row: Int, columns: [String], name: String) -> [String] {
        columns.indices.compactMap { column in
            guard before.indices.contains(column), now.indices.contains(column), before[column] != now[column] else { return nil }
            marked.insert(CellPlace(row: row, column: column))
            return "\(name.isEmpty ? "" : name + ": ")\(columns[column]) was \(Self.short(before[column])), and is now \(Self.short(now[column]))"
        }
    }
    private mutating func mark(_ row: Int, columns: Int) { for column in 0..<columns { marked.insert(CellPlace(row: row, column: column)) } }

    private static func short(_ value: String?) -> String {
        guard let value, !value.isEmpty else { return "empty" }
        return value.count > 60 ? value.prefix(60).trimmingCharacters(in: .whitespaces) + "…" : value
    }
    private static func list(_ names: [String]) -> String {
        names.prefix(4).map(short).joined(separator: ", ") + (names.count > 4 ? " and \(names.count - 4) more" : "")
    }
}
