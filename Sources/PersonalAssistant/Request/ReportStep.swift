import AppKit
import AssistantCore
import SwiftUI

/// The report in its six fixed parts, with questions about it below.
struct ReportStep: View {
    @Environment(AppModel.self) private var model
    let details: RequestDetails
    let report: Report
    let watch: RunWatch?
    @State private var hasMovedOn = false
    @State private var clashes: [Clash] = []
    @State private var again = LookedAgain()
    /// The look-up a claim's button went to.
    @State private var wantedLookup: String?

    private enum Part: String, CaseIterable, Identifiable {
        case request = "1. Request", today = "2. Today", data = "In the database now", change = "3. What would change", options = "4. Options",
             test = "5. Test and undo", reply = "6. Reply", more = "Ask more"
        var id: String { rawValue }
    }

    var body: some View {
        let drafts = WorkDrafts.shared.request(details.request.id), database = databasePart
        ScrollViewReader { reader in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    top(reader, hasDatabase: database != nil)
                    notices
                    parts(drafts, database: database)
                    AskMorePart(details: details, watch: watch).id(Part.more)
                    ReportPart(title: "So far") {
                        RequestTimeline(events: details.timeline, lookups: details.lookups)
                        if !details.files.isEmpty { RequestFiles(files: details.files) }
                    }
                }
                .padding(.horizontal, 36).padding(.bottom, 36).frame(maxWidth: 1240, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .environment(\.showLookup) { label in
                wantedLookup = label
                // After the list it may be in has opened.
                Task { reader.scrollTo(DatabaseNow.place(label), anchor: .top) }
            }
            .onChange(of: drafts.askRequests) { withAnimation(nil) { reader.scrollTo(Part.more, anchor: .top) } }
        }
        .task(id: report.id) {
            again = LookedAgain()
            await look()
        }
        .task(id: details.request.projectID) {
            if details.databaseLink == nil, details.state == .reportReady, let project = details.request.projectID { await model.findDatabase(of: project) }
        }
        .task(id: model.revision) {
            let assistant = model.assistant, id = details.request.id
            clashes = await Task.detached { assistant.clashes(of: id) }.value
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in Task { await look() } }
    }

    private func look() async {
        guard let project = details.request.projectID else { return }
        hasMovedOn = await model.assistant.codeHasChanged(since: report, project: project)
    }

    // MARK: The database

    private var databasePart: DatabasePartState? {
        guard let project = details.request.projectID else { return nil }
        return .of(details, guesses: model.databaseGuesses[project] ?? [], isDeclined: model.isDatabaseDeclined(project))
    }

    @ViewBuilder private func databaseSection(_ part: DatabasePartState) -> some View {
        switch part {
        case .findings(let findings):
            ReportPart(title: "In the database now", note: "What the app's look-ups brought back. It only reads.") {
                DatabaseNow(findings: findings, link: details.databaseLink, again: again, wanted: wantedLookup, lookAgain: lookAgain)
            }
        case .missing(let reason):
            ReportPart(title: "In the database now") { DatabaseMissing(reason: reason) { connectOrLook(reason) } }
        }
    }

    private func lookAgain() {
        again.isLooking = true
        let id = details.request.id
        Task {
            var result = LookedAgain(at: Date())
            do { result.differences = try await model.lookAgain(id) } catch { result.problem = error.localizedDescription }
            again = result
        }
    }

    private func connectOrLook(_ reason: DatabaseMissing.Reason) {
        let id = details.request.id
        if reason == .notLookedAt { model.perform { try await model.assistant.investigateWithDatabase(id) } } else if let project = details.request.projectID {
            model.askingDatabase = DatabaseAsk(project: project, request: id)
        }
    }

    private func top(_ reader: ScrollViewProxy, hasDatabase: Bool) -> some View {
        let sure = details.claims.filter { $0.verdict == .confirmed }.count
        let unsure = details.claims.filter { $0.verdict == .notConfirmed }.count
        return MainAndActions {
            WrappingRow(spacing: 18, lineSpacing: 4) {
                ForEach(Part.allCases.filter { $0 != .data || hasDatabase }) { part in
                    Button(part.rawValue) { reader.scrollTo(part, anchor: .top) }.buttonStyle(.textLink).font(.control)
                }
            }
            HStack(spacing: 12) {
                if report.checkedAt == nil { Text("The claims are being checked") } else if sure + unsure > 0 {
                    HStack(spacing: 5) {
                        Text("\(sure)").font(.controlStrong)
                        Label("confirmed", systemImage: "checkmark").foregroundStyle(Theme.good)
                    }
                    HStack(spacing: 5) {
                        Text("\(unsure)").font(.controlStrong)
                        Label("not confirmed", systemImage: "questionmark").foregroundStyle(Theme.second)
                    }
                }
            }.font(.control).fixedSize().accessibilityElement(children: .combine)
        }.padding(.vertical, 14)
    }

