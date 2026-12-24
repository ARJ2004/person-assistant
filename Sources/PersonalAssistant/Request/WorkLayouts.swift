import SwiftUI

extension ProposedViewSize {
    /// A width to work with. SwiftUI also asks with none and with an endless one, to learn how far a view can stretch.
    func width(or usual: CGFloat) -> CGFloat {
        guard let width else { return usual }
        return width.isFinite ? max(0, width) : 10_000
    }
}

/// Puts views in a row and goes on in the next one when the width runs out.
struct WrappingRow: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let lines = lines(in: proposal.width ?? .infinity, subviews)
        let width = lines.map(\.width).max() ?? 0
        let height = lines.map(\.height).reduce(0, +) + lineSpacing * CGFloat(max(0, lines.count - 1))
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var y = bounds.minY
        for line in lines(in: bounds.width, subviews) {
            var x = bounds.minX
            for (index, size) in line.items {
                subviews[index].place(at: CGPoint(x: x, y: y + (line.height - size.height) / 2), proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += line.height + lineSpacing
        }
    }

    private struct Line { var items: [(Int, CGSize)] = [], width: CGFloat = 0, height: CGFloat = 0 }

    private func lines(in width: CGFloat, _ subviews: Subviews) -> [Line] {
        var lines: [Line] = [], line = Line()
        for (index, view) in subviews.enumerated() {
            var size = view.sizeThatFits(.unspecified)
            if size.width > width { size = view.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
            if !line.items.isEmpty, line.width + spacing + size.width > width {
                lines.append(line)
                line = Line()
            }
            line.width += (line.items.isEmpty ? 0 : spacing) + size.width
            line.height = max(line.height, size.height)
            line.items.append((index, size))
        }
        if !line.items.isEmpty { lines.append(line) }
        return lines
    }
}

/// The main column with a smaller one beside it, or below it when the window is narrow. It's one layout and
/// not two versions of the same views, so text being typed survives a resize.
struct MainAndAside: Layout {
    var asideWidth: CGFloat = 310
    var spacing: CGFloat = 32
    var smallestMain: CGFloat = 440

    private func isWide(_ width: CGFloat) -> Bool { width >= smallestMain + spacing + asideWidth }

    /// Where each view goes. The third one, when there is one, goes above the aside, or above everything on a narrow window.
    private func places(in width: CGFloat, _ subviews: Subviews) -> (frames: [CGRect], height: CGFloat) {
        let widths = widths(in: width) + [isWide(width) ? asideWidth : width]
        let heights = subviews.enumerated().map { $1.sizeThatFits(ProposedViewSize(width: widths[min($0, 2)], height: nil)).height }
        var frames = zip(widths, heights).map { CGRect(x: 0, y: 0, width: $0, height: $1) }
        func gap(after height: CGFloat) -> CGFloat { height > 0 ? 28 : 0 }
        let top = frames.count > 2 ? frames[2].height : 0
        guard frames.count > 1 else { return (frames, frames.first?.height ?? 0) }
        if isWide(width) {
            frames[1].origin = CGPoint(x: widths[0] + spacing, y: top + gap(after: top))
            if frames.count > 2 { frames[2].origin.x = widths[0] + spacing }
        } else {
            frames[0].origin.y = top + gap(after: top)
            frames[1].origin.y = frames[0].maxY + 28
        }
        return (frames, frames.map(\.maxY).max() ?? 0)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width(or: 900)
        return CGSize(width: width, height: places(in: width, subviews).height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (view, frame) in zip(subviews, places(in: bounds.width, subviews).frames) {
            view.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY), proposal: ProposedViewSize(width: frame.width, height: nil))
        }
    }

    private func widths(in width: CGFloat) -> [CGFloat] {
        isWide(width) ? [width - spacing - asideWidth, asideWidth] : [width, width]
    }
}

/// Columns of fixed widths around one that takes the rest. On a narrow window they stand below each other.
struct FactColumns: Layout {
    /// Nil is the column that takes the rest.
    let widths: [CGFloat?]
    var spacing: CGFloat = 20
    var smallestRest: CGFloat = 220

    private func columns(in width: CGFloat) -> [CGFloat]? {
        let rest = width - widths.compactMap { $0 }.reduce(0, +) - spacing * CGFloat(max(0, widths.count - 1))
        return rest >= smallestRest ? widths.map { $0 ?? rest } : nil
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width(or: 800)
        if let columns = columns(in: width) {
            let heights = zip(subviews, columns).map { $0.sizeThatFits(ProposedViewSize(width: $1, height: nil)).height }
            return CGSize(width: width, height: heights.max() ?? 0)
        }
        let heights = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }.filter { $0 > 0 }
        return CGSize(width: width, height: heights.reduce(0, +) + 6 * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        if let columns = columns(in: bounds.width) {
            var x = bounds.minX
            for (view, width) in zip(subviews, columns) {
                view.place(at: CGPoint(x: x, y: bounds.minY), proposal: ProposedViewSize(width: width, height: nil))
                x += width + spacing
            }
            return
        }
        var y = bounds.minY
        for view in subviews {
            let proposal = ProposedViewSize(width: bounds.width, height: nil), height = view.sizeThatFits(proposal).height
            view.place(at: CGPoint(x: bounds.minX, y: y), proposal: proposal)
            if height > 0 { y += height + 6 }
        }
    }
}

/// Cards of the same width, and of the same height in each row.
struct EvenCards: Layout {
    var smallest: CGFloat = 210
    var spacing: CGFloat = 12

    private func size(in width: CGFloat, count: Int) -> (perRow: Int, width: CGFloat) {
        let perRow = max(1, min(count, Int((width + spacing) / (smallest + spacing))))
        return (perRow, (width - spacing * CGFloat(perRow - 1)) / CGFloat(perRow))
    }
    private func heights(_ subviews: Subviews, perRow: Int, width: CGFloat) -> [CGFloat] {
        stride(from: 0, to: subviews.count, by: perRow).map { start in
            subviews[start..<min(start + perRow, subviews.count)].map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)).height }.max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width(or: 800)
        let (perRow, each) = size(in: width, count: subviews.count)
        let heights = heights(subviews, perRow: perRow, width: each)
        return CGSize(width: width, height: heights.reduce(0, +) + spacing * CGFloat(max(0, heights.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (perRow, each) = size(in: bounds.width, count: subviews.count)
        var y = bounds.minY
        for (row, height) in heights(subviews, perRow: perRow, width: each).enumerated() {
            for index in row * perRow..<min((row + 1) * perRow, subviews.count) {
                subviews[index].place(at: CGPoint(x: bounds.minX + CGFloat(index - row * perRow) * (each + spacing), y: y),
                                      proposal: ProposedViewSize(width: each, height: height))
            }
            y += height + spacing
        }
    }
}
