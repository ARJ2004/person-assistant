import AppKit
import AssistantCore
import SwiftUI

/// The rows of a look-up. The headings stay in sight, and what's too wide or too long scrolls inside the table's own area.
/// Its height comes from the number of rows alone and its width from the page, never the other way round.
struct LookupTable: View {
    struct Content: Hashable {
        var columns: [String]
        var rows: [[String?]]
        var hidden: Set<String> = []
        var marked: Set<CellPlace> = []
        init(_ lookup: Lookup, marked: Set<CellPlace> = []) {
            columns = lookup.columns
            rows = lookup.rows
            hidden = Set(lookup.hidden.map { $0.lowercased() })
            self.marked = marked
        }
    }
    let content: Content
    var label = "Rows from the database"
    @State private var room: CGFloat = 0

    static let rowHeight: CGFloat = 26, headHeight: CGFloat = 27
    private static let mostRows = 8

    var body: some View {
        let widths = ColumnWidths.of(content)
        RowsBox(content: content, widths: widths, label: label)
            .frame(maxWidth: .infinity).frame(height: height(isWide: widths.reduce(0, +) > room - 2))
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { room = $0 }
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line, lineWidth: 1))
    }

    private func height(isWide: Bool) -> CGFloat {
        Self.headHeight + CGFloat(min(content.rows.count, Self.mostRows)) * Self.rowHeight + 2
            + (isWide && room > 0 ? NSScroller.scrollerWidth(for: .regular, scrollerStyle: .legacy) : 0)
    }
}

/// How wide each column is, from its heading and what's in it. Kept, because a page asks again each time it's drawn.
@MainActor
enum ColumnWidths {
    static let smallest: CGFloat = 56, largest: CGFloat = 300
    private static var known: [LookupTable.Content: [CGFloat]] = [:]

    static func of(_ content: LookupTable.Content) -> [CGFloat] {
        if let found = known[content] { return found }
        let made = content.columns.indices.map { column -> CGFloat in
            let values = content.rows.compactMap { $0.indices.contains(column) ? $0[column] : nil }
            // The longest ones are enough. Measuring every cell of a wide table would be slow.
            let longest = values.map { String($0.prefix(80)) }.sorted { $0.utf16.count > $1.utf16.count }.prefix(3)
            let widest = longest.map { ($0 as NSString).size(withAttributes: [.font: RowsCell.font]).width }.max() ?? 0
            let heading = (content.columns[column] as NSString).size(withAttributes: [.font: RowsCell.headFont]).width
            return min(largest, max(smallest, ceil(max(widest, heading)) + 24))
        }
        if known.count > 200 { known.removeAll() }
        known[content] = made
        return made
    }
}

private struct RowsBox: NSViewRepresentable {
    let content: LookupTable.Content
    let widths: [CGFloat]
    let label: String

    func makeCoordinator() -> Rows { Rows() }

    func makeNSView(context: Context) -> NSScrollView {
        let table = RowsTable()
        table.style = .plain
        table.rowHeight = LookupTable.rowHeight
        table.intercellSpacing = .zero
        table.allowsMultipleSelection = true
        table.allowsColumnReordering = false
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.usesAutomaticRowHeights = false
        table.headerView = RowsHead(frame: NSRect(x: 0, y: 0, width: 100, height: LookupTable.headHeight))
        table.dataSource = context.coordinator
        table.delegate = context.coordinator

        let scroll = RowsScroll()
        scroll.borderType = .noBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        // Always in sight when there's more to the side, on every Mac.
        scroll.scrollerStyle = .legacy
        scroll.documentView = table
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let table = scroll.documentView as? RowsTable else { return }
        table.backgroundColor = NSColor(Theme.panel)
        scroll.backgroundColor = NSColor(Theme.panel)
        table.setAccessibilityLabel(label)
        guard context.coordinator.content != content else { return }
        let isSameShape = context.coordinator.content?.columns == content.columns
        context.coordinator.content = content
        table.content = content
        if !isSameShape { build(table) }
        table.reloadData()
    }

