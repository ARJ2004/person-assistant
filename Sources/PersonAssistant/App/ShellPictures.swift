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
        draft.cut = MessageCut(draft.text)
        let problem = try? JSON.decode(EngineProblem.self, from: #"{"engine":"claude_code","failure":{"signedOut":{}},"action":"claude auth login"}"#)
        return [
            ("first-start-check", AnyView(FirstStartView(step: .check).frame(width: 880, height: 620))),
            ("split", AnyView(QuickPasteView(editor: draft, close: {}).frame(width: 760, height: 560))),
            ("home-empty", AnyView(ScreenScroll { EmptyHome(editor: DraftEditor(model: model), projectID: nil) }.frame(width: 1000, height: 760))),
            ("home-narrow", AnyView(HomeView(projectID: nil).frame(width: 640, height: 760))),
            ("engine-fix", AnyView(problem.map { EngineFix(problem: $0, isMain: true).padding(30).background(Theme.markerSoft) })),
            ("menu", AnyView(MenuBarContent(delegate: AppDelegate()).padding(20).background(Theme.sidebar))),
            ("icon", AnyView(Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 512, height: 512)))
        ]
    }
}
