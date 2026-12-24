import AppKit
import AssistantCore
import SwiftUI
import UniformTypeIdentifiers

struct MeetingsView: View {
    @Environment(AppModel.self) private var model
    @State private var isAdding = false
    private var recorder: RecorderModel { model.recorder }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if recorder.isBusy {
                    RecordingPane().clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.control, lineWidth: 1)).frame(maxWidth: 560)
                } else if let app = recorder.offered { OfferPane(app: app).ledgerPanel().frame(maxWidth: 560) }
                if let trial = recorder.trial, !recorder.isBusy { TrialPane(trial: trial).ledgerPanel().frame(maxWidth: 560) }
                if !recorder.speech.isModelReady { SpeechModelCard(isNeeded: model.meetings.contains { $0.state == .recorded }) } else if !recorder.speech.missing.isEmpty { BetterModelCard() }
                list
            }
            .padding(.horizontal, 36).padding(.top, 24).padding(.bottom, 36).frame(maxWidth: 1100, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .foregroundStyle(Theme.ink).background(Theme.window).onAppear { recorder.speech.queueWaiting() }
    }

    private var header: some View {
        MainAndActions {
            VStack(alignment: .leading, spacing: 4) {
                Text("Meetings").font(.screenTitle).accessibilityAddTraits(.isHeader)
                Text(watchWords).font(.reading).lineSpacing(2).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            }
            WrappingRow {
                Button("Add an audio file…", action: addFile).buttonStyle(.normal).disabled(isAdding)
                if !recorder.isBusy {
                    Button("Test recording") { recorder.tryRecording() }.buttonStyle(.normal).disabled(recorder.isTrying)
                        .help("Record for ten seconds to see whether both sides are heard. Nothing is kept")
                    Button { recorder.start() } label: { Label("Record a meeting", systemImage: "record.circle") }
                        .buttonStyle(.main).keyboardShortcut("r", modifiers: .command).help("Start recording now (Command-R)")
                }
            }
        }
    }

    private var watchWords: String {
        switch model.settings.meetingOffer {
        case .ask: "When another app starts using the microphone, you're asked whether to record. The sound never leaves this Mac."
        case .automatic: "Recording starts by itself when another app uses the microphone. The sound never leaves this Mac."
        case .off: "The app doesn't watch for calls. You start each recording yourself. The sound never leaves this Mac."
        }
    }

    @ViewBuilder private var list: some View {
        if model.meetings.isEmpty {
            EmptyNote(title: "No meetings yet", detail: "Record one, or add an audio file. The app writes down what was said and finds the requests in it.")
        } else {
            LazyVStack(spacing: 0) {
                ForEach(model.meetings) { meeting in
                    if meeting.id != model.meetings.first?.id { Rule() }
                    Button { model.screen = .meeting(meeting.id) } label: { MeetingRow(meeting: meeting) }.buttonStyle(.plain)
                }
            }.ledgerPanel()
        }
    }

    private func addFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio, .movie] + ["opus", "ogg", "oga"].compactMap { UTType(filenameExtension: $0) }
        panel.message = "Choose a recording to turn into text"
        panel.prompt = "Add"
        guard panel.runModal() == .OK, let file = panel.url else { return }
        isAdding = true
        model.perform {
            defer { isAdding = false }
            model.screen = .meeting(try await recorder.add(file))
        }
    }
}

private struct MeetingRow: View {
    @Environment(AppModel.self) private var model
    let meeting: Meeting

    var body: some View {
        let job = model.recorder.speech.jobs[meeting.id]
        let toSort = model.attention.contains { $0.meetingID == meeting.id }
            ? ((try? model.store.heardRequests(of: meeting.id)) ?? []).filter { $0.state == .open }.count : 0
        let standing = meeting.standing(job: job, isModelReady: model.recorder.speech.isModelReady, toSort: toSort)
        HStack(spacing: 16) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: meeting.title).font(.readingStrong).lineLimit(1)
                Text(verbatim: ([meeting.facts] + meeting.projectIDs.compactMap { model.project($0)?.name }).joined(separator: ", "))
                    .font(.control).foregroundStyle(Theme.second).lineLimit(1)
            }
            Spacer(minLength: 8)
            if let fraction = job?.fraction { ProgressView(value: fraction).frame(width: 90).accessibilityHidden(true) }
            WaitingCount(count: toSort)
            Label(standing.words, systemImage: standing.symbol).font(.control).foregroundStyle(standing.isRisk ? Theme.risk : Theme.second).fixedSize()
            Image(systemName: "chevron.right").font(.system(size: 11)).foregroundStyle(Theme.third).accessibilityHidden(true)
        }
        .foregroundStyle(Theme.ink).padding(.horizontal, 16).padding(.vertical, 12).contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}
