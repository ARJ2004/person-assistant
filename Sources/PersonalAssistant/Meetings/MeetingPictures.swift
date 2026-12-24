import AssistantCore
import MeetingKit
import SwiftUI

/// The states of a meeting's text, for looking at.
@MainActor
enum MeetingPictures {
    static func views(_ model: AppModel, _ ids: DemoData.Ids, _ rare: DemoData.RareIds) -> [(String, AnyView)] {
        func transcript(_ id: RowID, width: CGFloat = 1048, height: CGFloat = 860) -> some View {
            MeetingScreen(meetingID: id, tab: .transcript, opened: [rare.correctedLine]).frame(width: width, height: height)
        }
        func dark(_ view: some View) -> AnyView { AnyView(view.preferredColorScheme(.dark)) }
        let corrected = Pretend(usable: .best) { transcript(rare.corrected, height: 960) }
        let meetings = MeetingsView().frame(width: 1048, height: 700)
        let settings = ScreenScroll(maxWidth: 1000) { MeetingSettings() }.frame(width: 1000, height: 1100)
        let words = ScreenScroll(maxWidth: 1000) {
            if let portal = model.project(ids.portal) { SpeechWordsSection(project: portal) }
            if let hr = model.project(ids.hr) { SpeechWordsSection(project: hr) }
        }.frame(width: 1000, height: 640)
        return [
            ("text-corrected", AnyView(corrected)), ("text-corrected-dark", dark(corrected)),
            ("text-correcting", AnyView(Pretend(usable: .best) { transcript(rare.correcting) })),
            ("text-not-corrected", AnyView(Pretend(usable: .best) { transcript(rare.uncorrected) })),
            ("text-older", AnyView(Pretend(usable: .best) { transcript(rare.older) })),
            ("text-older-dark", dark(Pretend(usable: .best) { transcript(rare.older) })),
            ("text-again", AnyView(Pretend(usable: .best, jobs: [rare.older: .init(words: "Turning speech into text", fraction: 0.42)]) { transcript(rare.older) })),
            ("text-narrow", AnyView(Pretend(usable: .best) { transcript(rare.corrected, width: 660, height: 900) })),
            ("model-better", AnyView(Pretend(usable: .hinglish, missing: [.multilingual], isNew: true) { meetings })),
            ("model-better-dark", dark(Pretend(usable: .hinglish, missing: [.multilingual], isNew: true) { meetings })),
            ("model-downloading", AnyView(Pretend(usable: .hinglish, missing: [.multilingual], download: .running(0.37), isNew: true) { meetings })),
            ("speech-words", AnyView(words)), ("speech-words-dark", dark(words)),
            ("speech-words-sheet", AnyView(model.project(ids.portal).map { SpeechWordsSheet(project: $0) })),
            ("speech-settings", AnyView(settings)), ("speech-settings-dark", dark(settings))
        ]
    }

    /// Sets what the speech part of the app says about itself while its picture is taken.
    private struct Pretend<Content: View>: View {
        @Environment(AppModel.self) private var model
        var usable: SpeechModel?
        var missing: [SpeechModel] = []
        var download = SpeechWork.Download.none
        var jobs: [RowID: SpeechWork.Job] = [:]
        var isNew = false
        @ViewBuilder let content: Content

        var body: some View {
            content.onAppear {
                model.update { $0.speechModelBefore = isNew ? "hinglish" : nil }
                model.recorder.closeTrial()
                model.recorder.speech.pretend(usable: usable, missing: missing, download: download, jobs: jobs)
            }
        }
    }
}
