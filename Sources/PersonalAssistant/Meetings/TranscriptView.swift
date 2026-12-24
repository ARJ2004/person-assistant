import AppKit
import AssistantCore
import SwiftUI

/// The whole text of a meeting: correct it, name the speakers, and mark which project each part is for.
struct TranscriptView: View {
    @Environment(AppModel.self) private var model
    let meeting: Meeting
    let segments: [Segment]
    let play: ((Double) -> Void)?
    @State private var filter = TranscriptFilter.all
    /// Lines that show what was heard.
    @State private var opened: Set<RowID>
    @State private var chosen: Set<RowID> = []
    @State private var lastChosen: RowID?
    @State private var editing: RowID?
    @State private var text = ""
    @State private var words = ""
    @State private var speaker: String?
    @State private var newName = ""

    init(meeting: Meeting, segments: [Segment], play: ((Double) -> Void)?, opened: Set<RowID> = []) {
        self.meeting = meeting
        self.segments = segments
        self.play = play
        _opened = State(initialValue: opened)
    }

    private var isShared: Bool { meeting.projectIDs.count > 1 }
    private var projects: [Project] { meeting.projectIDs.compactMap { model.project($0) } }
    private var shown: [Segment] {
        let words = words.trimmingCharacters(in: .whitespaces)
        guard !words.isEmpty || filter != .all else { return segments }
        return segments.filter { filter.shows($0) && (words.isEmpty || $0.text.localizedStandardContains(words) || $0.speaker.localizedStandardContains(words)) }
    }

    var body: some View {
        VStack(spacing: 0) {
            TranscriptNotes(meeting: meeting, segments: segments, projects: projects, filter: $filter).padding(.horizontal, 36).padding(.top, 10)
            tools.padding(.horizontal, 36).padding(.vertical, 10)
            Rule()
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    ForEach(shown) { segment in
                        TranscriptRow(
                            segment: segment, projects: isShared ? projects : [], isChosen: chosen.contains(segment.id),
                            isEditing: editing == segment.id, isOpen: opened.contains(segment.id), isLocked: meeting.isTextBeingMadeAgain, text: $text, play: play,
                            choose: { choose(segment) }, edit: { text = segment.text; editing = segment.id },
                            save: { save(segment) }, close: { editing = nil },
                            open: { if opened.remove(segment.id) == nil { opened.insert(segment.id) } },
                            putBack: {
                                opened.remove(segment.id)
                                model.perform { try model.assistant.putBack(segment.id, in: meeting.id) }
                            },
                            accept: { words in
                                var fixed = segment
                                fixed.text = words
                                fixed.confirmed = true
                                model.perform { [fixed] in try model.assistant.correct(fixed) }
                            },
                            rename: { newName = segment.speaker; speaker = segment.speaker },
                            mark: { mark($0, only: segment.id) }, markOn: { markOn($0, from: segment.id) })
                    }
                    if shown.isEmpty { Text(words.isEmpty ? "No line is left here." : "No line has these words.").font(.reading).foregroundStyle(Theme.second).padding(.vertical, 14) }
                }.padding(.horizontal, 36).padding(.top, 8).padding(.bottom, 36).frame(maxWidth: 1040, alignment: .leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .foregroundStyle(Theme.ink)
        .alert("Who is this?", isPresented: Binding(get: { speaker != nil }, set: { if !$0 { speaker = nil } }), presenting: speaker) { old in
            TextField("Name", text: $newName)
            Button("Rename everywhere") { model.perform { try model.assistant.renameSpeaker(old, to: newName, in: meeting.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(verbatim: "Every line of \($0) in this meeting gets the new name. Two speakers with the same name become one.") }
    }

    // MARK: Tools

    private var tools: some View {
        MainAndActions(smallestMain: 200) {
            if meeting.isTextBeingMadeAgain {
                Text("This text is being made again. You can correct lines in the new one.").font(.control).foregroundStyle(Theme.second)
                    .fixedSize(horizontal: false, vertical: true)
            } else if isShared { markWords } else {
                Text("Press a line's pencil to correct it, or a name to say who it is.").font(.control).foregroundStyle(Theme.second)
                    .fixedSize(horizontal: false, vertical: true)
            }
            WrappingRow {
                if isShared, !chosen.isEmpty {
                    ForEach(projects) { project in
                        Button { mark(project.id, chosen) } label: { Text(verbatim: "For \(project.name)") }.buttonStyle(.small)
                    }
                    Button("For neither") { mark(nil, chosen) }.buttonStyle(.small)
                }
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 11)).foregroundStyle(Theme.third).accessibilityHidden(true)
                    TextField("Find in the text", text: $words).textFieldStyle(.plain).font(.control).frame(width: 130).onExitCommand { words = "" }
                }.padding(.horizontal, 9).frame(height: 28).background(Theme.panel, in: RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.control, lineWidth: 1))
                CopyButton("Copy text", text: segments.map { "\(Clock.short($0.start)) \($0.speaker): \($0.text)" }.joined(separator: "\n"))
            }
        }
    }

