import AppKit
import AssistantCore
import SwiftUI

/// The app's sign: a ruled page with one marked line.
struct LedgerMark: View {
    var size: CGFloat = 18
    var body: some View {
        Canvas { context, _ in
            let unit = size / 18
            func bar(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> Path {
                Path(CGRect(x: x * unit, y: y * unit, width: width * unit, height: height * unit))
            }
            context.fill(bar(1, 2.5, 16, 2), with: .color(Theme.ink))
            context.fill(bar(1, 7, 16, 4.4), with: .color(Theme.marker))
            context.stroke(bar(1, 7, 16, 4.4), with: .color(Theme.ink), lineWidth: 0.8 * unit)
            context.fill(bar(1, 13.8, 10, 2), with: .color(Theme.ink))
        }
        .frame(width: size, height: size).accessibilityHidden(true)
    }
}

/// The yellow tag with words of its own, for a step that waits on the user outside the attention list.
struct WaitingTag: View {
    let title: String
    var symbol = "questionmark.circle"
    var body: some View {
        Label(title, systemImage: symbol).font(.smallStrong).foregroundStyle(Theme.onMarker)
            .padding(.leading, 6).padding(.trailing, 8).padding(.vertical, 3)
            .background(Theme.marker, in: RoundedRectangle(cornerRadius: 3)).fixedSize()
    }
}

/// Words that act, inside a line of text. Inside our own ink colour the system's link style loses its colour.
struct TextLinkStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    @State private var isHovered = false
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(Theme.link).underline(isHovered && isEnabled)
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.5).contentShape(Rectangle()).onHover { isHovered = $0 }
    }
}
extension ButtonStyle where Self == TextLinkStyle { static var textLink: TextLinkStyle { .init() } }

extension AttentionKind {
    /// For a narrow column.
    var shortLabel: String {
        switch self {
        case .permission: "Risky step"
        case .heardRequests: "Heard in a meeting"
        case .guide: "Guide to check"
        case .database: "Database"
        default: label
        }
    }
}

extension AttentionItem {
    /// Stopping a run is the user's own choice, so it isn't called a fault.
    var isUsersStop: Bool { kind == .stuck && need.hasPrefix("You stopped") }
    var label: String { isUsersStop ? "Stopped by you" : kind.label }
    var shortLabel: String { isUsersStop ? label : kind.shortLabel }
    var symbol: String { isUsersStop ? "pause.circle" : kind.symbol }
}

extension View {
    /// A soft yellow area around something the user has to look at.
    func waitingPanel(padding: CGFloat = 16) -> some View {
        self.padding(padding).frame(maxWidth: .infinity, alignment: .leading).background(Theme.markerSoft)
            .clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line, lineWidth: 1))
    }
}

/// A label above a field.
struct Field<Content: View>: View {
    let title: String
    var note = ""
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.controlStrong).foregroundStyle(Theme.ink)
            content.accessibilityLabel(title)
            if !note.isEmpty { Text(note).font(.small).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true) }
        }
    }
}

/// A title and note on the left, the controls on the right. On a narrow window the controls go below.
struct SettingsSection<Content: View>: View {
    let title: String
    var note = ""
    @ViewBuilder let content: Content
    @Environment(\.isNarrow) private var isNarrow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rule()
            let layout = isNarrow ? AnyLayout(VStackLayout(alignment: .leading, spacing: 12)) : AnyLayout(HStackLayout(alignment: .top, spacing: 32))
            layout {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.readingStrong).accessibilityAddTraits(.isHeader)
                    if !note.isEmpty { Text(note).font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true) }
                }
                .frame(width: isNarrow ? nil : 210, alignment: .leading)
                VStack(alignment: .leading, spacing: 12) { content }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.vertical, 20)
        }
    }
}

private struct IsNarrowKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues {
    /// Set by `ScreenScroll`, so rows can fold when the window is small.
    var isNarrow: Bool {
        get { self[IsNarrowKey.self] }
        set { self[IsNarrowKey.self] = newValue }
    }
}

/// The scrolling page most screens sit in.
struct ScreenScroll<Content: View>: View {
    var maxWidth: CGFloat = 1240
    var narrowBelow: CGFloat = 760
    @ViewBuilder let content: Content
    @State private var width: CGFloat = 1000

    var body: some View {
        ScrollView {
            content.environment(\.isNarrow, width < narrowBelow)
                .frame(maxWidth: maxWidth, alignment: .leading)
                .padding(.horizontal, width < narrowBelow ? 20 : 36).padding(.top, 20).padding(.bottom, 36)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .background(Theme.window)
    }
}

/// A checkbox with a title and what it means.
struct CheckRow: View {
    let title: String
    var note = ""
    @Binding var isOn: Bool
    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.reading).foregroundStyle(Theme.ink)
                if !note.isEmpty { Text(note).font(.control).foregroundStyle(Theme.second) }
            }.fixedSize(horizontal: false, vertical: true)
        }.toggleStyle(.checkbox)
    }
}

/// A one-line field that saves when the user leaves it or presses Return. What's being typed is never overwritten.
struct SavingField: View {
    var prompt = ""
    let value: String
    /// An empty one goes back to what it was.
    var isRequired = false
    let save: (String) -> Void
    @State private var text = ""
    @FocusState private var isFocused: Bool

