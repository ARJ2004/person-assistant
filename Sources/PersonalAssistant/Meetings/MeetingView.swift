import AssistantCore
import MeetingKit
import SwiftUI

/// One meeting: the requests heard in it, its text and its sound.
struct MeetingView: View {
    let meetingID: RowID
    var body: some View { MeetingScreen(meetingID: meetingID).id(meetingID) }
}

enum MeetingTab: Hashable { case requests, transcript }

struct MeetingScreen: View {
    @Environment(AppModel.self) private var model
    let meetingID: RowID
    /// For pictures: lines that show what was heard from the start.
    private let opened: Set<RowID>
    @State private var meeting: Meeting?
    @State private var segments: [Segment] = []
    @State private var heard: [HeardRequest] = []
    @State private var watch: RunWatch?
    @State private var toCheck: [LineToCheck] = []
    @State private var isGone = false
    @State private var picked: MeetingTab?
    @State private var player = MeetingPlayer()
    @State private var asksAgain = false
    /// The better model is wanted, not only another try.
    @State private var wantsBetter = false

    init(meetingID: RowID, tab: MeetingTab? = nil, opened: Set<RowID> = []) {
        self.meetingID = meetingID
        self.opened = opened
        _picked = State(initialValue: tab)
    }

    private var toSort: Int { heard.filter { $0.state == .open }.count }

