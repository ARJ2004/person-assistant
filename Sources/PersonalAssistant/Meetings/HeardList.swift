import AssistantCore
import SwiftUI

/// The requests heard in a meeting, to keep, merge or drop one by one.
struct HeardList: View {
    @Environment(AppModel.self) private var model
    @AppStorage("startsKeptRequests") private var startsAtOnce = true
    let meeting: Meeting
    let heard: [HeardRequest]
    let segments: [Segment]
    let play: ((Double) -> Void)?

    var body: some View {
        let open = heard.filter { $0.state == .open }
        VStack(spacing: 0) {
            // Dropped ones only take room once everything is sorted.
            ForEach(heard.filter { $0.state != .dropped || open.isEmpty }) { item in
                if item.id != heard.first(where: { $0.state != .dropped || open.isEmpty })?.id { Rule() }
                HeardRow(meeting: meeting, heard: item, others: open.filter { $0.id != item.id }, isChecked: isChecked(item),
                         startsAtOnce: startsAtOnce, play: play)
            }
        }.ledgerPanel()
        if !open.isEmpty {
            MainAndActions {
                Text("Each one you keep becomes a request of its own, with its quote. Dropped ones stay in the transcript.")
                    .font(.control).lineSpacing(2).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
                Toggle("Start each one I keep", isOn: $startsAtOnce).font(.control)
                    .help("When this is off, a kept request waits as a draft")
            }
        }
    }

    private func isChecked(_ item: HeardRequest) -> Bool {
        segments.first { $0.start == item.start && $0.speaker == item.speaker }?.confirmed ?? false
    }
}

private struct HeardRow: View {
    @Environment(AppModel.self) private var model
    let meeting: Meeting
    let heard: HeardRequest
    let others: [HeardRequest]
    let isChecked: Bool, startsAtOnce: Bool
    let play: ((Double) -> Void)?
    @State private var isBusy = false

    private var isOpen: Bool { heard.state == .open }

    var body: some View {
        FactColumns(widths: isOpen ? [nil, 250] : [nil, 130], spacing: 24, smallestRest: 260) {
            words
            if isOpen { choices } else { kept }
        }.padding(.horizontal, 20).padding(.vertical, 17)
    }

