import AppKit
import AssistantCore
import SwiftUI

struct ProjectSettingsView: View {
    let projectID: RowID
    @Environment(AppModel.self) private var model
    @State private var project: Project?
    @State private var folders: [URL] = []
    @State private var branches: [String: String] = [:]
    @State private var scan: ProjectScan?
    @State private var isRemoving = false
    @State private var isEditingBlocked = false
    /// Setup goes to the top while it needs the user.
    @State private var isSetupWaiting = false

    var body: some View {
        ScreenScroll(maxWidth: 1000) {
            if let project { sections(project) } else {
                EmptyNote(title: "This project isn't here any more", detail: "It was removed. Its folders weren't touched.")
            }
        }
        .onChange(of: model.revision, initial: true, load)
        .task(id: folders) { await lookAtFolders() }
    }

    private func sections(_ project: Project) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Project settings").font(.control).foregroundStyle(Theme.second)
                Text(project.name).font(.screenTitle).accessibilityAddTraits(.isHeader)
            }.padding(.bottom, 20)
            if let open = scan?.secretFiles.filter({ !BlockedFiles.cover($0, by: project.blockedFiles) }), !open.isEmpty {
                SecretFilesNote(files: open, folders: folders) { change { $0.blockedFiles += open } }.padding(.bottom, 20)
            }
            if isSetupWaiting { ProjectSetupSection(project: project) }
            nameAndFolders(project)
            if !isSetupWaiting { ProjectSetupSection(project: project) }
            SpeechWordsSection(project: project)
            running(project)
            reading(project)
            DatabaseSection(project: project)
            blocked(project)
            commands(project)
            SkillsSection(project: project)
            ScoresSection(project: project)
            ending(project)
        }
    }

    private func nameAndFolders(_ project: Project) -> some View {
        SettingsSection(title: "Name and folders", note: "Renaming changes nothing on disk.") {
            Field(title: "Name") { SavingField(value: project.name, isRequired: true) { name in change { $0.name = name } } }.frame(maxWidth: 320)
            Field(title: "Words clients use for it", note: "The app suggests this project when a message has these words. Separate them with commas.") {
                SavingField(prompt: "orders, purchase order, delivery", value: project.words) { words in change { $0.words = words } }
            }.frame(maxWidth: 560)
            FolderList(folders: folders, branches: branches, remove: { gone in save(folders.filter { $0 != gone }) },
                       chooseAgain: chooseAgain, makeFirst: { first in save([first] + folders.filter { $0 != first }) })
                .modifier(FolderDrop { save(folders + $0) })
            Button { save(folders + FilePanels.folders(message: "Choose a folder to add to \(project.name)")) } label: {
                Label("Add a folder", systemImage: "plus")
            }.buttonStyle(.small)
        }
    }

    @ViewBuilder private func running(_ project: Project) -> some View {
        SettingsSection(title: "Subscription", note: "What runs the requests of this project.") {
            EnginePicker(followsTitle: "\(model.settings.engine.subscriptionName), same as the app", engine: project.engine) { engine in
                change { $0.engine = engine }
            }
        }
        SettingsSection(title: "Before a run", note: "You stay in charge of what starts.") {
            Text("You see the brief before an investigation, so you can fix guesses before anything runs.").font(.reading)
                .fixedSize(horizontal: false, vertical: true)
            CheckRow(title: "Skip the brief for simple questions", note: "Applies only to requests sorted as a question",
                     isOn: Binding(get: { project.skipBriefForQuestions }, set: { isOn in change { $0.skipBriefForQuestions = isOn } }))
        }
    }

    private func reading(_ project: Project) -> some View {
        SettingsSection(title: "Reading and replying") {
            HStack(alignment: .top, spacing: 24) {
                Field(title: "Open code links in") {
                    Picker("Open code links in", selection: Binding(get: { project.editor }, set: { editor in change { $0.editor = editor } })) {
                        Text("\(model.settings.editor.label), same as the app").tag(CodeEditor?.none)
                        ForEach(CodeEditor.allCases) { Text($0.label).tag(Optional($0)) }
                    }.labelsHidden().fixedSize()
                }
                Field(title: "Client reply starts in") {
                    Picker("Client reply starts in", selection: Binding(get: { project.replyLanguage }, set: { language in
                        change { $0.replyLanguage = language }
                    })) { ForEach(ReplyLanguage.allCases) { Text($0.label).tag($0) } }.labelsHidden().fixedSize()
                }
            }
        }
    }

    private func blocked(_ project: Project) -> some View {
        SettingsSection(title: "Files that runs may not read", note: "Blocked where the AI's program allows it. A * stands for any name.") {
            if isEditingBlocked || project.blockedFiles.isEmpty {
                LinesEditor(lines: project.blockedFiles, addTitle: "Block", prompt: "config/live.json",
                            emptyNote: "Nothing is blocked. Runs may read every file in these folders.") { lines in change { $0.blockedFiles = lines } }
            } else {
                Text(project.blockedFiles.joined(separator: "   ")).font(.code).lineSpacing(5).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12).ledgerPanel()
            }
            if !project.blockedFiles.isEmpty {
                Button(isEditingBlocked ? "Close the list" : "Edit the list") { isEditingBlocked.toggle() }.buttonStyle(.small)
            }
            if isEditingBlocked && project.blockedFiles != Project.defaultBlockedFiles {
                Button("Put the usual list back") {
                    change { $0.blockedFiles = Project.defaultBlockedFiles + $0.blockedFiles.filter { !Project.defaultBlockedFiles.contains($0) } }
                }.buttonStyle(.textLink).font(.control)
            }
        }
    }

    private func commands(_ project: Project) -> some View {
        let suggested = (scan?.suggestedCommands ?? []).filter { !project.checkCommands.contains($0) }
        return SettingsSection(title: "Check commands", note: "The app runs these on a separate copy after a change, with your rights on this Mac. The AI never runs them.") {
            LinesEditor(lines: project.checkCommands, addTitle: "Add", prompt: "npm run test",
                        emptyNote: "None yet. Without them, a change isn't tested before you review it.") { lines in change { $0.checkCommands = lines } }
            if !suggested.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Found in the folders").font(.small).foregroundStyle(Theme.second)
                    ForEach(suggested.prefix(6), id: \.self) { command in
                        Button { change { $0.checkCommands.append(command) } } label: { Label(command, systemImage: "plus").font(.code) }
                            .buttonStyle(.textLink).accessibilityLabel("Add \(command)")
                    }
                }
            }
        }
    }

    private func ending(_ project: Project) -> some View {
        SettingsSection(title: "Archive or remove", note: "Neither one touches the folders.") {
            HStack(spacing: 8) {
                Button(project.archivedAt == nil ? "Archive project" : "Bring it back") {
                    model.perform {
                        try model.assistant.setArchived(project.archivedAt == nil, project.id)
                        if project.archivedAt == nil { model.screen = .settings }
                    }
                }.buttonStyle(.normal)
                Button("Remove project…") { isRemoving = true }.buttonStyle(.risk)
            }
            Text("Archiving hides it from the sidebar. You can bring it back from Settings. Removing deletes its saved requests, reports, chats and its own meeting recordings from this Mac. Your code folders stay as they are.")
                .font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
        }
        .confirmationDialog("Remove \(project.name)?", isPresented: $isRemoving) {
            Button("Remove Project", role: .destructive) {
                model.perform {
                    try await model.assistant.removeProject(project.id)
                    model.screen = .home
                }
            }
        } message: {
            Text("Its requests, reports, chats, skills and tests are deleted from this app for good, and so are the recordings of meetings that were only about it. The project's folders and files stay as they are.")
        }
    }

    // MARK: Reading and saving

    private func load() {
        project = try? model.store.project(projectID)
        folders = ((try? model.store.folders(of: projectID)) ?? []).map(\.url)
        isSetupWaiting = model.assistant.setupDraft(of: projectID) != nil
    }

    private func lookAtFolders() async {
        guard let list = try? model.store.folders(of: projectID), !list.isEmpty else { return }
        for folder in list where FolderFacts.exists(folder.url) {
            if let branch = await model.assistant.branch(of: folder) { branches[folder.url.path] = branch }
        }
        scan = try? await model.assistant.scan(projectID)
    }

    /// Changes one thing on the newest copy, so a guide saved in the meantime isn't undone.
    private func change(_ edit: (inout Project) -> Void) {
        do {
            guard var newest = try model.store.project(projectID) else { return }
            edit(&newest)
            try model.assistant.save(newest)
            project = newest
        } catch { model.problem = error.localizedDescription }
    }

    private func save(_ next: [URL]) {
        guard next != folders else { return }
        do {
            try model.assistant.setFolders(next, of: projectID)
            load()
        } catch { model.problem = error.localizedDescription }
    }
    private func chooseAgain(_ old: URL) {
        guard let new = FilePanels.folders(message: "Where is \(old.lastPathComponent) now?", several: false).first else { return }
        save(folders.map { $0 == old ? new : $0 })
    }
}
