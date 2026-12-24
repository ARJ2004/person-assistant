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
        case .correcting: return ("Correcting misheard words", "text.badge.checkmark", false)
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
        NoticeRow(text: "Turning speech into text needs a model on this Mac first",
                  detail: "\(speech.chosen.name), \(speech.downloadSize) to download once, with the small model that tells speakers apart. \(speech.chosen.summary) After that it works without the internet, and no recording ever leaves this Mac.",
                  symbol: "arrow.down.circle", needsUser: isNeeded) {
            SpeechDownloadSteps {
                Picker("Speech model", selection: Binding(get: { speech.chosen.id }, set: { id in
                    model.update { $0.speechModelID = id }
                    speech.refresh()
                })) {
                    ForEach(SpeechModel.all) { Text($0.name).tag($0.id) }
                }.labelsHidden().fixedSize()
            }
        }
    }
}

/// Shown when the chosen model isn't all here and another one does the work until then.
struct BetterModelCard: View {
    @Environment(AppModel.self) private var model
    private var speech: SpeechWork { model.recorder.speech }

    var body: some View {
        if let usable = speech.usable {
            NoticeRow(text: isNew ? "The text of calls in English and Hindi can get better" : "\"\(speech.chosen.name)\" isn't all on this Mac yet", detail: detail(usable),
                      symbol: "arrow.down.circle") {
                SpeechDownloadSteps { Button("Keep \"\(usable.name)\"") { speech.keepUsable() }.buttonStyle(.quiet) }
            }
        }
    }

    /// The default changed since this user last chose.
    private var isNew: Bool { model.settings.speechModelBefore != nil }
    private func detail(_ usable: SpeechModel) -> String {
        let hasPart = speech.missing.count < speech.chosen.parts.count
        let what = isNew && speech.chosen.parts.count > 1 ? "The app now uses two models together: one for English, and one for Hindi and mixed speech. " + (hasPart ? "You already have one of them. " : "") : ""
        return what + "\(speech.downloadSize) to download once. Until then, text is made with \"\(usable.name)\". No recording leaves this Mac."
    }
}

/// How far the download is, or the button that starts it with a second choice beside it.
private struct SpeechDownloadSteps<Other: View>: View {
    @Environment(AppModel.self) private var model
    @ViewBuilder let other: Other

    var body: some View {
        let speech = model.recorder.speech
        switch speech.download {
        case .running(let fraction):
            ProgressView(value: fraction).frame(width: 180).accessibilityLabel("Download")
            Text("\(Int(fraction * 100))%").font(.control).monospacedDigit()
            Button("Stop download") { speech.stopDownload() }.buttonStyle(.small)
        case .none:
            Button("Download \(speech.downloadSize)") { speech.startDownload() }.buttonStyle(.small)
            other
        case .failed(let reason):
            Text(verbatim: reason).font(.control).foregroundStyle(Theme.risk).frame(maxWidth: 460, alignment: .leading)
            Button("Try again") { speech.startDownload() }.buttonStyle(.small)
            other
        }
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

/// Text with its names, amounts, numbers and dates marked yellow, for as long as they aren't checked. Words that were corrected
/// get a dotted line under them.
struct MarkedText: View {
    let text: String
    let isChecked: Bool
    var font: Font = .reading
    /// The line as it was heard, when it was corrected.
    var heard: String?

    var body: some View { Text(MarkedLines.styled(text, isChecked: isChecked, heard: heard)).font(font).textSelection(.enabled) }
}

/// Finding names and comparing words takes a moment, and a long meeting redraws many lines, so each line is worked out once.
@MainActor
private enum MarkedLines {
    private final class Entry { let text: AttributedString; init(_ text: AttributedString) { self.text = text } }
    private static let known: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 3_000
        return cache
    }()

    static func styled(_ text: String, isChecked: Bool, heard: String?) -> AttributedString {
        if isChecked, heard == nil { return AttributedString(text) }
        let key = "\(isChecked)\u{1}\(heard ?? "")\u{1}\(text)" as NSString
        if let found = known.object(forKey: key) { return found.text }
        var result = AttributedString(text)
        func place(_ range: Range<String.Index>) -> Range<AttributedString.Index>? { Range(NSRange(range, in: text), in: result) }
        let marks = isChecked ? [] : Highlighter.marks(in: text)
        for mark in marks {
            guard let place = place(mark.range) else { continue }
            result[place].backgroundColor = Theme.marker
            result[place].foregroundColor = Theme.onMarker
        }
        if let heard {
            for range in WordDiff.changed(in: text, from: heard) {
                // On yellow, the light grey of the dark look can't be seen.
                let color = marks.contains { $0.range.overlaps(range) } ? Theme.onMarker : Theme.second
                if let place = place(range) { result[place].swiftUI.underlineStyle = Text.LineStyle(pattern: .dot, color: color) }
            }
        }
        known.setObject(Entry(result), forKey: key)
        return result
    }
}
