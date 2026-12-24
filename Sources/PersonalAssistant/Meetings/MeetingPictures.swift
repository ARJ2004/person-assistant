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
        /// Right after the update, with only the older model here.
        func updated(@ViewBuilder _ view: () -> some View) -> some View {
            Pretend(standIn: .hinglish, missing: SpeechModel.best.parts, isNew: true, content: view)
        }
        func pass(_ number: Int, _ stage: SpeechProgress.Stage, _ fraction: Double) -> SpeechProgress { .init(stage: stage, fraction: fraction, pass: number, passes: 2) }
        func dark(_ view: some View) -> AnyView { AnyView(view.preferredColorScheme(.dark)) }
        let corrected = Pretend { transcript(rare.corrected, height: 960) }
        let meetings = MeetingsView().frame(width: 1048, height: 700)
        let settings = ScreenScroll(maxWidth: 1000) { MeetingSettings() }.frame(width: 1000, height: 1100)
        let words = ScreenScroll(maxWidth: 1000) {
            if let portal = model.project(ids.portal) { SpeechWordsSection(project: portal) }
            if let hr = model.project(ids.hr) { SpeechWordsSection(project: hr) }
        }.frame(width: 1000, height: 640)
        return [
            ("text-corrected", AnyView(corrected)), ("text-corrected-dark", dark(corrected)),
            ("text-correcting", AnyView(Pretend { transcript(rare.correcting) })),
            ("text-not-corrected", AnyView(Pretend { transcript(rare.uncorrected) })),
            ("text-older", AnyView(Pretend { transcript(rare.older) })),
            ("text-older-dark", dark(updated { transcript(rare.older) })),
            ("text-older-download", AnyView(updated { transcript(rare.older) })),
            ("text-older-narrow", AnyView(updated { transcript(rare.older, width: 660, height: 900) })),
            ("text-again", AnyView(Pretend(jobs: [rare.older: SpeechWork.job(pass(2, .transcribing, 0.62))]) { transcript(rare.older) })),
            ("text-again-first", AnyView(Pretend(jobs: [rare.older: SpeechWork.job(pass(1, .preparingModel, 0))]) { transcript(rare.older) })),
            ("text-narrow", AnyView(Pretend { transcript(rare.corrected, width: 660, height: 900) })),
            ("model-first", AnyView(Pretend(isReady: false, missing: SpeechModel.best.parts) { meetings })),
            ("model-better", AnyView(updated { meetings })), ("model-better-dark", dark(updated { meetings })),
            ("model-downloading", AnyView(Pretend(standIn: .hinglish, missing: SpeechModel.best.parts, download: .running(0.37), isNew: true) { meetings })),
            ("model-download-failed", AnyView(Pretend(standIn: .hinglish, missing: SpeechModel.best.parts,
                                                      download: .failed(ModelStoreError.noSpace(needed: 2_200_000_000).localizedDescription), isNew: true) { meetings })),
            ("speech-words", AnyView(words)), ("speech-words-dark", dark(words)),
            ("speech-words-sheet", AnyView(model.project(ids.portal).map { SpeechWordsSheet(project: $0) })),
            ("speech-settings", AnyView(settings)), ("speech-settings-dark", dark(settings)),
            ("speech-settings-updated", AnyView(Pretend(standIn: .hinglish, missing: SpeechModel.best.parts, isNew: true, installed: ["hinglish", "speakers"]) { settings })),
            ("speech-settings-done", AnyView(Pretend(installed: ["best", "multilingual", "hinglish-apex", "hinglish", "speakers"]) { settings })),
            ("speech-settings-done-dark", dark(Pretend(installed: ["best", "multilingual", "hinglish-apex", "hinglish", "speakers"]) { settings }))
        ]
    }

    /// Sets what the speech part of the app says about itself while its picture is taken.
    private struct Pretend<Content: View>: View {
        @Environment(AppModel.self) private var model
        var isReady = true
        var standIn: SpeechModel?
        var missing: [SpeechModel] = []
        var download = SpeechWork.Download.none
        var jobs: [RowID: SpeechWork.Job] = [:]
        var isNew = false
        var installed: Set<String> = []
        @ViewBuilder let content: Content

        var body: some View {
            content.onAppear {
                model.update { $0.speechModelBefore = isNew ? "hinglish" : nil }
                model.recorder.closeTrial()
                SpeechDownloads.of(model.assistant).pretend(installed: installed)
                model.recorder.speech.pretend(isReady: isReady, standIn: standIn, missing: missing, download: download, jobs: jobs)
            }
        }
    }
}