    @ViewBuilder private var notices: some View {
        VStack(alignment: .leading, spacing: 8) {
            if hasMovedOn {
                NoticeRow(text: "The code has changed since this report was written",
                          detail: "Lines may have moved, and a claim may no longer hold. Ask for a change to have it looked at again.",
                          symbol: "clock.arrow.circlepath")
            }
            let open = clashes.filter { !$0.wasDeclined }, declined = clashes.filter(\.wasDeclined)
            if !open.isEmpty {
                let files = Set(open.flatMap(\.files)).sorted()
                NoticeRow(text: open.count == 1 ? "Another open request touches the same files" : "\(open.count) other open requests touch the same files",
                          detail: files.prefix(5).joined(separator: ", ") + (files.count > 5 ? " and \(files.count - 5) more" : ""),
                          symbol: "arrow.triangle.merge") { titles(open) }
            }
            if !declined.isEmpty {
                NoticeRow(text: "You said no to something like this before", symbol: "nosign") { titles(declined) }
            }
        }.padding(.bottom, hasMovedOn || !clashes.isEmpty ? 20 : 0)
    }

    private func titles(_ clashes: [Clash]) -> some View {
        ForEach(clashes) { clash in
            Button { model.screen = .request(clash.requestID) } label: { Text(verbatim: clash.title) }.buttonStyle(.small)
                .help("Open this request")
        }
    }

    @ViewBuilder private func parts(_ drafts: RequestDrafts, database: DatabasePartState?) -> some View {
        ReportPart(title: "1. The request") {
            Text(verbatim: report.body.oneLine).font(.system(size: 17, weight: .semibold)).lineSpacing(4).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            ClientWords(details: details)
        }.id(Part.request)
        ReportPart(title: "2. How it works today", note: "Click a file to open it at that line in your editor.") {
            ClaimList(claims: claims(report.body.today), projectID: details.request.projectID)
        }.id(Part.today)
        if let database { databaseSection(database).id(Part.data) }
        ReportPart(title: "3. What would change") {
            ChangeList(changes: report.body.changes, claims: claims, projectID: details.request.projectID)
            let rest = leftOver
            if !rest.isEmpty {
                Text("Also looked for").font(.readingStrong).padding(.top, 4)
                ClaimList(claims: rest, projectID: details.request.projectID)
            }
        }.id(Part.change)
        ReportPart(title: "4. Options", note: "Smallest safe change first.") {
            OptionCards(options: report.body.options, chosen: details.state == .reportReady || details.state == .investigating
                        ? drafts.option(of: report) : details.approvedOption, canChoose: details.state == .reportReady) { drafts.choose($0, of: report) }
        }.id(Part.options)
        ReportPart(title: "5. Testing and undoing", note: report.body.dataChange == nil ? "" : "The app never runs these. A person does.") {
            TestAndUndo(report: report, dependsOn: claims(report.body.dataChange?.depends ?? []))
        }.id(Part.test)
        ReportPart(title: "6. Open questions and reply", note: "You send the reply yourself.") {
            if !report.body.openQuestions.isEmpty {
                Text("Still open").font(.readingStrong)
                PointList(points: report.body.openQuestions)
            }
            ReplyPanel(report: report, first: details.project?.replyLanguage ?? .english, drafts: drafts)
        }.id(Part.reply)
    }

    private func claims(_ keys: [String]) -> [Claim] { keys.compactMap { key in details.claims.first { $0.key == key } } }
    /// Claims no part of the report uses, such as what was searched for and not found.
    private var leftOver: [Claim] {
        let used = Set(report.body.today + report.body.changes.flatMap(\.claims))
        return details.claims.filter { !used.contains($0.key) }
    }
}

/// A ruled part with its name on the left.
struct ReportPart<Content: View>: View {
    let title: String
    var note = ""
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Rule()
            HStack(alignment: .top, spacing: 28) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(title).font(.section).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                    if !note.isEmpty { Text(note).font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true) }
                }.frame(width: 158, alignment: .leading)
                VStack(alignment: .leading, spacing: 14) { content }.frame(maxWidth: .infinity, alignment: .leading)
            }.padding(.vertical, 24)
        }.foregroundStyle(Theme.ink)
    }
}

