import AppKit
import AssistantCore
import SwiftUI

/// Project setup: the AI reads the code, asks what the code can't show, and drafts a guide the user corrects (SET-1 to SET-3, SET-9).
struct ProjectSetupSection: View {
    let project: Project
    @Environment(AppModel.self) private var model
    @State private var draft: SetupDraft?
    @State private var guideFile: URL?
    @State private var guide = ""
    @State private var isRunning = false
    private var isEditing: Bool { WorkDrafts.shared.guides[project.id]?.isByHand == true }

    var body: some View {
        SettingsSection(title: "Project guide", note: "A short text about this project. Every request in it uses the guide.") {
            if isRunning { running } else if let draft {
                if !draft.isFinal && !draft.questions.isEmpty && draft.answers.isEmpty {
                    SetupQuestions(project: project, questions: draft.questions)
                } else {
                    GuideReview(project: project, draft: .init(guide: draft.guide, commands: draft.commands, words: draft.words), current: guideFile)
                }
            } else if isEditing {
                GuideReview(project: project, draft: .init(guide: guide), current: guideFile, cancel: { WorkDrafts.shared.guides[project.id] = nil })
            } else { saved }
        }
        .onChange(of: model.revision, initial: true, load)
    }

    private var running: some View {
        HStack(spacing: 12) {
            ProgressView().controlSize(.small)
            VStack(alignment: .leading, spacing: 2) {
                Text("Setup is running").font(.readingStrong)
                Text(model.activity(of: project.id)?.activity ?? "Getting started").font(.control).foregroundStyle(Theme.second)
            }
            Spacer()
            // A project's own runs are stopped the same way as a chat's.
            Button { model.perform { try await model.assistant.stopSetup(project.id) } } label: { Label("Stop", systemImage: "stop") }.buttonStyle(.small)
        }.padding(14).ledgerPanel()
    }

    @ViewBuilder private var saved: some View {
        if let guideFile {
            VStack(alignment: .leading, spacing: 8) {
                Label(place(guideFile), systemImage: "doc.text").font(.reading)
                Text(guide).font(.code).foregroundStyle(Theme.second).lineLimit(8).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading).padding(12).ledgerPanel()
            }
        } else {
            Text("There's no guide yet. Setup reads the code once, asks you up to six questions, and drafts one for you to correct.")
                .font(.reading).fixedSize(horizontal: false, vertical: true)
        }
        HStack(spacing: 8) {
            Button(guideFile == nil ? "Run setup" : "Run setup again", action: start).buttonStyle(.normal)
            Button(guideFile == nil ? "Write it myself" : "Edit the guide") {
                WorkDrafts.shared.guides[project.id] = GuideTyping(isByHand: true)
            }.buttonStyle(.normal)
            if let guideFile { Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([guideFile]) }.buttonStyle(.quiet) }
        }
        Text("Setup uses your plan. It changes nothing in the folders until you save the guide.").font(.control).foregroundStyle(Theme.second)
    }

    private func place(_ file: URL) -> String {
        file.path.hasPrefix(model.assistant.paths.root.path) ? "Kept on this Mac, outside the repository"
            : (file.path as NSString).abbreviatingWithTildeInPath
    }
    private func load() {
        draft = model.assistant.setupDraft(of: project.id)
        guideFile = model.assistant.guideFile(of: project)
        guide = model.assistant.guideText(of: project)
        isRunning = (try? model.store.openRun(of: project.id))?.stage == .setup
    }
    private func start() { model.perform { try await model.assistant.startSetup(project) } }
}

/// The questions setup has about things the code can't show. Each can be skipped.
private struct SetupQuestions: View {
    let project: Project
    let questions: [QuestionDraft]
    @Environment(AppModel.self) private var model
    @State private var isSending = false

    /// Kept outside, so looking something up in another screen loses no answer.
    private var typing: SetupTyping {
        get {
            let texts = questions.map(\.text)
            guard let kept = WorkDrafts.shared.setups[project.id], kept.questions == texts else { return SetupTyping(questions: texts) }
            return kept
        }
        nonmutating set { WorkDrafts.shared.setups[project.id] = newValue }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(spacing: 10) {
                WaitingTag(title: Counted.of(questions.count, "question"))
                Text("About things the code can't show. Leave out the ones you don't know.").font(.control).foregroundStyle(Theme.second)
            }
            ForEach(Array(questions.enumerated()), id: \.offset) { index, question in ask(index, question) }
            Button(isSending ? "Sending…" : "Send the answers", action: send).buttonStyle(.main).disabled(isSending).keyboardShortcut(.return)
        }.padding(18).ledgerPanel()
    }

    private func ask(_ index: Int, _ question: QuestionDraft) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(index + 1). \(question.text)").font(.readingStrong).fixedSize(horizontal: false, vertical: true)
            if !question.depends.isEmpty {
                Text(question.depends).font(.control).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            }
            Picker(question.text, selection: Binding(get: { typing.answers[index] ?? "" }, set: { typing.answers[index] = $0 })) {
                ForEach(choices(question), id: \.self) { Text($0 == question.suggestion ? "\($0) (suggested)" : $0).tag($0) }
                Text("Something else").tag(Self.other)
                Text("Skip this one").tag("")
            }.pickerStyle(.radioGroup).labelsHidden()
            if typing.answers[index] == Self.other {
                TextField("Your answer", text: Binding(get: { typing.typed[index] ?? "" }, set: { typing.typed[index] = $0 }),
                          prompt: Text.prompt("Your answer"), axis: .vertical)
                    .fieldLook().lineLimit(1...4).frame(maxWidth: 520).accessibilityLabel("Your answer to question \(index + 1)")
            }
        }
    }
    private static let other = "\u{1}other"
    private func choices(_ question: QuestionDraft) -> [String] {
        var seen: Set<String> = []
        return (question.choices + [question.suggestion]).filter { !$0.isEmpty && seen.insert($0).inserted }
    }
    private func send() {
        let list = questions.indices.map { index -> String in
            let answer = typing.answers[index] == Self.other ? typing.typed[index] ?? "" : typing.answers[index] ?? ""
            return answer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "Skip" : answer
        }
        isSending = true
        model.perform {
            defer { isSending = false }
            try await model.assistant.answerSetup(project, answers: list)
            WorkDrafts.shared.setups[project.id] = nil
        }
    }
}

