import AssistantCore
import SwiftUI

/// What waits on the user, what's running and what's done, for all projects or for one.
struct HomeView: View {
    let projectID: RowID?
    @Environment(AppModel.self) private var model
    @State private var page = HomePage()
    @State private var first: DraftEditor?

    var body: some View {
        ScreenScroll {
            VStack(alignment: .leading, spacing: 18) {
                if let project = model.project(projectID) {
                    HStack(alignment: .top, spacing: 12) {
                        Text(verbatim: project.name).font(.screenTitle).lineLimit(2).textSelection(.enabled).accessibilityAddTraits(.isHeader)
                        Spacer(minLength: 8)
                        Button("Project settings") { model.screen = .projectSettings(project.id) }.buttonStyle(.small)
                    }
                }
                if showsStart, let first { EmptyHome(editor: first, projectID: projectID) } else { lists }
            }
        }
        .onChange(of: model.revision, initial: true) {
            page = HomePage(model, project: projectID)
            if first == nil && page.isEmpty { first = DraftEditor(model: model, project: projectID) }
        }
        .onDisappear { first?.close() }
    }

    /// The draft being typed in the start box doesn't count, or the box would vanish while the user types.
    private var showsStart: Bool {
        guard let first else { return false }
        return page.waiting.isEmpty && page.working.isEmpty && page.approved.isEmpty && page.done.isEmpty
            && page.drafts.allSatisfy { $0.id == first.id }
    }

    private var lists: some View {
        VStack(alignment: .leading, spacing: 30) {
            WaitingSection(rows: page.waiting, projectID: projectID)
            if !page.working.isEmpty { WorkingSection(rows: page.working, showsProject: projectID == nil) }
            if !page.approved.isEmpty {
                RequestSection(title: "Approved, to finish", note: "Do the work or start the change, then mark it done", rows: page.approved, showsProject: projectID == nil)
            }
            if !page.drafts.isEmpty { DraftSection(rows: page.drafts, showsProject: projectID == nil) }
            if !page.done.isEmpty { RequestSection(title: "Finished", rows: page.done, linksToAll: true, showsProject: projectID == nil) }
        }
    }
}

struct SectionHead<Trailing: View>: View {
    let title: String
    var isScreenTitle = false
    @ViewBuilder let trailing: Trailing
    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title).font(isScreenTitle ? .screenTitle : .section).accessibilityAddTraits(.isHeader)
            trailing
        }.padding(.bottom, isScreenTitle ? 12 : 8)
    }
}

// MARK: Needs your attention

private struct WaitingSection: View {
    let rows: [HomePage.Waiting]
    let projectID: RowID?
    @Environment(\.isNarrow) private var isNarrow

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHead(title: "Needs your attention", isScreenTitle: projectID == nil) {
                WaitingCount(count: rows.count)
                Spacer(minLength: 8)
                if rows.count > 1 && !isNarrow {
                    Text("What blocks work comes first, then the longest wait").font(.control).foregroundStyle(Theme.second)
                        .lineLimit(1).layoutPriority(-1)
                }
            }
            if rows.isEmpty {
                EmptyNote(title: "Nothing needs you", detail: "Questions, briefs and reports appear here when they wait on you.")
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Rule() }
                        WaitingRow(row: row, isFirst: index == 0, showsProject: projectID == nil)
                    }
                }.ledgerPanel()
            }
        }
    }
}

