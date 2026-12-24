import AppKit
import AssistantCore
import MeetingKit
import SwiftUI
import UniformTypeIdentifiers

/// When to offer a recording, which speech model turns it into text, and which apps never count as a call.
struct MeetingSettings: View {
    @Environment(AppModel.self) private var model
    @State private var deleting: SpeechModel?

    var body: some View {
        let downloads = SpeechDownloads.of(model.assistant), work = model.recorder.speech
        VStack(alignment: .leading, spacing: 0) {
            SettingsSection(title: "Meetings", note: "Recorded and turned into text on this Mac. Nothing joins the call.") {
                Field(title: "When a call starts") {
                    Picker("When a call starts", selection: Binding(get: { model.settings.meetingOffer }, set: { new in
                        model.update { $0.meetingOffer = new }
                    })) { ForEach(AppSettings.MeetingOffer.allCases) { Text($0.label).tag($0) } }.labelsHidden().fixedSize()
                }
                if model.settings.meetingOffer == .automatic {
                    Text("You're responsible for telling the others that they're being recorded. In many places you need their consent.")
                        .font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
                }
                Field(title: "Apps that never count as a call") { IgnoredApps() }
            }
            SettingsSection(title: "Correcting the text", note: "Speech to text mishears names and terms.") {
                CheckRow(title: "Let \(model.settings.engine.subscriptionName) put misheard words right",
                         note: "After a meeting is turned into text, \(model.settings.engine.subscriptionName) reads it with the project's names, words and guide, before it looks for requests. "
                             + "Where that would change a number, a date, a \"not\", a status or who is meant, you're asked to check the line. What was heard is kept, and you can put each line back. Uses a little of your plan.",
                         isOn: Binding(get: { model.settings.correctsMeetings }, set: { isOn in model.update { $0.correctsMeetings = isOn } }))
                Text("Add the names and words people say in the settings of each project.").font(.control).foregroundStyle(Theme.second)
            }
            SettingsSection(title: "Speech to text", note: "Also used for voice notes. Downloaded once, then it works without the internet.") {
                VStack(spacing: 0) {
                    ForEach(Array(shown(downloads).enumerated()), id: \.element.id) { index, speech in
                        if index > 0 { Rule() }
                        let isChosen = work.chosen == speech
                        ModelRow(speech: speech, downloads: downloads, isChosen: isChosen, isAtWork: speech == work.standIn || (isChosen && work.missing.isEmpty),
                                 choose: { work.choose(speech) }, delete: { deleting = speech },
                                 download: { if isChosen { work.startDownload(withSpeakers: false) } else { downloads.download(speech) } },
                                 stop: { if isChosen { work.stopDownload() } else { downloads.cancel(speech) } })
                    }
                }.ledgerPanel()
                Text("Optional").font(.smallStrong).foregroundStyle(Theme.third)
                ModelRow(speech: .speakers, downloads: downloads, isChosen: nil, isAtWork: true, choose: {}, delete: { deleting = .speakers },
                         download: { downloads.download(.speakers) }, stop: { downloads.cancel(.speakers) }).ledgerPanel()
                DisclosureGroup("Credits and licences") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(SpeechModel.all + [.speakers]) { speech in
                            Text("\(speech.name): \(speech.credit)").font(.small).foregroundStyle(Theme.second).textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                }.font(.control)
            }
        }
        .onAppear { downloads.look() }
        .confirmationDialog("Delete \"\(deleting?.name ?? "")\"?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { speech in
            Button("Delete Model", role: .destructive) { downloads.delete(speech) }
        } message: { speech in
            let others = SpeechModel.all.filter { $0 != speech && !Set($0.parts).isDisjoint(with: speech.parts) }.map { "\"\($0.name)\"" }
            Text("This frees about \(ModelRow.size(speech))."
                 + (others.isEmpty ? "" : " \(others.joinedWithAnd) \(others.count == 1 ? "uses" : "use") it too, and won't work without it.")
                 + (speech == model.recorder.speech.standIn ? " It turns calls into text until \"\(model.recorder.speech.chosen.name)\" is downloaded, so nothing does that until then." : "")
                 + " Recordings and transcripts stay, and you can download it again.")
        }
    }

    /// Nobody needs to start with the older model any more, so it's listed only while it takes up space or is in use.
    private func shown(_ downloads: SpeechDownloads) -> [SpeechModel] {
        SpeechModel.all.filter { $0 != .hinglish || downloads.installed.contains($0.id) || downloads.progress[$0.id] != nil || model.settings.speechModelID == $0.id }
    }
}

