import AssistantCore
import SwiftUI

/// What the meeting needs next: a try again, the speech model, its project, or nothing.
struct MeetingStage: View {
    @Environment(AppModel.self) private var model
    let meeting: Meeting
    let hasText: Bool
    let heard: [HeardRequest]
    let watch: RunWatch?

    private var speech: SpeechWork { model.recorder.speech }

    var body: some View {
        if model.recorder.recordingID == meeting.id {
            RecordingPane().clipShape(RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.control, lineWidth: 1))
        } else if let job = speech.jobs[meeting.id] { working(job) } else {
            switch meeting.state {
            case .recording, .transcribing: working(.init(words: "Finishing"))
            case .failed: failed
            case .recorded: recorded
            case .ready: ready
            case .finding: finding
            case .sorted: sorted
            }
        }
    }

    private func working(_ job: SpeechWork.Job) -> some View {
        NoticeRow(text: job.words, detail: "This happens on this Mac. You can do something else.", symbol: "text.viewfinder") {
            if let fraction = job.fraction {
                ProgressView(value: fraction).frame(width: 240).accessibilityLabel(job.words)
                Text("\(Int(fraction * 100))%").font(.control).monospacedDigit()
            } else { ProgressView().controlSize(.small) }
            Button("Stop") { speech.stop(meeting.id) }.buttonStyle(.small)
        }
    }

    private var failed: some View {
        NoticeRow(text: "This meeting wasn't recorded", detail: meeting.problem ?? "", symbol: "exclamationmark.triangle", isRisk: true) {
            Button("Record again") { model.recorder.recordAgain(meeting.id) }.buttonStyle(.main).disabled(model.recorder.isBusy)
        }
    }

    @ViewBuilder private var recorded: some View {
        if meeting.audioFolder == nil {
            NoticeRow(text: "This meeting has no sound and no text", symbol: "exclamationmark.triangle")
        } else if !speech.isModelReady {
            if let problem = meeting.problem { NoticeRow(text: problem, detail: "The sound is safe on this Mac.") }
            SpeechModelCard(isNeeded: true)
        } else {
            NoticeRow(text: meeting.problem ?? "The recording is saved",
                      detail: "The sound is safe on this Mac. Turn it into text to find the requests in it.",
                      symbol: meeting.problem == nil ? "waveform" : "exclamationmark.triangle", isRisk: meeting.problem != nil) {
                Button(meeting.problem == nil ? "Turn it into text" : "Try again") { speech.toText(meeting.id) }.buttonStyle(.main)
            }
        }
    }

    @ViewBuilder private var ready: some View {
        if let problem = meeting.problem {
            NoticeRow(text: problem, symbol: "exclamationmark.triangle", isRisk: true) {
                if !hasText, meeting.audioFolder != nil { Button("Turn it into text again") { speech.toText(meeting.id) }.buttonStyle(.small) }
            }
        }
        if hasText {
            VStack(alignment: .leading, spacing: 10) {
                Text("Which project was this about?").font(.readingStrong)
                Text(meeting.projectIDs.count > 1
                     ? "Now mark in the transcript which lines belong to which project. Each project's AI only sees its own lines."
                     : "Choose one or two. The AI then looks for requests in the text. The sound stays on this Mac.")
                    .font(.control).lineSpacing(2).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
                HStack(alignment: .bottom, spacing: 16) {
                    ProjectTags(meeting: meeting)
                    Spacer(minLength: 0)
                    Button(meeting.problem == nil ? "Find requests" : "Try again") { find() }.buttonStyle(.main)
                        .keyboardShortcut(.return, modifiers: .command).disabled(meeting.projectIDs.isEmpty)
                }
            }
            .foregroundStyle(Theme.ink).padding(14).frame(maxWidth: .infinity, alignment: .leading).background(Theme.markerSoft)
            .clipShape(RoundedRectangle(cornerRadius: 6)).overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.line, lineWidth: 1))
        }
    }

    private var finding: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Looking for requests in what was said").font(.readingStrong).foregroundStyle(Theme.ink)
            if let watch { LiveLine(live: model.current(watch)) { model.perform { try await stopFinding() } } }
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).ledgerPanel()
    }

    @ViewBuilder private var sorted: some View {
        if heard.allSatisfy({ $0.state == .dropped }), !heard.contains(where: { $0.requestID != nil }) {
            NoticeRow(text: heard.isEmpty ? "No requests were heard in this meeting" : "Every request was dropped",
                      detail: "The transcript is still here. If one was missed, look again, or paste it as a new request.", symbol: "checkmark") {
                Button("Look again") { find() }.buttonStyle(.small).disabled(meeting.projectIDs.isEmpty)
            }
        }
    }

    private func find() { model.perform { try await model.assistant.findRequests(in: meeting.id) } }
    private func stopFinding() async throws { try await model.assistant.stopFinding(in: meeting.id) }
}
