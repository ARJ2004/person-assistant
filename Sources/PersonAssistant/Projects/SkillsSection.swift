import AssistantCore
import SwiftUI

extension Stage {
    /// Where a skill can be used, in plain words.
    static let forSkills: [Stage] = [.gather, .brief, .investigate, .check, .change, .chat]
    var skillLabel: String {
        switch self {
        case .gather: "Finding the code"
        case .brief: "Writing the brief"
        case .investigate: "Investigating"
        case .check: "Checking the claims"
        case .change: "Making a change"
        case .chat: "Chat"
        default: rawValue
        }
    }
}

/// Short working methods the AI follows in some steps. Each can be switched off, changed or deleted (SET-4).
struct SkillsSection: View {
    let project: Project
    @Environment(AppModel.self) private var model
    @State private var skills: [ProjectSkill] = []
    @State private var editing: ProjectSkill?

    var body: some View {
        SettingsSection(title: "Skills", note: "Short working methods the AI follows in the steps you choose.") {
            if skills.isEmpty { Text("None yet.").font(.control).foregroundStyle(Theme.second) } else {
                VStack(spacing: 0) {
                    ForEach(Array(skills.enumerated()), id: \.element.id) { index, skill in
                        if index > 0 { Rule() }
                        row(skill)
                    }
                }.ledgerPanel()
            }
            Button { editing = ProjectSkill(projectID: project.id, name: "", stages: [.investigate], body: "") } label: {
                Label("Add a skill", systemImage: "plus")
            }.buttonStyle(.small)
        }
        .onChange(of: model.revision, initial: true) { skills = (try? model.store.skills(of: project.id)) ?? [] }
        .sheet(item: $editing) { skill in SkillEditor(skill: skill, isNew: !skills.contains { $0.id == skill.id }) }
    }

    private func row(_ skill: ProjectSkill) -> some View {
        HStack(alignment: .center, spacing: 12) {
            Toggle("Use \(skill.name)", isOn: Binding(get: { skill.isOn }, set: { isOn in
                var next = skill
                next.isOn = isOn
                model.perform { [next] in try model.assistant.save(next) }
            })).toggleStyle(.switch).controlSize(.small).labelsHidden()
            VStack(alignment: .leading, spacing: 1) {
                Text(skill.name).font(.readingStrong)
                Text(skill.stages.map(\.skillLabel).joined(separator: ", ")).font(.control).foregroundStyle(Theme.second)
            }.fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Button("Edit") { editing = skill }.buttonStyle(.small).accessibilityLabel("Edit \(skill.name)")
        }.padding(.horizontal, 14).padding(.vertical, 9)
    }
}

private struct SkillEditor: View {
    @State var skill: ProjectSkill
    let isNew: Bool
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var problem: String?
    @State private var isDeleting = false

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                Text(isNew ? "Add a skill" : "Edit the skill").font(.screenTitle).accessibilityAddTraits(.isHeader)
                Field(title: "Name") { TextField("Name", text: $skill.name, prompt: Text.prompt("For example: Prepare a data change")).fieldLook() }
                VStack(alignment: .leading, spacing: 6) {
                    Text("Used while").font(.controlStrong)
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 160), alignment: .leading)], alignment: .leading, spacing: 6) {
                        ForEach(Stage.forSkills, id: \.self) { stage in
                            Toggle(stage.skillLabel, isOn: Binding(get: { skill.stages.contains(stage) }, set: { isOn in
                                skill.stages = Stage.forSkills.filter { $0 == stage ? isOn : skill.stages.contains($0) }
                            })).toggleStyle(.checkbox).font(.control)
                        }
                    }
                }
                Field(title: "What to do", note: "Write it as instructions. Keep it short: it's added to every run of those steps.") {
                    TextEditor(text: $skill.body).font(.reading).scrollContentBackground(.hidden).padding(8).frame(minHeight: 160)
                        .background(Theme.panel).clipShape(RoundedRectangle(cornerRadius: 6))
                        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.control, lineWidth: 1))
                }
                if let problem { ProblemNote(text: problem) }
            }.padding(24)
            Rule()
            HStack(spacing: 8) {
                if !isNew { Button("Delete…") { isDeleting = true }.buttonStyle(.risk) }
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.normal).keyboardShortcut(.cancelAction)
                Button("Save", action: save).buttonStyle(.main).keyboardShortcut(.return).disabled(isIncomplete)
            }.padding(.horizontal, 24).padding(.vertical, 14)
        }
        .frame(width: 560).background(Theme.window).foregroundStyle(Theme.ink)
        .confirmationDialog("Delete \(skill.name)?", isPresented: $isDeleting) {
            Button("Delete Skill", role: .destructive) { finish { try model.assistant.deleteSkill(skill.id) } }
        } message: { Text("Later runs in this project won't use it. Reports already written stay as they are.") }
    }
    private var isIncomplete: Bool {
        skill.name.trimmingCharacters(in: .whitespaces).isEmpty || skill.stages.isEmpty
            || skill.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
    private func save() { finish { try model.assistant.save(skill) } }
    private func finish(_ action: () throws -> Void) {
        do { try action(); dismiss() } catch { problem = error.localizedDescription }
    }
}