    var body: some View {
        PromptField(prompt, prompt: prompt, text: $text).fieldLook().focused($isFocused).onSubmit(commit)
            .onChange(of: value, initial: true) { if !isFocused { text = value } }
            .onChange(of: isFocused) { if !isFocused { commit() } }
            .onDisappear(perform: commit)
    }
    private func commit() {
        if isRequired && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { text = value }
        guard text != value else { return }
        save(text)
    }
}

/// A list of short lines, such as file patterns or commands, with a field to add one.
struct LinesEditor: View {
    let lines: [String]
    let addTitle: String
    let prompt: String
    var emptyNote = "None yet."
    let save: ([String]) -> Void
    @State private var new = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if lines.isEmpty { Text(emptyNote).font(.control).foregroundStyle(Theme.second) } else {
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                        if index > 0 { Rule() }
                        HStack(spacing: 8) {
                            Text(line).font(.code).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            IconButton(title: "Remove \(line)", symbol: "xmark") {
                                var next = lines
                                next.remove(at: index)
                                save(next)
                            }
                        }.padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 3)
                    }
                }.ledgerPanel()
            }
            HStack(spacing: 8) {
                PromptField(addTitle, prompt: prompt, text: $new).fieldLook().font(.code).onSubmit(add).accessibilityLabel(addTitle)
                Button(addTitle, action: add).buttonStyle(.small).disabled(cleaned.isEmpty || lines.contains(cleaned))
            }.frame(maxWidth: 460)
        }
    }
    private var cleaned: String { new.trimmingCharacters(in: .whitespacesAndNewlines) }
    private func add() {
        guard !cleaned.isEmpty, !lines.contains(cleaned) else { return }
        save(lines + [cleaned])
        new = ""
    }
}

struct IconButton: View {
    let title: String
    let symbol: String
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12, weight: .medium)).foregroundStyle(Theme.second)
                .frame(width: 28, height: 28).contentShape(Rectangle()).hoverShade(radius: 5)
        }.buttonStyle(.plain).help(title).accessibilityLabel(title)
    }
}

/// A command for Terminal, with a button that copies it.
struct TerminalCommand: View {
    let command: String
    var body: some View {
        HStack(alignment: .center, spacing: 8) {
            Text(command).font(.code).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 9).padding(.vertical, 6)
                .background(Theme.code, in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(Theme.line, lineWidth: 1))
            CopyButton("Copy", text: command)
        }
    }
}

/// A problem shown where it happened.
struct ProblemNote: View {
    let text: String
    var body: some View {
        Label(text, systemImage: "exclamationmark.triangle").font(.control).foregroundStyle(Theme.risk)
            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
    }
}

/// "Today, 10:50", "Yesterday, 17:40", "18 December".
enum When {
    static func words(_ date: Date, now: Date = Date(), calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
        if days == 0 { return "Today, \(time)" }
        if days == 1 { return "Yesterday, \(time)" }
        if calendar.component(.year, from: date) == calendar.component(.year, from: now) {
            return date.formatted(.dateTime.day().month(.wide))
        }
        return date.formatted(.dateTime.day().month(.abbreviated).year())
    }
}

extension String {
    /// The start of a message, on one line, for a request that has no title yet.
    var firstWords: String {
        let line = split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty } ?? ""
        return line.count > 90 ? line.prefix(90).trimmingCharacters(in: .whitespaces) + "…" : line
    }
}

enum Counted {
    static func of(_ count: Int, _ one: String, _ many: String? = nil) -> String { "\(count) \(count == 1 ? one : many ?? one + "s")" }
}

extension Store {
    /// The words to call a request by, also before it has been sorted.
    func name(of request: Request) -> String {
        if !request.title.isEmpty { return request.title }
        let sources = (try? sources(of: request.id)) ?? []
        let words = sources.compactMap(\.text).map(\.firstWords).first { !$0.isEmpty }
        return words ?? sources.compactMap(\.originalName).first ?? "Untitled request"
    }
}

enum FilePanels {
    @MainActor
    static func folders(message: String, several: Bool = true) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = several
        panel.message = message
        panel.prompt = "Choose"
        return panel.runModal() == .OK ? panel.urls : []
    }

    @MainActor
    static func program(message: String) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.showsHiddenFiles = true
        panel.treatsFilePackagesAsDirectories = true
        panel.message = message
        panel.prompt = "Choose"
        panel.directoryURL = URL(fileURLWithPath: NSHomeDirectory() + "/.local/bin")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        return url
    }

    /// Saves a request as Markdown where the user says. False when they changed their mind.
    @MainActor @discardableResult
    static func export(_ request: RowID, named name: String, from assistant: Assistant) throws -> Bool {
        let text = try assistant.markdown(for: request)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.init(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = fileName(name) + ".md"
        panel.isExtensionHidden = false
        guard panel.runModal() == .OK, let url = panel.url else { return false }
        try Data(text.utf8).write(to: url, options: .atomic)
        return true
    }

    static func fileName(_ title: String) -> String {
        let cleaned = title.map { "/:\\\"<>|?*".contains($0) || $0.isNewline ? " " : String($0) }.joined()
            .split(separator: " ").joined(separator: " ").trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        return cleaned.isEmpty ? "Request" : String(cleaned.prefix(80))
    }
}

/// Opens Terminal with the command ready to paste. The app never runs it itself.
@MainActor
func openTerminal(with command: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(command, forType: .string)
    NSWorkspace.shared.open(URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app"))
}