private struct WaitingRow: View {
    let row: HomePage.Waiting
    let isFirst: Bool
    let showsProject: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.isNarrow) private var isNarrow

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            if !isNarrow { labels.frame(width: 156, alignment: .leading) }
            VStack(alignment: .leading, spacing: 4) {
                if isNarrow { labels }
                Text(row.title).font(.system(size: isFirst ? 17 : 15, weight: .semibold)).lineLimit(4)
                Text(row.detail).font(.reading)
                if !row.why.isEmpty { Text(row.why).font(.control).foregroundStyle(Theme.second) }
                if case .engine(let trouble) = row.action { EngineFix(trouble: trouble, isMain: isFirst).padding(.top, 6) }
                if case .guideLine = row.action { guideButtons.padding(.top, 6) }
            }
            .fixedSize(horizontal: false, vertical: true).frame(maxWidth: .infinity, alignment: .leading)
            if !isNarrow { waited.lineLimit(1).frame(width: 126, alignment: .leading).padding(.top, 2) }
            if case .open(let title) = row.action {
                Button(title) { model.open(row.item) }.buttonStyle(AppButtonStyle(kind: isFirst ? .main : .normal))
                    .fixedSize().frame(minWidth: isNarrow ? 0 : 152, alignment: .trailing)
                    .accessibilityHint(row.title)
            }
            if case .database(let project) = row.action { databaseButtons(project) }
        }
        .padding(.horizontal, 20).padding(.vertical, isFirst ? 20 : 15)
        .background(isFirst ? Theme.markerSoft : .clear)
        // The whole row works like its button, which is what the keyboard and VoiceOver use.
        .contentShape(Rectangle())
        .onTapGesture { if opens { model.open(row.item) } }
        .hoverShade(radius: 0, isOn: opens)
        .accessibilityElement(children: .contain)
    }

    private var opens: Bool {
        switch row.action {
        case .open, .database: true
        case .engine, .guideLine: false
        }
    }
    private func databaseButtons(_ project: RowID) -> some View {
        HStack(spacing: 6) {
            Button("Connect") { model.open(row.item) }.buttonStyle(AppButtonStyle(kind: isFirst ? .main : .normal)).fixedSize().accessibilityHint(row.title)
            MoreMenu(label: "More about this database") {
                Button("Not for this project") { model.declineDatabase(of: project) }
                Button("Project settings") { model.screen = .projectSettings(project) }
            }
        }.frame(minWidth: isNarrow ? 0 : 152, alignment: .trailing)
    }
    private var labels: some View {
        VStack(alignment: .leading, spacing: 5) {
            WaitingTag(title: row.item.shortLabel, symbol: row.item.symbol)
            HStack(spacing: 12) {
                if showsProject { Text(row.project).font(.control).foregroundStyle(Theme.second).lineLimit(isNarrow ? 1 : 2) }
                if isNarrow { waited.fixedSize() }
            }
        }
    }
    private var waited: some View {
        Waited(since: row.item.createdAt).font(.control).foregroundStyle(Theme.second)
    }
    private var guideButtons: some View {
        HStack(spacing: 8) {
            Button("Add it") { settle(true) }.buttonStyle(AppButtonStyle(kind: isFirst ? .main : .normal))
            Button("Leave it out") { settle(false) }.buttonStyle(.normal)
        }
    }
    private func settle(_ add: Bool) { model.perform { try model.assistant.settleGuideLine(row.item, add: add) } }
}

// MARK: Working

private struct WorkingSection: View {
    let rows: [HomePage.Working]
    let showsProject: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHead(title: "Working") {
                Text("\(rows.count)").font(.control).foregroundStyle(Theme.second)
                Spacer(minLength: 8)
                Text(model.settings.runsAtOnce == 1 ? "One run at a time" : "Up to \(model.settings.runsAtOnce) runs at a time")
                    .font(.control).foregroundStyle(Theme.second)
            }
            LazyVStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Rule() }
                    WorkingRow(row: row, showsProject: showsProject)
                }
            }.ledgerPanel()
        }
    }
}

