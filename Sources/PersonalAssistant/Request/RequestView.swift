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
            var now = try RequestDetails.load(requestID, from: model.store, items: model.attention)
            now?.lookups = model.lookups(ofRequest: requestID)
            let project = now?.request.projectID
            now?.databaseLink = model.databaseLink(of: project)
            model.databasePreview?.fill(&now)
            details = now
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
            if let change = details.change { page { ChangeStep(details: details, change: change) } side: { ChangeAside(details: details, change: change) } }
        case .brief?:
            if let brief = details.brief {
                page { BriefStep(details: details, brief: brief) } first: { BriefCheck(details: details, brief: brief) } side: {
                    BriefAside(details: details)
                }
            }
        case .questions?:
            page { QuestionsStep(details: details) } side: { RequestAside(details: details) }
                .safeAreaInset(edge: .bottom, spacing: 0) { SendAnswersBar(details: details) }
        case nil:
            page {
                if details.state == .draft { DraftStep(details: details) } else { UnderWayStep(details: details, watch: watch) }
            } side: { RequestAside(details: details, showsWords: false) }
        }
    }

    private func page(@ViewBuilder main: () -> some View, @ViewBuilder side: () -> some View) -> some View {
        page(main: main, first: { EmptyView() }, side: side)
    }
    /// `first` stands above the main part when the window is narrow, so what waits isn't below everything else.
    private func page(@ViewBuilder main: () -> some View, @ViewBuilder first: () -> some View, @ViewBuilder side: () -> some View) -> some View {
        ScrollView {
            MainAndAside {
                VStack(alignment: .leading, spacing: 14) { main() }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 26) { side() }.frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 0) { first() }.frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 36).padding(.top, 22).padding(.bottom, 36).frame(maxWidth: 1240, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}
