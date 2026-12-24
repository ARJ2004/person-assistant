import AppKit
import AssistantCore
import SwiftUI

/// The sheet for a new project.
struct AddProjectView: View {
    @Environment(AppModel.self) private var model
    var body: some View {
        AddProjectForm(cancelTitle: "Cancel", cancel: { model.isAddingProject = false }) { id in
            model.isAddingProject = false
            model.screen = .project(id)
        }.background(Theme.window)
    }
}

/// Name, folders and words. After it's added: what was found in the folders, and the offer to set it up.
struct AddProjectForm: View {
    var step = ""
    let cancelTitle: String
    let cancel: () -> Void
    let done: (RowID) -> Void
    @Environment(AppModel.self) private var model
    @State private var name = ""
    @State private var words = ""
    @State private var folders: [URL] = []
    @State private var problem: String?
    @State private var added: Project?
    @State private var scan: ProjectScan?
    @State private var guessedName = ""
    @State private var isStarting = false
    @FocusState private var isNaming: Bool

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    if !step.isEmpty { StepHead(step: step) }
                    if let added { AddedProject(project: added, scan: scan, folders: folders) { problem = $0 } } else { form }
                }.padding(.horizontal, 40).padding(.vertical, 26).frame(maxWidth: .infinity, alignment: .leading)
            }
            // Beside the button that caused it, because the page above can be scrolled away from it.
            if let problem { ProblemNote(text: problem).padding(.horizontal, 40).padding(.bottom, 12).frame(maxWidth: .infinity, alignment: .leading) }
            StartFoot(note: added == nil ? "Nothing in these folders is changed" : "Setup reads the code and uses your plan. Nothing in the folders is changed.") {
                if let added {
                    Button("Not now") { done(added.id) }.buttonStyle(.normal).keyboardShortcut(.cancelAction)
                    Button(isStarting ? "Starting…" : "Set it up") { setUp(added) }.buttonStyle(.main).keyboardShortcut(.defaultAction).disabled(isStarting)
                } else {
                    Button(cancelTitle, action: cancel).buttonStyle(.normal).keyboardShortcut(.cancelAction)
                    Button("Add project", action: add).buttonStyle(.main).keyboardShortcut(.defaultAction)
                        .disabled(folders.isEmpty || name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }

    @ViewBuilder private var form: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("Add a project").font(.startTitle).accessibilityAddTraits(.isHeader)
            Text("A project is a name and the folders its code is in. Its history is kept apart from every other project.")
                .font(.system(size: 15)).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
        }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Folders").font(.controlStrong)
                Spacer()
                if !folders.isEmpty { Button { choose() } label: { Label("Add another folder", systemImage: "plus") }.buttonStyle(.small) }
            }
            Group {
                if folders.isEmpty { emptyFolders } else {
                    FolderList(folders: folders, remove: { folder in folders.removeAll { $0 == folder } }, makeFirst: { folder in
                        folders = [folder] + folders.filter { $0 != folder }
                    })
                }
            }.modifier(FolderDrop(add: take))
        }
        Field(title: "Name") { TextField("Name", text: $name, prompt: Text.prompt("For example: Orders Portal")).fieldLook().focused($isNaming) }.frame(maxWidth: 380)
        Field(title: "Words clients use for it", note: "Optional. The app suggests this project when a message has these words. Separate them with commas.") {
            TextField("Words clients use for it", text: $words, prompt: Text.prompt("For example: orders, purchase order, delivery")).fieldLook()
        }.frame(maxWidth: 560)
    }

    private var emptyFolders: some View {
        VStack(spacing: 10) {
            Image(systemName: "folder.badge.plus").font(.system(size: 24)).foregroundStyle(Theme.second).accessibilityHidden(true)
            Button("Choose folders", action: choose).buttonStyle(.normal)
            Text("or drop them here").font(.control).foregroundStyle(Theme.second)
        }
        .frame(maxWidth: .infinity).padding(.vertical, 24).background(Theme.panel, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.control, style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
    }

    private func choose() { take(FilePanels.folders(message: "Choose the folders that hold this project's code")) }
    private func take(_ urls: [URL]) {
        folders += urls.filter { url in !folders.contains { $0.path == url.path } }
        problem = nil
        if name.isEmpty || name == guessedName, let first = folders.first {
            guessedName = ProjectName.guess(from: first.lastPathComponent)
            name = guessedName
        }
        if !folders.isEmpty { isNaming = true }
    }

    private func add() {
        do {
            let id = try model.assistant.addProject(name: name, folders: folders, words: words)
            guard let project = try model.store.project(id) else { return }
            problem = nil
            added = project
            Task {
                do { scan = try await model.assistant.scan(id) } catch { problem = "The folders couldn't be looked through. \(error.localizedDescription)" }
            }
        } catch { problem = error.localizedDescription }
    }
    private func setUp(_ project: Project) {
        isStarting = true
        Task {
            defer { isStarting = false }
            do {
                try await model.assistant.startSetup(project)
                done(project.id)
            } catch { problem = error.localizedDescription }
        }
    }
}

enum ProjectName {
    /// "orders-portal-api" becomes "Orders Portal Api", a start for the user to correct.
    static func guess(from folder: String) -> String {
        folder.split { "-_. ".contains($0) }.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
    }
}

/// What was found in a new project, before the user decides about setup.
struct AddedProject: View {
    let project: Project
    let scan: ProjectScan?
    let folders: [URL]
    /// An alert can't open over a sheet, so a problem is handed to whoever shows this.
    var report: (String?) -> Void = { _ in }
    @Environment(AppModel.self) private var model
    @State private var blocked = Project.defaultBlockedFiles

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text("\(project.name) is added").font(.startTitle).accessibilityAddTraits(.isHeader)
            if let scan {
                Text(found(scan)).font(.system(size: 15)).foregroundStyle(Theme.second)
            } else {
                HStack(spacing: 8) { ProgressView().controlSize(.small); Text("Looking through the folders, on this Mac only") }
                    .font(.system(size: 15)).foregroundStyle(Theme.second)
            }
        }
        if let scan {
            let open = scan.secretFiles.filter { !BlockedFiles.cover($0, by: blocked) }, closed = scan.secretFiles.filter { !open.contains($0) }
            if !open.isEmpty { SecretFilesNote(files: open, folders: folders) { block(open) } }
            if !closed.isEmpty { SecretFilesNote(files: closed, folders: folders) }
        }
        VStack(alignment: .leading, spacing: 6) {
            Text("Set it up for better reports?").font(.section)
            Text("The AI reads the code once, asks you a few things the code can't show, and drafts a short guide that you correct before it's saved. Every later request in this project uses the guide. You can also do this later, in the project's settings.")
                .font(.reading).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
        }.padding(16).frame(maxWidth: .infinity, alignment: .leading).ledgerPanel()
    }
    private func block(_ files: [String]) {
        do {
            guard var newest = try model.store.project(project.id) else { return }
            newest.blockedFiles += files
            try model.assistant.save(newest)
            blocked = newest.blockedFiles
            report(nil)
        } catch { report(error.localizedDescription) }
    }
    private func found(_ scan: ProjectScan) -> String {
        let files = "\(scan.fileCount.formatted()) file\(scan.fileCount == 1 ? "" : "s")"
        return scan.languages.isEmpty ? "It has \(files)." : "It has \(files), mostly \(scan.languages.prefix(3).formatted(.list(type: .and)))."
    }
}