    private func build(_ table: NSTableView) {
        for column in table.tableColumns { table.removeTableColumn(column) }
        for (index, name) in content.columns.enumerated() {
            let column = NSTableColumn(identifier: .init("\(index)"))
            column.headerCell = RowsHeadCell(textCell: name)
            column.title = name
            column.headerCell.font = RowsCell.headFont
            column.headerCell.lineBreakMode = .byTruncatingTail
            column.headerCell.alignment = Rows.isNumber(content, column: index) ? .right : .left
            column.headerToolTip = name
            column.minWidth = ColumnWidths.smallest
            column.maxWidth = 1200
            column.width = widths.indices.contains(index) ? widths[index] : 120
            table.addTableColumn(column)
        }
    }

    /// Takes the room it's offered. A table must never ask for the width of its columns, or the page grows past the window.
    func sizeThatFits(_ proposal: ProposedViewSize, nsView: NSScrollView, context: Context) -> CGSize? {
        CGSize(width: proposal.width(or: 300), height: proposal.height.map { $0.isFinite ? $0 : 300 } ?? LookupTable.headHeight)
    }
}

/// Hands the rows to the table.
private final class Rows: NSObject, NSTableViewDataSource, NSTableViewDelegate {
    var content: LookupTable.Content?

    static func isNumber(_ content: LookupTable.Content, column: Int) -> Bool {
        let values = content.rows.compactMap { $0.indices.contains(column) ? $0[column] : nil }
        return !values.isEmpty && values.allSatisfy { Double($0) != nil }
    }

    func numberOfRows(in tableView: NSTableView) -> Int { content?.rows.count ?? 0 }

    func tableView(_ tableView: NSTableView, viewFor tableColumn: NSTableColumn?, row: Int) -> NSView? {
        guard let content, let tableColumn, let column = Int(tableColumn.identifier.rawValue), content.rows.indices.contains(row),
              content.rows[row].indices.contains(column) else { return nil }
        let cell = tableView.makeView(withIdentifier: RowsCell.id, owner: nil) as? RowsCell ?? RowsCell()
        cell.show(content.rows[row][column], isHidden: content.hidden.contains(content.columns[column].lowercased()),
                  isMarked: content.marked.contains(CellPlace(row: row, column: column)), alignment: tableColumn.headerCell.alignment)
        return cell
    }

    func tableView(_ tableView: NSTableView, rowViewForRow row: Int) -> NSTableRowView? { RowsRow() }
}

/// Headings stand above their values, with one line below them all.
private final class RowsHeadCell: NSTableHeaderCell {
    override func draw(withFrame frame: NSRect, in view: NSView) { drawInterior(withFrame: frame, in: view) }
    override func drawInterior(withFrame frame: NSRect, in view: NSView) {
        let style = NSMutableParagraphStyle()
        style.alignment = alignment
        style.lineBreakMode = .byTruncatingTail
        let words = NSAttributedString(string: title, attributes: [.font: RowsCell.headFont, .foregroundColor: NSColor(Theme.second), .paragraphStyle: style])
        let height = ceil(words.size().height)
        words.draw(with: NSRect(x: frame.minX + RowsCell.inset + 2, y: frame.midY - height / 2, width: max(0, frame.width - 2 * RowsCell.inset - 4), height: height),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
private final class RowsHead: NSTableHeaderView {
    override func draw(_ dirtyRect: NSRect) {
        NSColor(Theme.code).setFill()
        bounds.fill()
        super.draw(dirtyRect)
        NSColor(Theme.line).setFill()
        NSRect(x: bounds.minX, y: isFlipped ? bounds.maxY - 1 : bounds.minY, width: bounds.width, height: 1).fill()
    }
}

private final class RowsRow: NSTableRowView {
    override var isEmphasized: Bool { get { false } set {} }
    override func drawSelection(in dirtyRect: NSRect) {
        NSColor(Theme.selected).setFill()
        bounds.fill()
    }
    override func drawBackground(in dirtyRect: NSRect) {
        super.drawBackground(in: dirtyRect)
        NSColor(Theme.line).setFill()
        NSRect(x: bounds.minX, y: isFlipped ? bounds.maxY - 1 : bounds.minY, width: bounds.width, height: 1).fill()
    }
}

private final class RowsCell: NSTableCellView {
    static let id = NSUserInterfaceItemIdentifier("cell")
    static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .regular)
    static let inset: CGFloat = 8
    static let markedFont = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .bold)
    static let headFont = NSFont.systemFont(ofSize: 11, weight: .semibold)
    static let quietFont = NSFontManager.shared.convert(NSFont.systemFont(ofSize: 12), toHaveTrait: .italicFontMask)
    private let words = NSTextField(labelWithString: "")
    private var isMarked = false

    init() {
        super.init(frame: .zero)
        identifier = Self.id
        words.lineBreakMode = .byTruncatingTail
        words.cell?.truncatesLastVisibleLine = true
        words.maximumNumberOfLines = 1
        addSubview(words)
        textField = words
    }
    @available(*, unavailable) required init?(coder: NSCoder) { nil }

    func show(_ value: String?, isHidden: Bool, isMarked: Bool, alignment: NSTextAlignment) {
        let quiet: String? = isHidden || value == "(hidden)" ? "hidden" : value == nil ? "empty" : value?.isEmpty == true ? "no text" : nil
        words.stringValue = quiet ?? (value ?? "").split(whereSeparator: \.isNewline).joined(separator: " ")
        words.font = quiet != nil ? Self.quietFont : isMarked ? Self.markedFont : Self.font
        words.textColor = NSColor(quiet == nil ? Theme.ink : Theme.third)
        words.alignment = alignment
        // The whole value, for one that's cut.
        toolTip = quiet == nil ? value : quiet == "hidden" ? "The app leaves out what's in this column" : nil
        self.isMarked = isMarked
        needsDisplay = true
    }

    override func layout() {
        super.layout()
        // Tall enough for Hindi, whose marks go above and below the line.
        let height: CGFloat = 20
        words.frame = NSRect(x: Self.inset, y: ((bounds.height - height) / 2).rounded(), width: max(0, bounds.width - 2 * Self.inset), height: height)
    }

    override func draw(_ dirtyRect: NSRect) {
        if isMarked {
            NSColor(Theme.selected).setFill()
            bounds.insetBy(dx: 1, dy: 1).fill()
        }
        super.draw(dirtyRect)
    }
}

/// Copies whole rows with Command-C, or one value from its menu.
private final class RowsTable: NSTableView, NSMenuItemValidation {
    var content: LookupTable.Content?