/// Files a claim rests on. The same place found twice is shown once.
struct ClaimFiles: View {
    let claims: [Claim]
    let projectID: RowID?
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(lookups, id: \.self) { LookupButton(label: $0) }
            ForEach(places, id: \.self) { place in
                FileButton(path: place.file, line: place.line, projectID: projectID, quote: place.quote)
                if place.matches == false { Text("The quote isn't there now").font(.small).foregroundStyle(Theme.risk) }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
    private var lookups: [String] {
        var seen: Set<String> = []
        return claims.flatMap(\.evidence).compactMap(\.lookupLabel).filter { seen.insert($0).inserted }
    }
    private var places: [Evidence] {
        var seen: Set<String> = []
        return claims.flatMap(\.evidence).filter { $0.lookupLabel == nil && seen.insert("\($0.file):\($0.line)").inserted }.prefix(5).map { $0 }
    }
}

struct ClaimList: View {
    let claims: [Claim]
    let projectID: RowID?
    var body: some View {
        if claims.isEmpty { Text("The report says nothing here.").font(.reading).foregroundStyle(Theme.second) } else {
            VStack(spacing: 0) {
                ForEach(Array(claims.enumerated()), id: \.element.id) { index, claim in
                    if index > 0 { Rule() }
                    FactColumns(widths: [nil, 210, 116]) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: claim.text).font(.reading).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                            if claim.verdict == .notConfirmed, !claim.note.isEmpty {
                                Text(verbatim: claim.note).font(.control).lineSpacing(2).foregroundStyle(Theme.second)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        ClaimFiles(claims: [claim], projectID: projectID)
                        VerdictLabel(claim: claim).help(claim.note).frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(.horizontal, 16).padding(.vertical, 12)
                }
            }.ledgerPanel()
        }
    }
}

struct ChangeList: View {
    let changes: [ReportBody.Change]
    let claims: ([String]) -> [Claim]
    let projectID: RowID?
    var body: some View {
        if changes.isEmpty { Text("Nothing would change.").font(.reading).foregroundStyle(Theme.second) } else {
            VStack(spacing: 0) {
                ForEach(Array(changes.enumerated()), id: \.offset) { index, change in
                    let own = claims(change.claims)
                    if index > 0 { Rule() }
                    FactColumns(widths: [78, nil, 210, 116]) {
                        Text(change.area.label).font(.readingStrong)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(verbatim: change.text).font(.reading).lineSpacing(3).fixedSize(horizontal: false, vertical: true)
                            ForEach(own.filter { $0.verdict == .notConfirmed && !$0.note.isEmpty }) { claim in
                                Text(verbatim: claim.note).font(.control).lineSpacing(2).foregroundStyle(Theme.second)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }.textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                        ClaimFiles(claims: own, projectID: projectID)
                        // One weak claim makes the whole row unsure.
                        VStack { if let claim = own.first(where: { $0.verdict != .confirmed }) ?? own.first { VerdictLabel(claim: claim).help(claim.note) } }
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }.padding(.horizontal, 16).padding(.vertical, 12)
                }
            }.ledgerPanel()
        }
    }
}

struct OptionCards: View {
    let options: [ReportBody.Option]
    let chosen: Int?
    let canChoose: Bool
    let choose: (Int) -> Void

    var body: some View {
        EvenCards {
            ForEach(Array(options.enumerated()), id: \.offset) { index, option in
                Button { choose(index) } label: { card(option, index: index, isOn: chosen == index) }
                    .buttonStyle(.plain).disabled(!canChoose).accessibilityAddTraits(chosen == index ? [.isSelected] : [])
            }
        }
    }

    private func card(_ option: ReportBody.Option, index: Int, isOn: Bool) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 9) {
                RadioMark(isOn: isOn)
                Text("Option \(index.optionLetter)\(index == 0 ? ", suggested" : "")").font(.control).foregroundStyle(Theme.second)
            }
            Text(verbatim: option.title).font(.system(size: 15, weight: .semibold)).lineSpacing(2).fixedSize(horizontal: false, vertical: true)
            Label(option.risk.label, systemImage: symbol(option.risk)).font(.controlStrong).foregroundStyle(option.risk == .high ? Theme.risk : Theme.ink)
            Text(verbatim: option.riskWhy).font(.reading).lineSpacing(2).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 4) {
                ForEach(Array(option.steps.enumerated()), id: \.offset) { number, step in
                    HStack(alignment: .firstTextBaseline, spacing: 7) {
                        Text("\(number + 1).").monospacedDigit().foregroundStyle(Theme.second)
                        Text(verbatim: step).fixedSize(horizontal: false, vertical: true)
                    }.font(.control)
                }
            }.padding(.top, 2)
            Spacer(minLength: 0)
        }
        .multilineTextAlignment(.leading).foregroundStyle(Theme.ink).padding(.horizontal, 16).padding(.vertical, 14)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(isOn ? Theme.selected : Theme.panel, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(isOn ? Theme.ink : Theme.control, lineWidth: 1))
        .contentShape(RoundedRectangle(cornerRadius: 6)).hoverShade(isOn: canChoose)
    }

    private func symbol(_ risk: ReportBody.Option.Risk) -> String {
        switch risk {
        case .low: "checkmark"
        case .medium: "clock"
        case .high: "exclamationmark.triangle"
        }
    }
}
