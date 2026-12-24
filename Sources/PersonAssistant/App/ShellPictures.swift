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

    /// A program that's ready, so most pictures show the app as it is on a good day.
    static var ready: EngineProbe {
        var probe = signedOut
        probe.signIn = .subscription(expires: nil)
        return probe
    }
    static var signedOut: EngineProbe {
        var probe = EngineProbe.missing
        probe.program = URL(fileURLWithPath: "/usr/local/bin/claude")
        probe.version = "2.1.357"
        return probe
    }

    /// Long titles and Hindi, which take more room than the usual words. Made late, so the other pictures stay as they are.
    static func longWords(_ model: AppModel, project: RowID) -> [(String, Screen)] {
        let assistant = model.assistant
        let hindi = "नमस्ते, कृपया गोदाम के सभी लंबित ऑर्डर की डिलीवरी तारीख 15 जनवरी कर दीजिए। जिन ऑर्डर का इनवॉइस बन चुका है, उन्हें अभी मत बदलिए।\nसप्लायर को ईमेल न जाए।"
        let long = "Show the supplier's phone number, the purchase manager's name and the expected delivery window on every printed purchase order and on the PDF that goes to the warehouse each morning"
        do {
            let draft = try assistant.saveDraft(nil, text: hindi, project: project, sender: "ग्राहक, खरीद विभाग", channel: "WhatsApp", receivedAt: Date())
            let working = try assistant.saveDraft(nil, text: long + ".", project: project, sender: "Client, the warehouse team of the northern region",
                                                  channel: "Email", receivedAt: Date())
            try assistant.rename(working, to: long)
            model.perform { try await assistant.start(working) }
            let chat = try assistant.newChat(in: project)
            try assistant.renameChat(chat, to: "जिन ऑर्डर का इनवॉइस बन चुका है उनकी डिलीवरी तारीख बदलने पर और क्या-क्या बदलता है?")
            model.perform { try await assistant.send(hindi, in: chat) }
            return [("hindi-draft", .request(draft)), ("long-title", .request(working)), ("hindi-chat", .chat(chat))]
        } catch { print("demo: \(error)"); return [] }
    }

    private static func emptyProject(_ model: AppModel) -> RowID? {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("stock-app", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let id = try? model.assistant.addProject(name: "Stock App", folders: [folder])
        model.refresh()
        return id
    }

    static func views(_ model: AppModel) -> [(String, AnyView)] {
        let draft = DraftEditor(model: model)
        if let saved = model.drafts.first { draft.load(saved.id) }
        let typed = DraftEditor(model: model)
        if let saved = model.drafts.first { typed.load(saved.id) }
        draft.cut = MessageCut(draft.text)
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
            ("engine-fix", AnyView(EngineNotice(trouble: EngineTrouble(engine: .claudeCode, failure: .signedOut)).frame(width: 640).padding(30).background(Theme.window))),
            ("engine-limit", AnyView(EngineNotice(trouble: EngineTrouble(engine: .claudeCode, failure: .planLimit(resets: Date().addingTimeInterval(7200))))
                .frame(width: 640).padding(30).background(Theme.window))),
            ("buttons", AnyView(ButtonLooks(isDark: false))), ("dark-buttons", AnyView(ButtonLooks(isDark: true))),
            ("project-empty", AnyView(HomeView(projectID: emptyProject(model)).frame(width: 1000, height: 760))),
            ("menu", AnyView(MenuBarContent(delegate: AppDelegate()).padding(20).background(Theme.sidebar))),
            ("icon", AnyView(Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 512, height: 512)))
        ]
    }
}

/// Every button, on and off, on both backgrounds they stand on.
private struct ButtonLooks: View {
    let isDark: Bool
    var body: some View {
        VStack(spacing: 0) {
            ForEach([false, true], id: \.self) { isYellow in
                VStack(alignment: .leading, spacing: 10) {
                    ForEach([true, false], id: \.self) { isOn in
                        HStack(spacing: 10) {
                            Button("Start") {}.buttonStyle(.main)
                            Button("Save as draft") {}.buttonStyle(.normal)
                            Button("Edit") {}.buttonStyle(.small)
                            Button("Undo") {}.buttonStyle(.quiet)
                            Button("Remove project…") {}.buttonStyle(.risk)
                        }.disabled(!isOn)
                    }
                }.padding(24).background(isYellow ? Theme.markerSoft : Theme.window)
            }
        }.frame(width: 560).background(Theme.window).preferredColorScheme(isDark ? .dark : .light)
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