    @objc func copy(_ sender: Any?) {
        guard let content, !selectedRowIndexes.isEmpty else { return }
        let rows = selectedRowIndexes.filter(content.rows.indices.contains).map { content.rows[$0].map { $0 ?? "" } }
        put(([content.columns] + rows).map { $0.map(Self.onOneLine).joined(separator: "\t") }.joined(separator: "\n"))
    }
    @objc private func copyValue(_ item: NSMenuItem) { if let value = item.representedObject as? String { put(value) } }

    func validateMenuItem(_ item: NSMenuItem) -> Bool { item.action == #selector(copy(_:)) ? !selectedRowIndexes.isEmpty : true }

    override func menu(for event: NSEvent) -> NSMenu? {
        let place = convert(event.locationInWindow, from: nil), row = self.row(at: place), column = self.column(at: place)
        guard let content, content.rows.indices.contains(row) else { return nil }
        if !selectedRowIndexes.contains(row) { selectRowIndexes([row], byExtendingSelection: false) }
        let menu = NSMenu()
        if content.rows[row].indices.contains(column), let value = content.rows[row][column] {
            let item = NSMenuItem(title: "Copy value", action: #selector(copyValue(_:)), keyEquivalent: "")
            item.representedObject = value
            item.target = self
            menu.addItem(item)
        }
        let item = NSMenuItem(title: selectedRowIndexes.count > 1 ? "Copy \(selectedRowIndexes.count) rows" : "Copy row", action: #selector(copy(_:)), keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return menu
    }

    private func put(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
    private static func onOneLine(_ text: String) -> String { text.map { $0.isNewline || $0 == "\t" ? " " : String($0) }.joined() }
}

/// Lets the page scroll when the table has nothing more to show that way.
private final class RowsScroll: NSScrollView {
    private var passesOn = false

    override func scrollWheel(with event: NSEvent) {
        // Decided once for each gesture, so it doesn't change hands half way.
        if event.phase == .began || (event.phase.isEmpty && event.momentumPhase.isEmpty) { passesOn = belongsToPage(event) }
        if passesOn { nextResponder?.scrollWheel(with: event) } else { super.scrollWheel(with: event) }
    }

    private func belongsToPage(_ event: NSEvent) -> Bool {
        guard abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX), let table = documentView else { return false }
        let seen = contentView.bounds, start = table.frame.minY - contentView.contentInsets.top
        return event.scrollingDeltaY > 0 ? seen.minY <= start + 1 : seen.maxY >= table.frame.maxY - 1
    }
}