private struct WorkingRow: View {
    let row: HomePage.Working
    let showsProject: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.isNarrow) private var isNarrow

    var body: some View {
        HStack(alignment: .center, spacing: 24) {
            if !isNarrow { labels.frame(width: 156, alignment: .leading) }
            Button { model.screen = .request(row.id) } label: {
                VStack(alignment: .leading, spacing: 2) {
                    if isNarrow { labels }
                    Text(row.title).font(.readingStrong).lineLimit(3)
                    Text(now?.activity ?? "Getting started").font(.control).foregroundStyle(Theme.second)
                }
                .fixedSize(horizontal: false, vertical: true).multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()).hoverShade(radius: 4)
            }.buttonStyle(.plain)
            if !isNarrow {
                Group {
                    if let now { Waited(since: now.startedAt, prefix: "For") }
                }.font(.control).foregroundStyle(Theme.second).frame(width: 126, alignment: .leading)
            }
            Button { model.perform { try await model.assistant.stop(row.id) } } label: { Label("Stop", systemImage: "stop") }
                .buttonStyle(.small).fixedSize().frame(minWidth: isNarrow ? 0 : 152, alignment: .trailing)
                .accessibilityLabel("Stop: \(row.title)").help("Stops this run. What was found so far is saved.")
        }
        .padding(.horizontal, 20).padding(.vertical, 10)
    }
    private var now: LiveRun? { row.liveID.flatMap { model.live[$0] } ?? row.activity }
    private var labels: some View {
        VStack(alignment: .leading, spacing: 1) {
            StateLabel(state: row.request.state)
            if showsProject { Text(row.project).font(.control).foregroundStyle(Theme.second).lineLimit(1) }
        }
    }
}

// MARK: Drafts, approved and done

private struct DraftSection: View {
    let rows: [HomePage.Row]
    let showsProject: Bool
    @Environment(AppModel.self) private var model
    @Environment(AppDelegate.self) private var delegate: AppDelegate?
    @State private var deleting: HomePage.Row?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHead(title: "Drafts") { Text("Nothing starts until you say so").font(.control).foregroundStyle(Theme.second) }
            LazyVStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Rule() }
                    HStack(spacing: 24) {
                        RequestRow(row: row, showsProject: showsProject) { delegate?.quickPaste.show(draft: row.id) }
                        HStack(spacing: 4) {
                            Button("Continue") { delegate?.quickPaste.show(draft: row.id) }.buttonStyle(.small)
                            IconButton(title: "Delete this draft", symbol: "trash") { deleting = row }
                        }.padding(.trailing, 12)
                    }
                }
            }.ledgerPanel()
        }
        .confirmationDialog("Delete this draft?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { row in
            Button("Delete Draft", role: .destructive) { model.perform { try await model.assistant.deleteRequest(row.id) } }
        } message: { _ in Text("The message and its files are deleted from this app. The files you added them from stay where they are.") }
    }
}

private struct RequestSection: View {
    let title: String
    var note = ""
    let rows: [HomePage.Row]
    var linksToAll = false
    let showsProject: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SectionHead(title: title) {
                Text(note).font(.control).foregroundStyle(Theme.second)
                Spacer(minLength: 8)
                if linksToAll { Button("All past requests") { model.screen = .history }.buttonStyle(.textLink).font(.control) }
            }
            LazyVStack(spacing: 0) {
                ForEach(Array(rows.enumerated()), id: \.element.id) { index, row in
                    if index > 0 { Rule() }
                    RequestRow(row: row, showsProject: showsProject) { model.screen = .request(row.id) }
                }
            }.ledgerPanel()
        }
    }
}

private struct RequestRow: View {
    let row: HomePage.Row
    let showsProject: Bool
    let action: () -> Void
    @Environment(\.isNarrow) private var isNarrow

    var body: some View {
        Button(action: action) {
            HStack(spacing: 24) {
                StateLabel(state: row.request.state).frame(width: isNarrow ? nil : 156, alignment: .leading)
                Text(row.title).font(.control).lineLimit(2).multilineTextAlignment(.leading).frame(maxWidth: .infinity, alignment: .leading)
                if !isNarrow && showsProject {
                    Text(row.project.isEmpty ? "No project" : row.project).font(.control).foregroundStyle(Theme.second).lineLimit(1)
                        .frame(width: 126, alignment: .leading)
                }
                Text(When.words(row.request.updatedAt)).font(.control).foregroundStyle(Theme.second).lineLimit(1)
                    .frame(minWidth: isNarrow ? 0 : 120, alignment: .trailing)
            }
            .padding(.horizontal, 20).padding(.vertical, 9)
            .contentShape(Rectangle()).hoverShade(radius: 0)
        }.buttonStyle(.plain)
    }
}