private struct ModelRow: View {
    let speech: SpeechModel
    let downloads: SpeechDownloads
    /// Nil for a model that's an extra and not a choice.
    let isChosen: Bool?
    /// Turns calls into text now.
    let isAtWork: Bool
    let choose: () -> Void
    let delete: () -> Void
    let download: () -> Void
    let stop: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            if let isChosen {
                Button(action: choose) {
                    Circle().strokeBorder(Theme.ink, lineWidth: isChosen ? 5 : 1.5).frame(width: 16, height: 16).padding(.top, 2)
                }.buttonStyle(.plain).accessibilityLabel("Use \(speech.name)").accessibilityAddTraits(isChosen ? .isSelected : [])
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(speech.name).font(.readingStrong)
                Text(speech.summary).font(.control).foregroundStyle(Theme.second)
                if speech.parts.count > 1 { ForEach(speech.parts) { part in half(part) } }
                if let progress = downloads.progress[speech.id] {
                    ProgressView(value: progress).frame(maxWidth: 320).padding(.top, 4).accessibilityLabel("Downloading \(speech.name)")
                    Text("\(progress.formatted(.percent.precision(.fractionLength(0)))) of \(left)").font(.small).monospacedDigit()
                        .foregroundStyle(Theme.second)
                } else if isInstalled, speech.parts.count > 1 {
                    // Its two halves have said so.
                    EmptyView()
                } else if isInstalled {
                    Label("On this Mac, \(Self.size(speech))" + (speech == .hinglish && !isAtWork ? ". Not used any more, so you can delete it" : ""), systemImage: "checkmark")
                        .font(.small).foregroundStyle(Theme.good)
                } else {
                    Text(missingWords).font(.small).foregroundStyle(Theme.second)
                }
                if let problem = downloads.problems[speech.id] { ProblemNote(text: problem) }
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            button
        }.padding(.horizontal, 14).padding(.vertical, 11)
    }
    /// One of the two models that work together: what it's for, its size and whether it's here.
    private func half(_ part: SpeechModel) -> some View {
        let isHere = downloads.installed.contains(part.id)
        return HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: isHere ? "checkmark" : "arrow.down.circle").font(.system(size: 10)).frame(width: 12).accessibilityHidden(true)
            Text("\(Self.size(part)) to hear \(part.share ?? part.name), \(isHere ? "on this Mac" : "not here yet")")
        }.font(.small).foregroundStyle(isHere ? Theme.good : Theme.second)
    }

    private var isInstalled: Bool { downloads.installed.contains(speech.id) }
    private var left: String { ByteCountFormatter.string(fromByteCount: downloads.sizeLeft(of: speech), countStyle: .file) }
    private var missingWords: String {
        if speech.parts.contains(where: { downloads.installed.contains($0.id) }) { return "\(left) still to download" }
        if let other = downloads.carrier(of: speech) { return "On its way with \"\(other.name)\"" }
        let hasOther = SpeechModel.all.contains { downloads.installed.contains($0.id) }
        return isChosen == true ? "Not downloaded yet. " + (hasOther ? "Until then, the app uses what's on this Mac." : "It's needed before anything can be turned into text.")
            : "Not downloaded, \(left)"
    }

    @ViewBuilder private var button: some View {
        if downloads.progress[speech.id] != nil {
            Button("Stop", action: stop).buttonStyle(.small).help("What has arrived is kept for the next try")
                .accessibilityLabel("Stop downloading \(speech.name)")
        } else if isInstalled {
            Button("Delete…", action: delete).buttonStyle(.small).accessibilityLabel("Delete \(speech.name)")
        } else if downloads.carrier(of: speech) == nil {
            Button("Download \(left)", action: download).buttonStyle(.small).accessibilityLabel("Download \(speech.name), \(left)")
        }
    }
    static func size(_ speech: SpeechModel) -> String { ByteCountFormatter.string(fromByteCount: speech.downloadSize, countStyle: .file) }
}

/// Apps by bundle id, shown by the name the user knows.
private struct IgnoredApps: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !model.settings.ignoredMeetingApps.isEmpty {
                VStack(spacing: 0) {
                    ForEach(Array(model.settings.ignoredMeetingApps.enumerated()), id: \.element) { index, id in
                        if index > 0 { Rule() }
                        HStack(spacing: 9) {
                            Text(Self.name(of: id)).font(.control)
                            Spacer()
                            IconButton(title: "Take \(Self.name(of: id)) off the list", symbol: "xmark") {
                                model.update { settings in settings.ignoredMeetingApps.removeAll { $0 == id } }
                            }
                        }.padding(.leading, 12).padding(.trailing, 6).padding(.vertical, 2)
                    }
                }.ledgerPanel().frame(maxWidth: 420)
            }
            Button { add() } label: { Label("Add an app", systemImage: "plus") }.buttonStyle(.small)
        }
    }
    private static func name(of id: String) -> String {
        NSWorkspace.shared.urlForApplication(withBundleIdentifier: id).map { FileManager.default.displayName(atPath: $0.path) } ?? id
    }
    private func add() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        panel.allowsMultipleSelection = true
        panel.message = "Choose apps that use the microphone for something other than calls"
        panel.prompt = "Add"
        guard panel.runModal() == .OK else { return }
        let ids = panel.urls.compactMap { Bundle(url: $0)?.bundleIdentifier }
        model.update { settings in settings.ignoredMeetingApps += ids.filter { !settings.ignoredMeetingApps.contains($0) } }
    }
}
