import AppKit
import AssistantCore
import SwiftUI

/// Made-up content for the pictures of screens that demo data alone doesn't reach.
@MainActor
enum ShellPictures {
    static func draft(_ model: AppModel) -> RowID? {
        let text = """
        Hi team, two things for this week:
        1. Please show the supplier's phone number on the printed purchase order.
        2. The delivery date filter forgets its value when we go back. Can you check?
        """
        guard let draft = try? model.assistant.saveDraft(nil, text: text, project: nil, sender: "Client, warehouse", channel: "WhatsApp",
                                                         receivedAt: Date().addingTimeInterval(-900)) else { return nil }
        let sheet = FileManager.default.temporaryDirectory.appendingPathComponent("suppliers.csv")
        try? Data("supplier,phone\nNorth Traders,none\nLakeside,none\n".utf8).write(to: sheet)
        try? model.assistant.addFile(sheet, to: draft)
        return draft
    }

    static func views(_ model: AppModel) -> [(String, AnyView)] {
        let draft = DraftEditor(model: model)
        if let saved = model.drafts.first { draft.load(saved.id) }
        let typed = DraftEditor(model: model)
        if let saved = model.drafts.first { typed.load(saved.id) }
        draft.cut = MessageCut(draft.text)
        let problem = try? JSON.decode(EngineProblem.self, from: #"{"engine":"claude_code","failure":{"signedOut":{}},"action":"claude auth login"}"#)
        let id = model.projects.first?.id ?? ""
        let scan = try? JSON.decode(ProjectScan.self, from: #"{"languages":["TypeScript","SQL"],"fileCount":1240,"suggestedCommands":[],"secretFiles":["config/live.properties",".env.production"]}"#)
        return [
            ("settings-middle", AnyView(SettingsView().defaultScrollAnchor(.center).frame(width: 1000, height: 780))),
            ("settings-end", AnyView(SettingsView().defaultScrollAnchor(.bottom).frame(width: 1000, height: 780))),
            ("project-settings-middle", AnyView(ProjectSettingsView(projectID: id).defaultScrollAnchor(.center).frame(width: 1000, height: 780))),
            ("project-settings-end", AnyView(ProjectSettingsView(projectID: id).defaultScrollAnchor(.bottom).frame(width: 1000, height: 780))),
            ("home-end", AnyView(HomeView(projectID: nil).defaultScrollAnchor(.bottom).frame(width: 1000, height: 780))),
            ("setup-questions", AnyView(WithSetup(project: id, isFinal: false))),
            ("setup-guide", AnyView(WithSetup(project: id, isFinal: true))),
            ("added-project", AnyView(model.projects.first.map { project in
                VStack(alignment: .leading, spacing: 22) { AddedProject(project: project, scan: scan, folders: []) }.padding(40).frame(width: 720).background(Theme.window)
            })),
            ("first-start-check", AnyView(FirstStartView(step: .check).frame(width: 880, height: 620))),
            ("split", AnyView(QuickPasteView(editor: draft, close: {}).frame(width: 760, height: 560))),
            ("home-empty", AnyView(ScreenScroll { EmptyHome(editor: DraftEditor(model: model), projectID: nil) }.frame(width: 1000, height: 760))),
            ("dark-quick-paste", AnyView(QuickPasteView(editor: typed, close: {}).frame(width: 760, height: 560).preferredColorScheme(.dark))),
            ("dark-project-settings", AnyView(ProjectSettingsView(projectID: id).frame(width: 1000, height: 780).preferredColorScheme(.dark))),
            ("home-narrow", AnyView(HomeView(projectID: nil).frame(width: 640, height: 760))),
            ("engine-fix", AnyView(problem.map { EngineFix(problem: $0, isMain: true).frame(width: 640).padding(30).background(Theme.markerSoft) })),
            ("menu", AnyView(MenuBarContent(delegate: AppDelegate()).padding(20).background(Theme.sidebar))),
            ("icon", AnyView(Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 512, height: 512)))
        ]
    }
}

/// Project settings with setup waiting for answers, or for the guide to be checked.
private struct WithSetup: View {
    let project: RowID
    let isFinal: Bool
    @Environment(AppModel.self) private var model

    var body: some View {
        ProjectSettingsView(projectID: project).frame(width: 900, height: 700).onAppear {
            let questions = #"[{"text":"Who has to approve a change to payroll?","depends":"Whether a report tells you to ask first.","choices":["The HR lead","Nobody"],"suggestion":"The HR lead"}]"#
            let text = ##"{"guide":"# HR App\n\n- Leave is counted in days, never hours.\n- payslips are made by a nightly job.","questions":\##(isFinal ? "[]" : questions),"answers":[],"commands":[{"command":"npm run test","why":"Runs the unit tests"}],"words":["leave","payslip"],"isFinal":\##(isFinal)}"##
            guard let draft = try? JSON.decode(SetupDraft.self, from: text) else { return }
            try? model.store.saveSetting("setup:\(project)", draft)
        }
    }
}