/// The guide as it will be saved. Nothing is written before the user has read it and pressed Save.
private struct GuideReview: View {
    struct Draft: Equatable {
        var guide: String
        var commands: [ChangeOutput.Command] = []
        var words: [String] = []
    }
    let project: Project
    let draft: Draft
    let current: URL?
    /// Set when the saved guide is opened for editing by hand. Then there are no commands or words to settle.
    var cancel: (() -> Void)?
    @Environment(AppModel.self) private var model
    @State private var typing = GuideTyping()
    @State private var problem: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if cancel == nil {
                WaitingTag(title: "Please check", symbol: "book")
                Text("Correct anything that's wrong. Short and true beats complete.").font(.reading)
            }
            TextEditor(text: $typing.text).font(.code).scrollContentBackground(.hidden).padding(8).frame(height: 340)
                .background(Theme.panel).clipShape(RoundedRectangle(cornerRadius: 6))
                .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.control, lineWidth: 1)).accessibilityLabel("Guide")
            if !commands.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Check commands to allow").font(.controlStrong)
                    ForEach(commands, id: \.command) { command in
                        Toggle(isOn: Binding(get: { typing.chosen.contains(command.command) }, set: { isOn in
                            if isOn { typing.chosen.insert(command.command) } else { typing.chosen.remove(command.command) }
                        })) {
                            VStack(alignment: .leading, spacing: 1) {
                                Text(command.command).font(.code)
                                if !command.why.isEmpty { Text(command.why).font(.small).foregroundStyle(Theme.second) }
                            }.fixedSize(horizontal: false, vertical: true)
                        }.toggleStyle(.checkbox)
                    }
                    Text("The app runs the ticked ones on a separate copy after a change.").font(.small).foregroundStyle(Theme.second)
                }
            }
            if cancel == nil { Field(title: "Words clients use for it") { TextField("Words clients use for it", text: $typing.words, prompt: Text.prompt("orders, delivery")).fieldLook() }.frame(maxWidth: 520) }
            Picker("Where to keep it", selection: $typing.inRepository) {
                Text("Only on this Mac").tag(false)
                Text("In the repository, as \(repositoryFile)").tag(true)
            }.pickerStyle(.radioGroup).font(.reading)
            if typing.inRepository {
                Text(replaces ? "This replaces what's in \(repositoryFile) now. Git shows the difference." : "This makes a new file. It isn't committed for you.")
                    .font(.control).foregroundStyle(Theme.second)
            }
            if let problem { ProblemNote(text: problem) }
            HStack(spacing: 8) {
                Button("Save the guide", action: save).buttonStyle(.main).keyboardShortcut("s")
                    .disabled(typing.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if let cancel { Button("Cancel", action: cancel).buttonStyle(.normal) }
            }
        }
        .padding(18).ledgerPanel()
        .onChange(of: draft, initial: true, fill)
        .onChange(of: typing) { WorkDrafts.shared.guides[project.id] = typing }
    }

    /// What setup found, and what the user already had. Only what they had is ticked by itself.
    private var commands: [ChangeOutput.Command] {
        guard cancel == nil else { return [] }
        let known = Set(draft.commands.map(\.command))
        return draft.commands + project.checkCommands.filter { !known.contains($0) }.map { .init(command: $0, why: "Allowed before") }
    }
    private var isInRepository: Bool { current.map { !$0.path.hasPrefix(model.assistant.paths.root.path) } ?? false }
    private var repositoryFile: String { isInRepository ? current?.lastPathComponent ?? "AGENTS.md" : "AGENTS.md" }
    private var replaces: Bool { isInRepository }

    private func fill() {
        let isByHand = cancel != nil
        if let kept = WorkDrafts.shared.guides[project.id], kept.isByHand == isByHand, kept.base == draft.guide, !kept.text.isEmpty {
            typing = kept
            return
        }
        typing = GuideTyping(base: draft.guide, text: draft.guide, words: draft.words.isEmpty ? project.words : draft.words.joined(separator: ", "),
                             chosen: Set(project.checkCommands), inRepository: isInRepository, isByHand: isByHand)
    }
    private func save() {
        let list = cancel == nil ? commands.map(\.command).filter(typing.chosen.contains) : project.checkCommands
        do {
            try model.assistant.saveGuide(typing.text, for: project, inRepository: typing.inRepository, commands: list,
                                          words: (cancel == nil ? typing.words : project.words).components(separatedBy: ","))
            WorkDrafts.shared.guides[project.id] = nil
            cancel?()
        } catch { problem = error.localizedDescription }
    }
}