    var body: some View {
        VStack(spacing: 0) {
            if let meeting {
                MeetingHeader(meeting: meeting, toSort: toSort, hasText: !segments.isEmpty, tab: tab(meeting), pick: { picked = $0 }, player: player) { makeTextAgain(better: false) }
                ScrollViewReader { reader in content(meeting, reader) }
                if player.isOpen { MeetingPlayerBar(player: player) }
            } else if isGone {
                EmptyNote(title: "This meeting was deleted", detail: "Choose another one on the left.").padding(36)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).background(Theme.window)
        .onChange(of: model.revision, initial: true) { read() }
        .onAppear { model.recorder.speech.refresh() }
        .onDisappear { player.close() }
        .onChange(of: player.problem) {
            if let problem = player.problem { model.problem = problem; player.problem = nil }
        }
        .task(id: CheckKey(segments: segments, heard: heard)) {
            let segments = segments, heard = heard
            let found = await Task.detached(priority: .utility) { LineToCheck.list(segments, heard: heard) }.value
            if !Task.isCancelled { toCheck = found }
        }
        .confirmationDialog("Turn it into text again?", isPresented: $asksAgain) {
            Button("Turn it into text again") { model.recorder.speech.textAgain(meetingID, better: wantsBetter) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("The new text replaces \(TranscriptMarks.byUser(segments) == 1 ? "one line" : "\(TranscriptMarks.byUser(segments)) lines") you corrected or checked. "
                 + "Speaker names and project marks stay where they still fit, and requests you kept stay. The text you have stays until the new one is complete.")
        }
    }

    /// Only the user's own work is worth a question. Everything else is made anew or carried over.
    private func makeTextAgain(better: Bool) {
        wantsBetter = better
        if TranscriptMarks.byUser(segments) > 0 { asksAgain = true } else { model.recorder.speech.textAgain(meetingID, better: better) }
    }

    private struct CheckKey: Hashable { var segments: [Segment], heard: [HeardRequest] }

    private func tab(_ meeting: Meeting) -> MeetingTab {
        picked ?? (meeting.state == .sorted || !heard.isEmpty ? .requests : .transcript)
    }

    private func read() {
        do {
            meeting = try model.store.meeting(meetingID)
            isGone = meeting == nil
            let text = try model.store.segments(of: meetingID)
            if text != segments { segments = text }
            heard = try model.store.heardRequests(of: meetingID)
            watch = meeting?.isBeingRead == true ? model.runWatch(meetingID) : nil
        } catch { model.problem = error.localizedDescription }
    }

    private func play(_ start: Double) {
        guard let folder = meeting?.audioFolder else { return }
        player.play(model.assistant.paths.absolute(folder), from: start)
    }

    @ViewBuilder private func content(_ meeting: Meeting, _ reader: ScrollViewProxy) -> some View {
        let playFrom: ((Double) -> Void)? = meeting.audioFolder == nil ? nil : { play($0) }
        if tab(meeting) == .transcript, !segments.isEmpty {
            VStack(spacing: 0) {
                VStack(spacing: 10) { MeetingStage(meeting: meeting, hasText: true, heard: heard, watch: watch, corrected: meeting.corrected(of: segments), makeTextAgain: makeTextAgain) }.padding(.horizontal, 36).padding(.top, 16)
                TranscriptView(meeting: meeting, segments: segments, play: playFrom, opened: opened)
            }
        } else {
            ScrollView {
                MainAndAside(asideWidth: 300) {
                    VStack(alignment: .leading, spacing: 14) {
                        MeetingStage(meeting: meeting, hasText: !segments.isEmpty, heard: heard, watch: watch, corrected: meeting.corrected(of: segments), makeTextAgain: makeTextAgain)
                        if !heard.isEmpty { HeardList(meeting: meeting, heard: heard, segments: segments, play: playFrom) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                    VStack(alignment: .leading, spacing: 26) {
                        WordsToCheck(lines: toCheck)
                        if !segments.isEmpty { excerpt }
                        RecordingPart(meeting: meeting, hasText: !segments.isEmpty, player: player, play: playFrom)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                .padding(.horizontal, 36).padding(.top, 22).padding(.bottom, 36).frame(maxWidth: 1240, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var excerpt: some View {
        AsideSection(title: "Transcript") {
            ForEach(segments.prefix(3)) { segment in
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(verbatim: Clock.short(segment.start)).font(.small).monospacedDigit().foregroundStyle(Theme.third)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: segment.speaker).font(.controlStrong)
                        Text(verbatim: segment.text).font(.control).lineSpacing(2).lineLimit(4)
                    }
                }
            }
            let unclear = segments.filter { $0.unclear != nil }.count
            if unclear > 0 {
                Text("\(Counted.of(unclear, "line")) \(unclear == 1 ? "needs" : "need") your ear. \(unclear == 1 ? "It has" : "They have") a mark in the transcript.").font(.control)
                    .foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            }
            Button("Open the whole transcript") { picked = .transcript }.buttonStyle(.small)
        }.foregroundStyle(Theme.ink)
    }
}

private struct MeetingHeader: View {
    @Environment(AppModel.self) private var model
    let meeting: Meeting
    let toSort: Int
    let hasText: Bool
    let tab: MeetingTab
    let pick: (MeetingTab) -> Void
    let player: MeetingPlayer
    let makeTextAgain: () -> Void
    @State private var isRenaming = false
    @State private var title = ""
    @State private var removing: MeetingRemoval?

    var body: some View {
        let job = model.recorder.speech.jobs[meeting.id]
        let standing = meeting.standing(job: job, isModelReady: model.recorder.speech.isModelReady, toSort: toSort)
        VStack(alignment: .leading, spacing: 9) {
            HStack(spacing: 14) {
                WrappingRow(spacing: 14, lineSpacing: 6) {
                    if toSort == 0 || job != nil {
                        Label(standing.words, systemImage: standing.symbol).font(.system(size: 13, weight: .medium))
                            .foregroundStyle(standing.isRisk ? Theme.risk : Theme.ink)
                    }
                    Text(verbatim: meeting.facts).font(.control).foregroundStyle(Theme.second)
                    if !meeting.projectIDs.isEmpty {
                        Text(verbatim: meeting.projectIDs.compactMap { model.project($0)?.name }.joinedWithAnd).font(.control).foregroundStyle(Theme.second)
                    }
                    if !meeting.appName.isEmpty { Text(verbatim: meeting.appName).font(.control).foregroundStyle(Theme.third) }
                }
                Spacer(minLength: 0)
                MoreMenu(label: "More for this meeting") { menu(isBusy: job != nil) }
            }
            HStack(spacing: 12) {
                Text(verbatim: meeting.title).font(.screenTitle).lineLimit(2).textSelection(.enabled).accessibilityAddTraits(.isHeader)
                    .contextMenu { Button("Rename…", action: rename) }
                if toSort > 0 {
                    Text("\(toSort) to sort").font(.smallStrong).foregroundStyle(Theme.onMarker).padding(.horizontal, 7).frame(minHeight: 20)
                        .background(Theme.marker, in: RoundedRectangle(cornerRadius: 3))
                }
            }
            if hasText {
                TabRow(items: [.init(tab: MeetingTab.requests, title: "Requests heard"), .init(tab: .transcript, title: "Transcript")], current: tab, pick: pick)
            } else { Color.clear.frame(height: 8) }
        }
        .foregroundStyle(Theme.ink).padding(.horizontal, 36).padding(.top, 22).frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Rule() }
        .alert("Rename this meeting", isPresented: $isRenaming) {
            TextField("Name", text: $title)
            Button("Rename") {
                let title = title.trimmingCharacters(in: .whitespacesAndNewlines)
                if !title.isEmpty { model.recorder.speech.change(meeting.id) { $0.title = title } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .meetingRemoval($removing, meeting: meeting, player: player)
    }

    private func rename() {
        title = meeting.title
        isRenaming = true
    }

    @ViewBuilder private func menu(isBusy: Bool) -> some View {
        let isRecording = model.recorder.recordingID == meeting.id
        Button("Rename…", action: rename)
        if hasText {
            let isWaiting = meeting.isBeingRead || meeting.isTextBeingMadeAgain || isBusy
            Button("Look for requests again") { model.perform { try await model.assistant.correctTranscript(of: meeting.id) } }
                .disabled(meeting.projectIDs.isEmpty || isWaiting)
            Button(meeting.correction == nil ? "Correct misheard words" : "Correct misheard words again") { model.perform { try await model.assistant.correctAgain(meeting.id) } }
                .disabled(meeting.projectIDs.isEmpty || isWaiting)
            Button("Turn it into text again", action: makeTextAgain)
                .disabled(meeting.audioFolder == nil || isWaiting || !model.recorder.speech.isModelReady)
        }
        Divider()
        Button("Delete recording, keep text…") { removing = .sound }.disabled(meeting.audioFolder == nil || !hasText || isBusy || isRecording)
        Button("Delete meeting…", role: .destructive) { removing = .everything }.disabled(isRecording)
    }
}

enum MeetingRemoval { case sound, everything }

extension View {
    /// Says what goes and what stays, then removes the sound or the whole meeting.
    func meetingRemoval(_ removing: Binding<MeetingRemoval?>, meeting: Meeting, player: MeetingPlayer) -> some View {
        modifier(MeetingRemovalDialog(removing: removing, meeting: meeting, player: player))
    }
}

private struct MeetingRemovalDialog: ViewModifier {
    @Environment(AppModel.self) private var model
    @Binding var removing: MeetingRemoval?
    let meeting: Meeting
    let player: MeetingPlayer

    func body(content: Content) -> some View {
        content.confirmationDialog(removing == .sound ? "Delete the recording?" : "Delete this meeting?",
                                   isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { what in
            Button(what == .sound ? "Delete recording" : "Delete meeting", role: .destructive) { remove(what) }
            Button("Keep it", role: .cancel) {}
        } message: { what in
            Text(what == .sound ? "The sound is deleted from this Mac at once and can't be brought back. The text and the requests stay."
                 : "The sound, the text and the requests that aren't sorted yet are deleted from this Mac at once. Requests you kept stay.")
        }
    }

    private func remove(_ what: MeetingRemoval) {
        player.close()
        model.perform {
            await model.recorder.speech.stopAndWait(meeting.id)
            if what == .sound { return try model.assistant.deleteAudio(of: meeting.id) }
            model.screen = .meetings
            try await model.assistant.deleteMeeting(meeting.id)
        }
    }
}
