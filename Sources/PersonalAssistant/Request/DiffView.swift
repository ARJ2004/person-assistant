import AssistantCore
import SwiftUI

/// The changed files, with the lines of one of them. Only the lines in view are drawn, so a large file stays fast.
struct DiffPart: View {
    @Environment(AppModel.self) private var model
    let change: CodeChange
    @State private var files: [FileDiff]?
    @State private var problem: String?
    @State private var chosen: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let files {
                VStack(alignment: .leading, spacing: 2) {
                    Text(files.count == 1 ? "1 changed file" : "\(files.count) changed files").font(.section).accessibilityAddTraits(.isHeader)
                    Text("\(files.map(\.added).reduce(0, +)) lines added, \(files.map(\.removed).reduce(0, +)) removed")
                        .font(.control).foregroundStyle(Theme.second)
                }
                if let file = files.first(where: { $0.path == chosen }) ?? files.first {
                    VStack(spacing: 0) {
                        if files.count > 1 {
                            FileDiffList(files: files, chosen: file.path) { chosen = $0 }
                            Rule()
                        }
                        Text(verbatim: file.path).font(.system(size: 12, weight: .semibold, design: .monospaced)).lineLimit(1).truncationMode(.head)
                            .textSelection(.enabled).padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                            .accessibilityAddTraits(.isHeader)
                        Rule()
                        DiffLines(file: file).id(file.path)
                    }.ledgerPanel()
                }
            } else if let problem {
                NoticeRow(text: "The changed files can't be shown", detail: problem, symbol: "exclamationmark.triangle", isRisk: true) {
                    Button("Try again") { Task { await read() } }.buttonStyle(.small)
                }
            } else {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Reading the changes").font(.control).foregroundStyle(Theme.second) }
            }
        }
        .foregroundStyle(Theme.ink)
        .task(id: "\(change.id) \(change.updatedAt.timeIntervalSince1970)") { await read() }
    }

    private func read() async {
        do {
            files = try await model.assistant.diff(of: change)
            problem = nil
            WorkDrafts.shared.request(change.requestID).canSeeChange = true
        } catch is CancellationError {} catch {
            files = nil
            problem = error.localizedDescription
            WorkDrafts.shared.request(change.requestID).canSeeChange = false
        }
    }
}

private struct FileDiffList: View {
    let files: [FileDiff]
    let chosen: String
    let choose: (String) -> Void

    var body: some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(files) { file in
                    Button { choose(file.path) } label: { row(file) }.buttonStyle(.plain)
                        .accessibilityAddTraits(file.path == chosen ? [.isSelected] : [])
                    if file.id != files.last?.id { Rule() }
                }
            }
        }.frame(maxHeight: 190).fixedSize(horizontal: false, vertical: true)
    }

    private func row(_ file: FileDiff) -> some View {
        let isOn = file.path == chosen
        return HStack(spacing: 10) {
            Image(systemName: isOn ? "largecircle.fill.circle" : "circle").font(.system(size: 11)).foregroundStyle(isOn ? Theme.ink : Theme.third)
                .accessibilityHidden(true)
            Text(verbatim: file.path).font(.system(size: 12, weight: isOn ? .semibold : .regular, design: .monospaced)).lineLimit(1).truncationMode(.head)
            Spacer(minLength: 8)
            Text("+\(file.added)").font(.code).foregroundStyle(Theme.good).accessibilityLabel("\(file.added) lines added")
            Text("-\(file.removed)").font(.code).foregroundStyle(Theme.risk).accessibilityLabel("\(file.removed) lines removed")
        }
        .padding(.horizontal, 12).frame(minHeight: 32).background(isOn ? Theme.selected : .clear).contentShape(Rectangle()).hoverShade(radius: 0).help(file.path)
    }
}

private struct DiffLines: View {
    let file: FileDiff
    private let textWidth: CGFloat
    private let lineHeight: CGFloat = 18
    private static let longest = 1_000
    /// Every character of the system's monospaced face is this wide at 12 points.
    private static let characterWidth = NSString("0").size(withAttributes: [.font: NSFont.monospacedSystemFont(ofSize: 12, weight: .regular)]).width

    init(file: FileDiff) {
        self.file = file
        // Known before anything is drawn, so the width doesn't jump while scrolling.
        var count = 0
        for line in file.lines {
            let tabs = line.text.utf8.filter { $0 == 9 }.count
            count = max(count, min(Self.longest + 1, line.text.utf16.count + 3 * tabs))
        }
        textWidth = CGFloat(count) * Self.characterWidth + 90
    }

    var body: some View {
        if file.lines.isEmpty {
            Text("Nothing to show. The file was renamed, or is empty.").font(.control).foregroundStyle(Theme.second).padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            GeometryReader { frame in
                ScrollView([.horizontal, .vertical]) {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(file.lines) { DiffLineRow(line: $0, longest: Self.longest, height: lineHeight) }
                    }
                    .frame(width: max(frame.size.width - 18, textWidth), alignment: .leading).padding(.vertical, 6)
                    .frame(minHeight: frame.size.height, alignment: .top)
                }
            }
            .frame(height: min(480, max(60, CGFloat(file.lines.count) * lineHeight + 30))).background(Theme.code)
            .accessibilityLabel("Changed lines of \(file.path)")
        }
    }
}

private struct DiffLineRow: View {
    let line: FileDiff.Line
    let longest: Int, height: CGFloat

    private var sign: String {
        switch line.kind {
        case .added: "+"
        case .removed: "-"
        case .same, .heading: " "
        }
    }
    private var color: Color {
        switch line.kind {
        case .added: Theme.good
        case .removed: Theme.risk
        case .same: Theme.ink
        case .heading: Theme.third
        }
    }

    var body: some View {
        HStack(spacing: 0) {
            Text(verbatim: line.number.map(String.init) ?? "").foregroundStyle(Theme.third).frame(width: 48, alignment: .trailing)
            Text(verbatim: sign).fontWeight(.semibold).foregroundStyle(color).frame(width: 26)
            Text(verbatim: line.text.count > longest ? line.text.prefix(longest) + "…" : line.text.replacingOccurrences(of: "\t", with: "    "))
                .foregroundStyle(line.kind == .heading ? Theme.third : Theme.ink).lineLimit(1).fixedSize()
            Spacer(minLength: 0)
        }
        .font(.code).frame(height: height)
        .background(line.kind == .added ? Theme.good.opacity(0.12) : line.kind == .removed ? Theme.risk.opacity(0.12) : .clear)
        .contentShape(Rectangle())
        .contextMenu {
            Button("Copy this line") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(line.text, forType: .string)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: (line.kind == .added ? "Added: " : line.kind == .removed ? "Removed: " : "") + line.text))
    }
}
