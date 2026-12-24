import AssistantCore
import SwiftUI

/// Home before anything has been asked: the paste box right on the page, and what happens next.
struct EmptyHome: View {
    @Bindable var editor: DraftEditor
    let projectID: RowID?
    @Environment(AppModel.self) private var model

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            VStack(alignment: .leading, spacing: 5) {
                Text("Nothing needs you yet").font(projectID == nil ? .startTitle : .section).accessibilityAddTraits(.isHeader)
                Text(intro).font(.system(size: 15)).foregroundStyle(Theme.second)
            }
            if model.projects.isEmpty { addProject } else { paste }
            VStack(alignment: .leading, spacing: 14) {
                Text("What happens then").font(.section).accessibilityAddTraits(.isHeader)
                HStack(alignment: .top, spacing: 24) {
                    step(1, "It asks you", "Up to three questions, only when an answer would change the result.")
                    step(2, "It reads the code", "You check the brief first. The investigation can't change anything.")
                    step(3, "You get a report", "What it affects, the options with their risks, and a reply to send.")
                }
            }
            Text("From any app, press \(Text(model.settings.shortcut.label).fontWeight(.semibold).foregroundStyle(Theme.ink)) to paste a request without coming back here.")
                .font(.reading).foregroundStyle(Theme.second)
        }
        .frame(maxWidth: 860, alignment: .leading).padding(.top, projectID == nil ? 24 : 0)
    }

    private var intro: String {
        if model.projects.isEmpty { return "Add a project first, so the app knows whose code to read." }
        let name = model.project(projectID)?.name ?? (model.projects.count == 1 ? model.projects[0].name : nil)
        return "\(name.map { "\($0) is ready." } ?? "Your projects are ready.") Paste the first thing a client asked for."
    }

    private var addProject: some View {
        Button("Add a project") { model.isAddingProject = true }.buttonStyle(.main)
    }

    private var paste: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("What did the client send?").font(.system(size: 15, weight: .semibold))
            MessageBox(editor: editor).frame(height: 130)
            DraftFiles(editor: editor)
            HStack(alignment: .bottom, spacing: 10) {
                Field(title: "Project") { ProjectPicker(editor: editor).frame(width: 220).frame(minHeight: 32) }
                Button { editor.chooseFiles() } label: { Label("Add a file", systemImage: "plus") }.buttonStyle(.normal)
                Spacer()
                Button(editor.isStarting ? "Starting…" : "Start") { Task { await editor.start() } }.buttonStyle(.main)
                    .keyboardShortcut(.return).disabled(!editor.canStart)
                    .help(editor.whyNotStart ?? "Start (⌘↩)")
            }
            SuggestedProject(editor: editor)
            if editor.hasContent, editor.projectID != nil || editor.suggestion == nil, let reason = editor.whyNotStart {
                Label(reason, systemImage: "info.circle").font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            }
            if let problem = editor.problem { ProblemNote(text: problem) }
        }.waitingPanel(padding: 20)
    }

    private func step(_ number: Int, _ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Rectangle().fill(Theme.ink).frame(height: 2).padding(.bottom, 8)
            Text("\(number). \(title)").font(.readingStrong)
            Text(detail).font(.reading).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}
