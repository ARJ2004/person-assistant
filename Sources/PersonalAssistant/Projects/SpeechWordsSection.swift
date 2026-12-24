import AssistantCore
import SwiftUI

/// Names and words people say in a project's calls: typed or pasted, or picked from what the app found.
struct SpeechWordsEditor: View {
    @Environment(AppModel.self) private var model
    let project: Project
    @State private var new = ""
    @State private var suggested: [String] = []
    @State private var showsAll = false
    private static let fewWords = 40

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if project.speechWords.isEmpty {
                Text("None yet. People, products, codes and short forms help most, such as \"GRN\" or \"SKU\".").font(.control).foregroundStyle(Theme.second)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                WrappingRow(spacing: 6, lineSpacing: 6) {
                    ForEach(showsAll ? project.speechWords : Array(project.speechWords.prefix(Self.fewWords)), id: \.self) { word in chip(word) }
                }
                if project.speechWords.count > Self.fewWords {
                    Button(showsAll ? "Show fewer" : "Show all \(project.speechWords.count)") { showsAll.toggle() }.buttonStyle(.textLink).font(.control)
                }
            }
            HStack(alignment: .top, spacing: 8) {
                PromptField("Add names and words", prompt: "Type or paste words, with commas or lines between them", text: $new, axis: .vertical)
                    .lineLimit(1...6).fieldLook().onSubmit(add)
                Button("Add", action: add).buttonStyle(.small).disabled(SpeechWords.parse(new).isEmpty).padding(.top, 2)
            }.frame(maxWidth: 560)
            if !suggested.isEmpty {
                VStack(alignment: .leading, spacing: 7) {
                    Text("Found in the guide, the glossary, your corrections and the names of speakers. Pick the ones people say.").font(.small).foregroundStyle(Theme.second)
                        .fixedSize(horizontal: false, vertical: true)
                    WrappingRow(spacing: 6, lineSpacing: 6) {
                        ForEach(suggested, id: \.self) { word in
                            Button { save(project.speechWords + [word]) } label: { Label { Text(verbatim: word) } icon: { Image(systemName: "plus").font(.system(size: 10)) } }
                                .buttonStyle(.small).accessibilityLabel(Text(verbatim: "Add \(word)"))
                        }
                    }
                }
            }
        }
        .task(id: project.speechWords) {
            let assistant = model.assistant, id = project.id
            // Reads every meeting of the project, so it's done away from the main thread.
            let found = await Task.detached(priority: .utility) { (try? assistant.suggestedSpeechWords(for: id)) ?? [] }.value
            if !Task.isCancelled { suggested = found }
        }
    }

    private func chip(_ word: String) -> some View {
        HStack(spacing: 2) {
            Text(verbatim: word).font(.control).foregroundStyle(Theme.ink).textSelection(.enabled)
            Button { save(project.speechWords.filter { $0 != word }) } label: {
                Image(systemName: "xmark").font(.system(size: 9, weight: .medium)).foregroundStyle(Theme.second).frame(width: 20, height: 24).contentShape(Rectangle())
            }.buttonStyle(.plain).help("Remove").accessibilityLabel(Text(verbatim: "Remove \(word)"))
        }
        .padding(.leading, 9).padding(.trailing, 2).frame(minHeight: 26).background(Theme.panel, in: RoundedRectangle(cornerRadius: 5))
        .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.line, lineWidth: 1))
    }

    private func add() {
        let words = SpeechWords.parse(new)
        guard !words.isEmpty else { return }
        if project.speechWords.count + words.count > SpeechWords.most { model.problem = "Only the first \(SpeechWords.most) words are kept. More of them don't help." }
        save(project.speechWords + words)
        new = ""
    }
    private func save(_ words: [String]) { model.perform { try model.assistant.setSpeechWords(words, of: project.id) } }
}

struct SpeechWordsSection: View {
    let project: Project
    var body: some View {
        SettingsSection(title: "Names and words people say in calls",
                        note: "They help the app hear this project's meetings and voice notes right. The first ones count most.") {
            SpeechWordsEditor(project: project)
        }
    }
}

/// The same words, from a meeting.
struct SpeechWordsSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    let project: Project

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text(verbatim: "Names and words people say in \(project.name)'s calls").font(.section).accessibilityAddTraits(.isHeader)
                Text("They're used from the next meeting on. To use them for this one, correct it again or turn it into text again from its menu.")
                    .font(.control).lineSpacing(2).foregroundStyle(Theme.second).fixedSize(horizontal: false, vertical: true)
            }
            ScrollView { SpeechWordsEditor(project: model.project(project.id) ?? project).frame(maxWidth: .infinity, alignment: .leading) }
                .frame(minHeight: 180, idealHeight: 330, maxHeight: 420)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(.main).keyboardShortcut(.cancelAction)
            }
        }
        .foregroundStyle(Theme.ink).padding(22).frame(width: 580).background(Theme.window)
    }
}
