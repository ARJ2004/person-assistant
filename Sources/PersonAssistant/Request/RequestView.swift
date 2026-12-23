import AssistantCore
import SwiftUI

/// Opens the paste window on a saved draft. Set by whoever owns that window; without it the button isn't shown.
private struct OpenDraftKey: EnvironmentKey {
    static let defaultValue: (@MainActor (RowID) -> Void)? = nil
}
extension EnvironmentValues {
    var openDraftInPasteWindow: (@MainActor (RowID) -> Void)? {
        get { self[OpenDraftKey.self] }
        set { self[OpenDraftKey.self] = newValue }
    }
}

/// One request, from the first words to the merged change.
struct RequestView: View {
    let requestID: RowID
    var body: some View { RequestScreen(requestID: requestID).id(requestID) }
}

private struct RequestScreen: View {
    @Environment(AppModel.self) private var model
    let requestID: RowID
    @State private var details: RequestDetails?
    @State private var watch: RunWatch?
    @State private var isGone = false
    /// The part the user went to. Nil follows the request as it moves on.
    @State private var picked: RequestTab?

    var body: some View {
        VStack(spacing: 0) {
            if let details {
                let tab = picked ?? details.firstTab
                RequestHeader(details: details, current: tab) { picked = $0 }
                RequestStanding(details: details, watch: watch, tab: tab) { picked = nil }
                RequestContent(details: details, watch: watch, tab: tab)
            } else if isGone {
                EmptyNote(title: "This request was deleted", detail: "Choose another one on the left.").padding(36)
                Spacer()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.window)
        .onChange(of: model.revision, initial: true) { read() }
    }

    private func read() {
        do {
            let before = details?.state
            details = try RequestDetails.load(requestID, from: model.store, items: model.attention)
            isGone = details == nil
            watch = details?.state.isWorking == true || details?.state == .stuck ? model.runWatch(requestID) : nil
            // Once it moves on, the screen goes along.
            if let before, before != details?.state { picked = nil }
        } catch { model.problem = error.localizedDescription }
    }
}

private struct RequestContent: View {
    let details: RequestDetails
    let watch: RunWatch?
    let tab: RequestTab?

    var body: some View {
        switch tab {
        case .report?:
            if let report = details.report { ReportStep(details: details, report: report, watch: watch) }
        case .change?:
            if let change = details.change { page { ChangeStep(details: details, change: change) } aside: { ChangeAside(details: details, change: change) } }
        case .brief?:
            if let brief = details.brief { page { BriefStep(details: details, brief: brief) } aside: { BriefAside(details: details, brief: brief) } }
        case .questions?:
            page { QuestionsStep(details: details) } aside: { RequestAside(details: details) }
                .safeAreaInset(edge: .bottom, spacing: 0) { SendAnswersBar(details: details) }
        case nil:
            page {
                if details.state == .draft { DraftStep(details: details) } else { UnderWayStep(details: details, watch: watch) }
            } aside: { RequestAside(details: details, showsWords: false) }
        }
    }

    private func page(@ViewBuilder main: () -> some View, @ViewBuilder aside: () -> some View) -> some View {
        ScrollView {
            MainAndAside {
                VStack(alignment: .leading, spacing: 14) { main() }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 26) { aside() }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 36).padding(.top, 22).padding(.bottom, 36).frame(maxWidth: 1240, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
