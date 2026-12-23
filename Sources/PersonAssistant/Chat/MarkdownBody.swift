import SwiftUI
import AssistantCore

/// An answer, laid out from its Markdown. Web links are shown as plain words. Only a file and line in code style can be pressed.
struct MarkdownBody: View {
    @Environment(AppModel.self) private var model
    let text: String
    let projectID: RowID?

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            ForEach(Array(MarkdownParser.blocks(text).enumerated()), id: \.offset) { _, block in
                MarkdownBlockView(block: block)
            }
        }
        .foregroundStyle(Theme.ink).tint(Theme.link).frame(maxWidth: .infinity, alignment: .leading)
        .environment(\.openURL, OpenURLAction { url in
            guard let file = FileReference(link: url), let projectID else { return .discarded }
            model.openCode(file.path, line: file.line, project: projectID)
            return .handled
        })
    }
}

private struct MarkdownBlockView: View {
    let block: MarkdownBlock

    var body: some View {
        switch block {
        case .paragraph(let text): InlineText(text: text)
        case .heading(let level, let text):
            InlineText(text: text, font: .system(size: level == 1 ? 18 : level == 2 ? 16 : 14, weight: .semibold))
                .padding(.top, 4).accessibilityAddTraits(.isHeader)
        case .point(let level, let marker, let text):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(verbatim: marker).font(.reading).monospacedDigit().foregroundStyle(Theme.second).frame(minWidth: 14, alignment: .trailing)
                InlineText(text: text)
            }.padding(.leading, CGFloat(level) * 18).padding(.vertical, -2)
        case .quote(let text):
            HStack(spacing: 12) {
                Rectangle().fill(Theme.control).frame(width: 2)
                InlineText(text: text).foregroundStyle(Theme.second)
            }.fixedSize(horizontal: false, vertical: true)
        case .code(let language, let text): ChatCode(language: language, text: text)
        case .table(let rows): ChatTable(rows: rows)
        case .rule: Rule()
        }
    }
}

struct InlineText: View {
    let text: String
    var font: Font = .reading

    var body: some View {
        Text(Self.styled(text)).font(font).lineSpacing(5).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }

    static func styled(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(
            allowsExtendedAttributes: false, interpretedSyntax: .inlineOnlyPreservingWhitespace, failurePolicy: .returnPartiallyParsedIfPossible)
        guard var result = try? AttributedString(markdown: text, options: options) else { return AttributedString(text) }
        for run in result.runs {
            // An address the AI wrote must not become something to press.
            if run.link != nil { result[run.range].link = nil }
            if run.imageURL != nil { result[run.range].imageURL = nil }
            guard run.inlinePresentationIntent?.contains(.code) == true else { continue }
            result[run.range].font = .system(size: 12.5, design: .monospaced)
            if let file = FileReference(String(result[run.range].characters)), let link = file.link {
                result[run.range].link = link
            } else {
                result[run.range].backgroundColor = Theme.code
            }
        }
        return result
    }
}

private struct ChatCode: View {
    let language: String, text: String
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text(verbatim: language.isEmpty ? "Code" : language).font(.small).foregroundStyle(Theme.second).lineLimit(1)
                Spacer()
                CopyButton("Copy", text: text)
            }.padding(.leading, 14).padding(.trailing, 6).padding(.vertical, 5)
            Rule()
            CodeBox(text: text, maxHeight: 420)
        }.ledgerPanel()
    }
}

private struct ChatTable: View {
    let rows: [[String]]
    var body: some View {
        ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 20, verticalSpacing: 8) {
                ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                    GridRow {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, cell in
                            InlineText(text: cell, font: index == 0 ? .controlStrong : .control).frame(maxWidth: 320, alignment: .leading)
                        }
                    }
                    if index < rows.count - 1 { Divider().gridCellUnsizedAxes(.horizontal) }
                }
            }.padding(14)
        }.ledgerPanel()
    }
}