    private var markWords: some View {
        let left = TranscriptMarks.unmarked(segments, projects: meeting.projectIDs)
        return Text(chosen.isEmpty
                    ? (left == 0 ? "Every line belongs to a project." : "\(left) of \(segments.count) lines belong to no project yet.")
                        + " Choose lines, or use the menu of a line for everything after it."
                    : "\(chosen.count) \(chosen.count == 1 ? "line" : "lines") chosen. Shift-click chooses everything in between.")
            .font(.control).lineSpacing(2).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
    }

    // MARK: Doing

    private func choose(_ segment: Segment) {
        if NSApp.currentEvent?.modifierFlags.contains(.shift) == true, let lastChosen {
            chosen.formUnion(TranscriptMarks.between(lastChosen, segment.id, in: shown))
        } else if chosen.contains(segment.id) { chosen.remove(segment.id) } else { chosen.insert(segment.id) }
        lastChosen = segment.id
    }
    private func mark(_ project: RowID?, only id: RowID) { mark(project, [id]) }
    private func mark(_ project: RowID?, _ ids: Set<RowID>) { save(TranscriptMarks.assign(project, to: ids, in: segments)) }
    private func markOn(_ project: RowID?, from id: RowID) { save(TranscriptMarks.assign(project, from: id, in: segments)) }

    /// Only the marks, all in one go, so marking half a meeting is one change and not hundreds.
    private func save(_ lines: [Segment]) {
        chosen = []
        lastChosen = nil
        guard lines != segments else { return }
        model.perform { try model.assistant.saveMarks(lines, of: meeting.id) }
    }
    private func save(_ segment: Segment) {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard editing == segment.id, !words.isEmpty else { return }
        editing = nil
        guard words != segment.text else { return }
        var fixed = segment
        fixed.text = words
        fixed.confirmed = true
        model.perform { [fixed] in try model.assistant.correct(fixed) }
    }
}

private struct TranscriptRow: View {
    let segment: Segment
    /// The meeting's projects when there are two. Empty when there's nothing to mark.
    let projects: [Project]
    let isChosen: Bool, isEditing: Bool
    /// Shows what was heard under the line.
    let isOpen: Bool
    /// The text is being made again, so nothing can be corrected now.
    let isLocked: Bool
    @Binding var text: String
    let play: ((Double) -> Void)?
    let choose: () -> Void, edit: () -> Void, save: () -> Void, close: () -> Void
    let open: () -> Void, putBack: () -> Void
    /// Takes these words as what was said.
    let accept: (String) -> Void
    let rename: () -> Void
    let mark: (RowID?) -> Void, markOn: (RowID?) -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if !projects.isEmpty {
                Button(action: choose) {
                    Image(systemName: isChosen ? "checkmark.square.fill" : "square").font(.system(size: 14)).foregroundStyle(isChosen ? Theme.ink : Theme.control)
                        .frame(width: 20, height: 22).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel(isChosen ? "Chosen" : "Choose this line").accessibilityAddTraits(isChosen ? [.isSelected] : [])
            }
            time.frame(width: 62, alignment: .leading)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Button(action: rename) { Text(verbatim: segment.speaker).font(.controlStrong) }.buttonStyle(.plain).help("Say who this is")
                    if !projects.isEmpty { tag }
                    if segment.confirmed {
                        Label("Checked", systemImage: "checkmark").font(.small).foregroundStyle(Theme.good).accessibilityLabel("Checked by you")
                    }
                    if segment.heardText != nil { heardSwitch }
                }
                if isEditing { editor } else {
                    MarkedText(text: segment.text, isChecked: segment.confirmed, heard: segment.heardText).lineSpacing(4).fixedSize(horizontal: false, vertical: true)
                    if isOpen, let heard = segment.heardText { asHeard(heard) }
                    if let why = segment.unclear { unclear(why) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            if !isEditing {
                if !isLocked { SymbolButton("Correct this line", symbol: "pencil", action: edit) }
                if !projects.isEmpty { menu }
            }
        }
        .padding(.vertical, 9).padding(.horizontal, 8).background(isChosen ? Theme.selected : .clear, in: RoundedRectangle(cornerRadius: 6))
    }

