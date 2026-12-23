import AppKit
import AssistantCore
import SwiftUI

/// Opens a file of the project at a line in the user's editor.
struct FileButton: View {
    @Environment(AppModel.self) private var model
    let path: String, line: Int, projectID: RowID?
    var quote = ""

    var body: some View {
        Button { if let projectID { model.openCode(path, line: line, project: projectID) } } label: {
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: "curlybraces").font(.system(size: 10)).accessibilityHidden(true)
                Text(verbatim: "\(path):\(line)").font(.code).multilineTextAlignment(.leading).fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(Theme.link).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(quote.isEmpty ? "Open \(path) at line \(line)" : quote)
        .accessibilityLabel(Text(verbatim: "Open \(path) at line \(line)"))
        .contextMenu {
            Button("Copy path") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString("\(path):\(line)", forType: .string)
            }
        }
    }
}

/// A heading for a part of a side column.
struct AsideSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 9) {
            Text(title).font(.readingStrong).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
            content
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Lines of text with a dot or a number in front.
struct PointList: View {
    let points: [String]
    var isNumbered = false
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(Array(points.enumerated()), id: \.offset) { index, point in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(verbatim: isNumbered ? "\(index + 1)." : "•").font(.reading).monospacedDigit().foregroundStyle(Theme.second)
                        .frame(minWidth: isNumbered ? 18 : 8, alignment: .trailing).accessibilityHidden(!isNumbered)
                    Text(verbatim: point).font(.reading).lineSpacing(3).foregroundStyle(Theme.ink).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

/// Something worth knowing before going on. `needsUser` makes it yellow, so use it only when it waits on the user.
struct NoticeRow<Actions: View>: View {
    let text: String
    var detail = ""
    var symbol = "info.circle"
    var isRisk = false
    var needsUser = false
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).font(.system(size: 14)).foregroundStyle(isRisk ? Theme.risk : Theme.second)
                .padding(.top, 2).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: text).font(.readingStrong).foregroundStyle(Theme.ink).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                if !detail.isEmpty {
                    Text(verbatim: detail).font(.control).lineSpacing(2).foregroundStyle(Theme.second).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                WrappingRow { actions }.padding(.top, 6)
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(needsUser ? Theme.markerSoft : Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line, lineWidth: 1))
        .accessibilityElement(children: .contain)
    }
}
extension NoticeRow where Actions == EmptyView {
    init(text: String, detail: String = "", symbol: String = "info.circle", isRisk: Bool = false) {
        self.init(text: text, detail: detail, symbol: symbol, isRisk: isRisk, needsUser: false) { EmptyView() }
    }
}

/// The strip under the header that says where things stand and what can be done.
struct StandingBar<Actions: View, More: View>: View {
    let title: String
    var detail = ""
    var needsUser = false
    @ViewBuilder var actions: Actions
    @ViewBuilder var more: More

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            MainAndActions {
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: title).font(.section).foregroundStyle(Theme.ink).fixedSize(horizontal: false, vertical: true)
                        .textSelection(.enabled).accessibilityAddTraits(.isHeader)
                    if !detail.isEmpty {
                        Text(verbatim: detail).font(.control).lineSpacing(2).foregroundStyle(Theme.second)
                            .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                    }
                }
                WrappingRow { actions }
            }
            more
        }
        .padding(.horizontal, 36).padding(.vertical, 14).frame(maxWidth: .infinity, alignment: .leading)
        .background(needsUser ? Theme.markerSoft : Theme.panel)
        .overlay(alignment: .bottom) { Rule() }
    }
}
extension StandingBar where More == EmptyView {
    init(title: String, detail: String = "", needsUser: Bool = false, @ViewBuilder actions: () -> Actions) {
        self.init(title: title, detail: detail, needsUser: needsUser, actions: actions) { EmptyView() }
    }
}

/// Words on the left and buttons on the right, or below when there isn't room.
struct MainAndActions: Layout {
    var spacing: CGFloat = 20
    var smallestMain: CGFloat = 300

    private func sizes(_ width: CGFloat, _ subviews: Subviews) -> (main: CGSize, actions: CGSize, isBeside: Bool) {
        guard subviews.count > 1 else { return (subviews.first?.sizeThatFits(.init(width: width, height: nil)) ?? .zero, .zero, true) }
        let ideal = subviews[1].sizeThatFits(.unspecified)
        if ideal.width + spacing + smallestMain <= width {
            return (subviews[0].sizeThatFits(.init(width: width - ideal.width - spacing, height: nil)), ideal, true)
        }
        return (subviews[0].sizeThatFits(.init(width: width, height: nil)), subviews[1].sizeThatFits(.init(width: width, height: nil)), false)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width(or: 700)
        let (main, actions, isBeside) = sizes(width, subviews)
        let gap: CGFloat = actions.height > 0 ? 10 : 0
        return CGSize(width: width, height: isBeside ? max(main.height, actions.height) : main.height + gap + actions.height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let (main, actions, isBeside) = sizes(bounds.width, subviews)
        guard let first = subviews.first else { return }
        if isBeside {
            first.place(at: CGPoint(x: bounds.minX, y: bounds.midY - main.height / 2),
                        proposal: .init(width: bounds.width - (actions.width > 0 ? actions.width + spacing : 0), height: main.height))
            if subviews.count > 1 {
                subviews[1].place(at: CGPoint(x: bounds.maxX - actions.width, y: bounds.midY - actions.height / 2), proposal: .init(actions))
            }
        } else {
            first.place(at: bounds.origin, proposal: .init(width: bounds.width, height: main.height))
            subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + main.height + 10), proposal: .init(width: bounds.width, height: actions.height))
        }
    }
}

