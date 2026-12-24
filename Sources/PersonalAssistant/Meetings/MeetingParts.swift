import AssistantCore
import MeetingKit
import SwiftUI

extension Meeting {
    /// Its state in words. A running job says more than the saved state.
    func standing(job: SpeechWork.Job?, isModelReady: Bool, toSort: Int) -> (words: String, symbol: String, isRisk: Bool) {
        if job != nil { return ("Turning into text", "text.viewfinder", false) }
        switch state {
        case .recording: return ("Recording", "record.circle", false)
        case .recorded:
            if problem != nil { return ("Not turned into text yet", "exclamationmark.triangle", true) }
            return (isModelReady ? "Not turned into text yet" : "Waits for the speech model", "waveform", false)
        case .transcribing: return ("Turning into text", "text.viewfinder", false)
        case .ready:
            if problem != nil { return ("Needs a look", "exclamationmark.triangle", true) }
            return (projectIDs.isEmpty ? "Choose its project" : projectIDs.count > 1 ? "Say which part is for which project" : "Text is ready", "text.alignleft", false)
        case .finding: return ("Looking for requests", "magnifyingglass", false)
        case .sorted: return (toSort > 0 ? "\(toSort) to sort" : "Done", toSort > 0 ? "waveform" : "checkmark", false)
        case .failed: return ("Not recorded", "exclamationmark.triangle", true)
        }
    }

    /// "Today, 15:00, 34 minutes"
    var facts: String {
        duration > 0 ? "\(startedAt.plain), \(Clock.words(duration).lowercased())" : startedAt.plain
    }
}

/// Asks before the speech model is downloaded, with its size, and shows how far it is.
struct SpeechModelCard: View {
    @Environment(AppModel.self) private var model
    /// A recording is waiting for it.
    let isNeeded: Bool
    private var speech: SpeechWork { model.recorder.speech }

    var body: some View {
        let chosen = speech.chosen
        NoticeRow(text: "Turning speech into text needs a model on this Mac first",
                  detail: "\(chosen.name), \(speech.downloadSize) to download once, with the small model that tells speakers apart. \(chosen.summary) After that it works without the internet, and no recording ever leaves this Mac.",
                  symbol: "arrow.down.circle", needsUser: isNeeded) {
            switch speech.download {
            case .running(let fraction):
                ProgressView(value: fraction).frame(width: 180).accessibilityLabel("Download")
                Text("\(Int(fraction * 100))%").font(.control).monospacedDigit()
                Button("Stop download") { speech.stopDownload() }.buttonStyle(.small)
            case .none: choose(chosen); start("Download")
            case .failed(let reason):
                Text(verbatim: reason).font(.control).foregroundStyle(Theme.risk).frame(maxWidth: 460, alignment: .leading)
                choose(chosen); start("Try again")
            }
        }
    }

    private func start(_ title: String) -> some View {
        Button(title) { speech.startDownload() }.buttonStyle(.small)
    }
    private func choose(_ chosen: SpeechModel) -> some View {
        Picker("Speech model", selection: Binding(get: { chosen.id }, set: { id in
            model.update { $0.speechModelID = id }
            speech.refresh()
        })) {
            ForEach(SpeechModel.all) { Text($0.name).tag($0.id) }
        }.labelsHidden().fixedSize()
    }
}

/// Buttons for the project or two a meeting was about.
struct ProjectTags: View {
    @Environment(AppModel.self) private var model
    let meeting: Meeting

    var body: some View {
        WrappingRow {
            ForEach(model.projects) { project in
                let isOn = meeting.projectIDs.contains(project.id)
                Button { toggle(project.id) } label: {
                    HStack(spacing: 6) {
                        if isOn { Image(systemName: "checkmark").font(.system(size: 10, weight: .semibold)).accessibilityHidden(true) }
                        Text(verbatim: project.name)
                    }
                }
                .buttonStyle(ToggleStyleButton(isOn: isOn)).disabled(!isOn && meeting.projectIDs.count >= 2)
                .accessibilityAddTraits(isOn ? [.isSelected] : [])
            }
        }
    }

    private func toggle(_ id: RowID) {
        model.recorder.speech.change(meeting.id) {
            if $0.projectIDs.contains(id) { $0.projectIDs.removeAll { $0 == id } } else if $0.projectIDs.count < 2 { $0.projectIDs.append(id) }
        }
    }
}

/// Text with its names, amounts, numbers and dates marked yellow, for as long as they aren't checked.
struct MarkedText: View {
    let text: String
    let isChecked: Bool
    var font: Font = .reading

    var body: some View { Text(styled).font(font).textSelection(.enabled) }

    private var styled: AttributedString {
        guard !isChecked else { return AttributedString(text) }
        var result = AttributedString(), place = text.startIndex
        for mark in Highlighter.marks(in: text) where mark.range.lowerBound >= place {
            result += AttributedString(String(text[place..<mark.range.lowerBound]))
            var word = AttributedString(String(text[mark.range]))
            word.backgroundColor = Theme.marker
            word.foregroundColor = Theme.onMarker
            result += word
            place = mark.range.upperBound
        }
        return result + AttributedString(String(text[place...]))
    }
}