    private var words: some View {
        VStack(alignment: .leading, spacing: 8) {
            if isOpen { MarkerTag(kind: .heardRequests) } else {
                Label(heard.state == .kept ? "Kept as a new request" : heard.state == .merged ? "Merged into another request" : "Dropped",
                      systemImage: heard.state == .dropped ? "xmark" : "checkmark").font(.controlStrong).foregroundStyle(Theme.second)
            }
            Text(verbatim: heard.title).font(.section).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
            MarkedText(text: "\u{201C}\(heard.quote)\u{201D}", isChecked: isChecked || !isOpen, font: .client).lineSpacing(5)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Text(verbatim: heard.speaker).font(.control).foregroundStyle(Theme.second)
                if let play {
                    Button { play(heard.start) } label: { Label("Play from \(Clock.short(heard.start))", systemImage: "play.fill") }.buttonStyle(.quiet)
                } else { Text(verbatim: "at \(Clock.short(heard.start))").font(.control).monospacedDigit().foregroundStyle(Theme.second) }
            }
        }.foregroundStyle(Theme.ink).frame(maxWidth: .infinity, alignment: .leading)
    }

    private var choices: some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Project").font(.controlStrong)
                Picker("Project", selection: Binding(get: { heard.projectID }, set: { id in
                    act { try model.assistant.setProject(id, ofHeard: heard.id, in: meeting.id) }
                })) { ForEach(model.projects) { Text(verbatim: $0.name).tag($0.id) } }.labelsHidden()
            }
            WrappingRow(spacing: 7, lineSpacing: 7) {
                Button { keep([heard.id]) } label: { Label("Keep", systemImage: "checkmark") }.buttonStyle(.small)
                Button { act { try model.assistant.drop(heard.id, in: meeting.id) } } label: { Label("Drop", systemImage: "xmark") }.buttonStyle(.small)
                if !others.isEmpty { merge }
            }
        }.foregroundStyle(Theme.ink).disabled(isBusy).frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Both are kept as one request. The other one gives it its name.
    private var merge: some View {
        Menu {
            ForEach(others) { other in
                Button { keep([other.id, heard.id]) } label: { Text(verbatim: other.title) }.disabled(other.projectID != heard.projectID)
            }
        } label: { Label("Merge into…", systemImage: "arrow.triangle.merge") }
            .menuStyle(.button).buttonStyle(.small).fixedSize().help("Keeps both as one request. They have to be for the same project")
    }

    private var kept: some View {
        VStack {
            if let request = heard.requestID, model.request(request) != nil {
                Button("Open request") { model.screen = .request(request) }.buttonStyle(.small)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func keep(_ ids: [RowID]) { act { _ = try await model.assistant.keep(ids, in: meeting.id, start: startsAtOnce) } }
    private func act(_ action: @escaping @MainActor () async throws -> Void) {
        isBusy = true
        model.perform {
            defer { isBusy = false }
            try await action()
        }
    }
}

/// Numbers, dates and names that are easy to mishear.
struct WordsToCheck: View {
    let lines: [LineToCheck]
    @State private var showsAll = false

    var body: some View {
        if !lines.isEmpty {
            let first = lines.filter(\.isInRequest).count
            AsideSection(title: "Check these words") {
                Text("Numbers, dates and names are easy to mishear.").font(.control).foregroundStyle(Theme.second)
                    .fixedSize(horizontal: false, vertical: true)
                LazyVStack(alignment: .leading, spacing: 10) {
                    ForEach(showsAll ? lines : Array(lines.prefix(max(4, min(first, 8))))) { LineCheckRow(line: $0) }
                }
                if lines.count > max(4, min(first, 8)) {
                    Button(showsAll ? "Show fewer" : "Show all \(lines.count) lines") { showsAll.toggle() }.buttonStyle(.quiet).padding(.leading, -9)
                }
            }
        }
    }
}

private struct LineCheckRow: View {
    @Environment(AppModel.self) private var model
    let line: LineToCheck
    @State private var isFixing = false
    @State private var text = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if isFixing {
                GrowingText(text: $text, label: "The corrected line", font: .systemFont(ofSize: 13), minHeight: 50, sendsOnReturn: true, focusesOnAppear: true,
                            onSend: save, onCancel: { isFixing = false })
                HStack(spacing: 6) {
                    Button("Save", action: save).buttonStyle(.small)
                    Button("Close") { isFixing = false }.buttonStyle(.quiet).keyboardShortcut(.cancelAction)
                }
            } else {
                Text(verbatim: "\(Clock.short(line.segment.start))  \(line.segment.speaker)").font(.small).monospacedDigit().foregroundStyle(Theme.third)
                WrappingRow(spacing: 5, lineSpacing: 5) {
                    ForEach(line.words, id: \.self) { word in
                        Text(verbatim: word).font(.reading).foregroundStyle(Theme.onMarker).padding(.horizontal, 4)
                            .background(Theme.marker, in: RoundedRectangle(cornerRadius: 2))
                    }
                }
                HStack(spacing: 6) {
                    Button("Right") { confirm(line.segment) }.buttonStyle(.small).help("These words are as they were said")
                    Button("Fix") {
                        text = line.segment.text
                        isFixing = true
                    }.buttonStyle(.small)
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func confirm(_ segment: Segment) {
        var segment = segment
        segment.confirmed = true
        model.perform { [segment] in try model.assistant.correct(segment) }
    }
    private func save() {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return }
        var segment = line.segment
        segment.text = words
        confirm(segment)
        isFixing = false
    }
}

struct RecordingPart: View {
    @Environment(AppModel.self) private var model
    let meeting: Meeting
    let hasText: Bool
    let player: MeetingPlayer
    let play: ((Double) -> Void)?
    @State private var removing: MeetingRemoval?

    var body: some View {
        if model.recorder.recordingID != meeting.id {
            AsideSection(title: "Recording") {
                Text(meeting.audioFolder == nil ? "The recording was deleted. The text stays."
                     : (meeting.duration > 0 ? "\(Clock.words(meeting.duration)), kept" : "Kept") + " on this Mac only. It's turned into text on this Mac.")
                    .font(.control).lineSpacing(2).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
                WrappingRow {
                    if let play, meeting.state != .failed {
                        Button { play(0) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(.small)
                    }
                    if hasText, meeting.audioFolder != nil { Button("Delete recording, keep text") { removing = .sound }.buttonStyle(.small) }
                    Button(hasText ? "Delete both" : "Delete meeting") { removing = .everything }.buttonStyle(AppButtonStyle(kind: .risk, isSmall: true))
                }.disabled(model.recorder.speech.jobs[meeting.id] != nil)
            }
            .meetingRemoval($removing, meeting: meeting, player: player)
        }
    }
}
