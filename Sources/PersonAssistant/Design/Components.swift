import AssistantCore
import SwiftUI

extension AttentionKind {
    var symbol: String {
        switch self {
        case .question: "questionmark.circle"
        case .brief: "text.badge.checkmark"
        case .report: "doc.text.magnifyingglass"
        case .stuck: "exclamationmark.triangle"
        case .permission: "hand.raised"
        case .heardRequests: "waveform"
        case .change: "arrow.triangle.branch"
        case .guide: "book"
        }
    }
}

extension RequestState {
    var symbol: String {
        switch self {
        case .draft: "square.and.pencil"
        case .preparing: "tray.and.arrow.down"
        case .needsAnswers: "questionmark.circle"
        case .investigating: "magnifyingglass"
        case .reportReady: "doc.text"
        case .approved: "checkmark.seal"
        case .changing: "hammer"
        case .changeReady: "arrow.triangle.branch"
        case .done: "checkmark"
        case .declined: "nosign"
        case .stuck: "exclamationmark.triangle"
        case .cancelled: "xmark"
        }
    }
}

/// The yellow tag. Only for something that waits on the user.
struct MarkerTag: View {
    let kind: AttentionKind
    var body: some View {
        Label(kind.label, systemImage: kind.symbol)
            .font(.smallStrong).foregroundStyle(Theme.onMarker)
            .padding(.leading, 6).padding(.trailing, 8).padding(.vertical, 3)
            .background(Theme.marker, in: RoundedRectangle(cornerRadius: 3))
            .fixedSize()
    }
}

/// How many things wait on the user. Shows nothing at zero.
struct WaitingCount: View {
    let count: Int
    var body: some View {
        if count > 0 {
            Text("\(count)").font(.system(size: 12, weight: .bold)).monospacedDigit().foregroundStyle(Theme.onMarker)
                .padding(.horizontal, 5).frame(minWidth: 20, minHeight: 18)
                .background(Theme.marker, in: RoundedRectangle(cornerRadius: 3))
                .accessibilityLabel("\(count) waiting on you")
        }
    }
}

struct StateLabel: View {
    let state: RequestState
    var body: some View {
        Label(state.label, systemImage: state.symbol).font(.system(size: 13, weight: .medium))
            .foregroundStyle(state == .stuck ? Theme.risk : Theme.ink).fixedSize()
    }
}

struct VerdictLabel: View {
    let claim: Claim
    var body: some View {
        switch claim.verdict {
        case .confirmed: Label("Confirmed", systemImage: "checkmark").font(.smallStrong).foregroundStyle(Theme.good)
        case .notConfirmed: Label("Not confirmed", systemImage: "questionmark").font(.smallStrong).foregroundStyle(Theme.second)
        case .unchecked: Label("Being checked", systemImage: "ellipsis").font(.small).foregroundStyle(Theme.third)
        }
    }
}

struct AppButtonStyle: ButtonStyle {
    enum Kind { case main, normal, quiet, risk }
    var kind: Kind = .normal
    var isSmall = false
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: kind == .main ? .semibold : .medium)).lineLimit(1)
            .padding(.horizontal, isSmall ? 9 : 13).frame(minHeight: isSmall ? 28 : 32)
            .foregroundStyle(kind == .main ? Theme.window : kind == .risk ? Theme.risk : kind == .quiet ? Theme.link : Theme.ink)
            .background(kind == .main ? Theme.ink : kind == .quiet ? .clear : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
            .overlay {
                if kind == .normal || kind == .risk {
                    RoundedRectangle(cornerRadius: 6).strokeBorder(kind == .risk ? Theme.risk : Theme.control, lineWidth: 1)
                }
            }
            .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.5)
            .contentShape(RoundedRectangle(cornerRadius: 6))
    }
}
extension ButtonStyle where Self == AppButtonStyle {
    /// One on each screen.
    static var main: AppButtonStyle { .init(kind: .main) }
    static var normal: AppButtonStyle { .init() }
    static var small: AppButtonStyle { .init(isSmall: true) }
    static var quiet: AppButtonStyle { .init(kind: .quiet, isSmall: true) }
    static var risk: AppButtonStyle { .init(kind: .risk) }
}

extension View {
    /// A plain ruled panel.
    func ledgerPanel(padding: CGFloat = 0) -> some View {
        self.padding(padding).background(Theme.panel).clipShape(RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line, lineWidth: 1))
    }
    func fieldLook() -> some View {
        textFieldStyle(.plain).font(.control).padding(.horizontal, 9).frame(minHeight: 32)
            .background(Theme.panel, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.control, lineWidth: 1))
    }
}

struct Rule: View { var body: some View { Rectangle().fill(Theme.line).frame(height: 1).accessibilityHidden(true) } }

/// "3 h 5 min", counted from a date. Updates itself each minute.
struct Waited: View {
    let since: Date
    var prefix = "Waiting"
    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            Text("\(prefix) \(Self.words(context.date.timeIntervalSince(since)))").monospacedDigit()
        }
    }
    static func words(_ seconds: Double) -> String {
        let minutes = max(0, Int(seconds / 60))
        if minutes < 1 { return "under a minute" }
        if minutes < 60 { return "\(minutes) min" }
        if minutes < 1440 { return minutes % 60 == 0 ? "\(minutes / 60) h" : "\(minutes / 60) h \(minutes % 60) min" }
        return "\(minutes / 1440) day\(minutes / 1440 == 1 ? "" : "s")"
    }
}

/// Copies text, and says so for a moment.
struct CopyButton: View {
    var title = "Copy"
    let text: () -> String
    @State private var isCopied = false
    init(_ title: String = "Copy", text: @escaping @autoclosure () -> String) { self.title = title; self.text = text }
    var body: some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text(), forType: .string)
            isCopied = true
            Task { try? await Task.sleep(for: .seconds(2)); isCopied = false }
        } label: { Label(isCopied ? "Copied" : title, systemImage: isCopied ? "checkmark" : "doc.on.doc") }
            .buttonStyle(.small)
    }
}

struct EmptyNote: View {
    let title: String, detail: String
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.readingStrong).foregroundStyle(Theme.ink)
            Text(detail).font(.reading).foregroundStyle(Theme.second)
        }.frame(maxWidth: .infinity, alignment: .leading).padding(16).ledgerPanel()
    }
}