/// A round button that shows whether it's the chosen one.
struct RadioMark: View {
    let isOn: Bool
    var body: some View {
        Circle().strokeBorder(isOn ? Theme.ink : Theme.control, lineWidth: isOn ? 5 : 1.5)
            .background(Theme.panel, in: Circle()).frame(width: 16, height: 16).accessibilityHidden(true)
    }
}

/// A small button that stays pressed, for choosing one of a few.
struct ToggleStyleButton: ButtonStyle {
    let isOn: Bool
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size: 13, weight: isOn ? .semibold : .medium)).foregroundStyle(Theme.ink).lineLimit(1)
            .padding(.horizontal, 11).frame(minHeight: 28)
            .background(isOn ? Theme.selected : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isOn ? Theme.ink : Theme.control, lineWidth: 1))
            .opacity(configuration.isPressed ? 0.75 : 1).contentShape(RoundedRectangle(cornerRadius: 6))
    }
}

/// Underlined tabs. One that can't be opened yet says so.
struct TabRow<Tab: Hashable>: View {
    struct Item: Identifiable {
        var tab: Tab, title: String
        var isOpen = true
        var isDone = false
        var count = 0
        var id: Tab { tab }
    }
    let items: [Item]
    let current: Tab?
    let pick: (Tab) -> Void

    var body: some View {
        WrappingRow(spacing: 22, lineSpacing: 0) {
            ForEach(items) { item in
                if item.isOpen {
                    Button { pick(item.tab) } label: { label(item) }.buttonStyle(.plain)
                        .accessibilityAddTraits(item.tab == current ? [.isSelected] : [])
                } else {
                    Text(verbatim: item.title).font(.control).foregroundStyle(Theme.third).frame(minHeight: 34)
                }
            }
        }
    }

    private func label(_ item: Item) -> some View {
        let isOn = item.tab == current
        return HStack(spacing: 6) {
            if item.isDone, !isOn { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).accessibilityLabel("Done") }
            Text(verbatim: item.title).font(.system(size: 13, weight: isOn ? .semibold : .regular))
            WaitingCount(count: item.count)
        }
        .foregroundStyle(isOn ? Theme.ink : Theme.second).frame(minHeight: 34)
        .overlay(alignment: .bottom) { Rectangle().fill(isOn ? Theme.ink : .clear).frame(height: 2) }
        .contentShape(Rectangle())
    }
}

/// The icon button for more actions.
struct MoreMenu<Content: View>: View {
    var label = "More"
    @ViewBuilder var content: Content
    var body: some View {
        Menu { content } label: { Image(systemName: "ellipsis.circle").font(.system(size: 15)) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().foregroundStyle(Theme.second)
            .accessibilityLabel(label).help(label)
    }
}

/// An icon with no words. The label is read out and shown as help.
struct SymbolButton: View {
    let label: String, symbol: String
    var action: () -> Void
    init(_ label: String, symbol: String, action: @escaping () -> Void) { self.label = label; self.symbol = symbol; self.action = action }
    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(.system(size: 12)).foregroundStyle(Theme.second).frame(width: 26, height: 24)
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel(label).help(label)
    }
}

/// Any code or script: monospaced, scrolls both ways, never wraps.
struct CodeBox: View {
    let text: String
    var maxHeight: CGFloat = 320
    /// Text that's narrower than the box would otherwise be drawn in its middle. Scroll bars that are always
    /// shown need a little of the width.
    @State private var width: CGFloat = 0
    var body: some View {
        ScrollView([.horizontal, .vertical]) {
            Text(verbatim: text).font(.code).lineSpacing(3).foregroundStyle(Theme.ink).textSelection(.enabled)
                .fixedSize().padding(.horizontal, 16).padding(.vertical, 13).frame(minWidth: max(0, width - 18), alignment: .leading)
        }
        .background {
            GeometryReader { box in
                Color.clear.onAppear { width = box.size.width }.onChange(of: box.size.width) { width = box.size.width }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: maxHeight, alignment: .topLeading).fixedSize(horizontal: false, vertical: true)
        .background(Theme.code)
    }
}

/// What a run is doing, how long it has been at it, and Stop.
struct LiveLine: View {
    let live: LiveRun
    var stop: (() -> Void)?
    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small).accessibilityHidden(true)
            Text(verbatim: live.activity).font(.control).foregroundStyle(Theme.ink).lineLimit(2)
            TimelineView(.periodic(from: live.startedAt, by: 1)) { context in
                Text(verbatim: Clock.short(context.date.timeIntervalSince(live.startedAt))).font(.small).monospacedDigit().foregroundStyle(Theme.third)
            }
            if let stop {
                Button(action: stop) { Label("Stop", systemImage: "stop.fill") }.buttonStyle(.small)
                    .keyboardShortcut(".", modifiers: .command).help("Stop (Command-period)")
            }
        }
        .accessibilityElement(children: .contain)
    }
}

