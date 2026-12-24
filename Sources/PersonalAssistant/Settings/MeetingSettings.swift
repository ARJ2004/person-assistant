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
        let downloads = SpeechDownloads.of(model.assistant)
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
                             + "It never changes a number, a date or a \"not\" by itself. What was heard is kept, and you can put each line back. Uses a little of your plan.",
                         isOn: Binding(get: { model.settings.correctsMeetings }, set: { isOn in model.update { $0.correctsMeetings = isOn } }))
                Text("Add the names and words people say in the settings of each project.").font(.control).foregroundStyle(Theme.second)
            }
            SettingsSection(title: "Speech to text", note: "Also used for voice notes. Downloaded once, then it works without the internet.") {
                VStack(spacing: 0) {
                    ForEach(Array(SpeechModel.all.enumerated()), id: \.element.id) { index, speech in
                        if index > 0 { Rule() }
                        ModelRow(speech: speech, downloads: downloads, isChosen: model.settings.speechModelID == speech.id,
                                 choose: { choose(speech) }, delete: { deleting = speech })
                    }
                }.ledgerPanel()
                Text("Optional").font(.smallStrong).foregroundStyle(Theme.third)
                ModelRow(speech: .speakers, downloads: downloads, isChosen: nil, choose: {}, delete: { deleting = .speakers }).ledgerPanel()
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
                 + " Recordings and transcripts stay, and you can download it again.")
        }
    }

    private func choose(_ speech: SpeechModel) {
        model.update {
            $0.speechModelID = speech.id
            $0.speechModelBefore = nil
        }
        model.recorder.speech.refresh()
    }
}

private struct ModelRow: View {
    let speech: SpeechModel
    let downloads: SpeechDownloads
    /// Nil for a model that's an extra and not a choice.
    let isChosen: Bool?
    let choose: () -> Void
    let delete: () -> Void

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
                if let progress = downloads.progress[speech.id] {
                    ProgressView(value: progress).frame(maxWidth: 320).padding(.top, 4).accessibilityLabel("Downloading \(speech.name)")
                    Text("\(progress.formatted(.percent.precision(.fractionLength(0)))) of \(left)").font(.small).monospacedDigit()
                        .foregroundStyle(Theme.second)
                } else if isInstalled {
                    Label("On this Mac, \(Self.size(speech))", systemImage: "checkmark").font(.small).foregroundStyle(Theme.good)
                } else {
                    Text(missingWords).font(.small).foregroundStyle(Theme.second)
                }
                if let problem = downloads.problems[speech.id] { ProblemNote(text: problem) }
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            button
        }.padding(.horizontal, 14).padding(.vertical, 11)
    }
    private var isInstalled: Bool { downloads.installed.contains(speech.id) }
    private var left: String { ByteCountFormatter.string(fromByteCount: downloads.sizeLeft(of: speech), countStyle: .file) }
    private var missingWords: String {
        if speech.parts.contains(where: { downloads.installed.contains($0.id) }) { return "One of its two models is on this Mac. \(left) still to download" }
        let hasOther = SpeechModel.all.contains { downloads.installed.contains($0.id) }
        return isChosen == true ? "Not downloaded yet. " + (hasOther ? "Until then, the app uses what's on this Mac." : "It's needed before anything can be turned into text.")
            : "Not downloaded, \(left)"
    }

    @ViewBuilder private var button: some View {
        if downloads.progress[speech.id] != nil {
            Button("Stop") { downloads.cancel(speech) }.buttonStyle(.small).help("What has arrived is kept for the next try")
                .accessibilityLabel("Stop downloading \(speech.name)")
        } else if isInstalled {
            Button("Delete…", action: delete).buttonStyle(.small).accessibilityLabel("Delete \(speech.name)")
        } else {
            Button("Download \(left)") { downloads.download(speech) }.buttonStyle(.small).accessibilityLabel("Download \(speech.name), \(left)")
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