    // MARK: What was heard

    private var heardSwitch: some View {
        Button(action: open) {
            HStack(spacing: 3) {
                Text(segment.fix == .user ? "Changed by you" : "Corrected")
                Image(systemName: isOpen ? "chevron.up" : "chevron.down").font(.system(size: 8, weight: .semibold)).accessibilityHidden(true)
            }.font(.small).foregroundStyle(Theme.second).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(isOpen ? "Hide what was heard" : "Show what was heard").accessibilityHint(isOpen ? "Hides what was heard" : "Shows what was heard")
    }

    private func asHeard(_ heard: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            version("As heard", heard)
            if let other { version("The other model heard", other) }
            if !isLocked { Button("Put back what was heard", action: putBack).buttonStyle(.small).padding(.top, 2) }
        }
        .padding(.leading, 10).padding(.vertical, 4).overlay(alignment: .leading) { Rectangle().fill(Theme.line).frame(width: 2) }.padding(.top, 4)
    }

    private func version(_ title: String, _ words: String) -> some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(title).font(.small).foregroundStyle(Theme.third)
            Text(verbatim: words).font(.control).lineSpacing(2).foregroundStyle(Theme.second).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
        }
    }
    /// Only when it says something else than the line and what was heard at first.
    private var other: String? {
        segment.otherText.flatMap { other in
            [segment.text, segment.heardText ?? segment.text].contains { WordDiff.changed(in: other, from: $0).isEmpty && WordDiff.changed(in: $0, from: other).isEmpty } ? nil : other
        }
    }

    /// Yellow, because only the user can tell what was said.
    private func unclear(_ why: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            WrappingRow(spacing: 8, lineSpacing: 5) {
                WaitingTag(title: "Check this")
                if !why.isEmpty { Text(verbatim: why).font(.control).foregroundStyle(Theme.second).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
                if let play {
                    Button { play(segment.start) } label: { Label("Play from \(Clock.short(segment.start))", systemImage: "play.fill") }.buttonStyle(.quiet)
                }
                if !isLocked { Button("It's right") { accept(segment.text) }.buttonStyle(.quiet).help("The line is as it was said") }
            }
            if let other, !isOpen {
                HStack(alignment: .bottom, spacing: 10) {
                    version("The other model heard", other)
                    if !isLocked { Button("Use this") { accept(other) }.buttonStyle(.quiet) }
                }
            }
        }.padding(.top, 5)
    }

    @ViewBuilder private var time: some View {
        let clock = Clock.short(segment.start)
        if let play {
            Button { play(segment.start) } label: {
                HStack(spacing: 4) {
                    Image(systemName: "play.fill").font(.system(size: 8)).accessibilityHidden(true)
                    Text(verbatim: clock).font(.small).monospacedDigit()
                }.foregroundStyle(Theme.link).frame(minHeight: 20).contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityLabel("Play from \(clock)").help("Play from here")
        } else { Text(verbatim: clock).font(.small).monospacedDigit().foregroundStyle(Theme.third).frame(minHeight: 20) }
    }

    private var tag: some View {
        let project = projects.first { $0.id == segment.projectID }
        return Text(verbatim: project?.name ?? "No project").font(.small).foregroundStyle(project == nil ? Theme.third : Theme.ink)
            .padding(.horizontal, 6).frame(minHeight: 18)
            .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(project == nil ? Theme.line : Theme.control, lineWidth: 1))
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 6) {
            GrowingText(text: $text, label: "The corrected line", minHeight: 44, sendsOnReturn: true, focusesOnAppear: true, onSend: save, onCancel: close)
            if let other { version("The other model heard", other) }
            HStack(spacing: 6) {
                Button("Save", action: save).buttonStyle(.small)
                Button("Close", action: close).buttonStyle(.quiet).keyboardShortcut(.cancelAction)
            }
        }
    }

    private var menu: some View {
        MoreMenu(label: "Say which project this is for") {
            Section("From here on") {
                ForEach(projects) { project in Button { markOn(project.id) } label: { Text(verbatim: project.name) } }
                Button("Neither") { markOn(nil) }
            }
            Section("Only this line") {
                ForEach(projects) { project in Button { mark(project.id) } label: { Text(verbatim: project.name) } }
                Button("Neither") { mark(nil) }
            }
        }.frame(width: 24)
    }
}