enum Clock {
    /// 06:12, or 1:06:12 for an hour and more.
    static func short(_ seconds: Double) -> String {
        let total = seconds.isFinite ? max(0, Int(seconds)) : 0
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%02d:%02d", total / 60, total % 60)
    }
    /// "34 minutes", for how long something lasted.
    static func words(_ seconds: Double) -> String {
        let minutes = Int((max(0, seconds) / 60).rounded())
        if seconds < 60 { return "Under a minute" }
        if minutes < 60 { return minutes == 1 ? "1 minute" : "\(minutes) minutes" }
        let rest = minutes % 60
        return "\(minutes / 60) h" + (rest == 0 ? "" : " \(rest) min")
    }
}

extension [String] {
    /// "a, b and c"
    var joinedWithAnd: String { count < 2 ? first ?? "" : dropLast().joined(separator: ", ") + " and " + self[count - 1] }
}

extension String {
    /// For a day in the middle of a sentence. Names of months keep their capital.
    var inSentence: String { hasPrefix("Today") || hasPrefix("Yesterday") ? prefix(1).lowercased() + dropFirst() : self }
}

extension Date {
    /// "Today, 15:00", "Yesterday, 15:00" or "24 Dec, 15:00".
    var plain: String {
        let calendar = Calendar.current, time = formatted(date: .omitted, time: .shortened)
        if calendar.isDateInToday(self) { return "Today, \(time)" }
        if calendar.isDateInYesterday(self) { return "Yesterday, \(time)" }
        let isThisYear = calendar.isDate(self, equalTo: Date(), toGranularity: .year)
        return "\(formatted(isThisYear ? .dateTime.day().month() : .dateTime.day().month().year())), \(time)"
    }
}

/// The run of one owner. Read once after each saved change, so text that arrives a few times a second never
/// causes a database read.
struct RunWatch: Equatable {
    var runID: RowID
    var waiting: LiveRun
}

extension AppModel {
    func runWatch(_ owner: RowID) -> RunWatch? {
        guard let activity = activity(of: owner) else { return nil }
        if let run = (try? store.openRun(of: owner)) ?? nil { return RunWatch(runID: run.id, waiting: activity) }
        return ((try? store.changes(of: owner)) ?? []).last.map { RunWatch(runID: $0.id, waiting: activity) }
    }
    func current(_ watch: RunWatch) -> LiveRun { live[watch.runID] ?? watch.waiting }

    func engine(of project: Project?) -> EngineID { project?.engine ?? settings.engine }
}

/// Text that hasn't been sent yet. It outlives the screen it's typed on, so going to look at something else loses nothing.
@MainActor @Observable
final class WorkDrafts {
    static let shared = WorkDrafts()
    @ObservationIgnored private var requests: [RowID: RequestDrafts] = [:]
    /// What the list of chats is searched for.
    var chatSearch = ""
    /// By chat id. A new chat uses "new".
    var chats: [String: String] = [:]

    func request(_ id: RowID) -> RequestDrafts {
        if let found = requests[id] { return found }
        let made = RequestDrafts()
        requests[id] = made
        return made
    }
}

@MainActor @Observable
final class RequestDrafts {
    var answers = AnswerSheet()
    private var briefDraft: BriefDraft?
    var isEditingBrief = false
    /// The guess that "Change" was pressed on, so its box takes the focus.
    var briefRowToEdit: UUID?
    var change = ""
    var question = ""
    var declineReason = ""
    var fix = ""
    /// The option looked at, and the report it belongs to. A newer report starts from its first one again.
    private var option: (report: RowID, index: Int)?
    /// Goes up when "Ask more" is pressed at the top, so the box below the report takes the focus.
    var askRequests = 0
    /// The reply as the user changed it, by report and language.
    var replies: [String: String] = [:]

    func brief(for brief: Brief) -> BriefDraft {
        if let briefDraft, briefDraft.briefID == brief.id { return briefDraft }
        let made = BriefDraft(brief)
        // Later, because this is asked for while a screen is being drawn.
        Task { if self.briefDraft?.briefID != brief.id { self.briefDraft = made } }
        return made
    }
    func save(_ draft: BriefDraft) { briefDraft = draft }

    func option(of report: Report) -> Int {
        guard let option, option.report == report.id, report.body.options.indices.contains(option.index) else { return 0 }
        return option.index
    }
    func choose(_ index: Int, of report: Report) { option = (report.id, index) }
}

extension Int {
    /// Options are called A, B and C.
    var optionLetter: String { UnicodeScalar(UInt8(65 + Swift.min(25, Swift.max(0, self)))).description }
}
