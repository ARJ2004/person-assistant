import AssistantCore
import SwiftUI

/// Past requests with known answers, run with and without the guide, to see whether the guide helps (SET-6, SET-7).
struct ScoresSection: View {
    let project: Project
    @Environment(AppModel.self) private var model
    @State private var tests: [Test] = []
    @State private var openRuns = 0
    @State private var isAdding = false
    @State private var isAsking = false

    struct Test: Identifiable {
        let test: ScoreCase
        let without: ScoreResult?
        let with: ScoreResult?
        var id: RowID { test.id }
    }

    var body: some View {
        SettingsSection(title: "Tests from past requests", note: "Shows whether the guide and skills make reports better in this project.") {
            if tests.isEmpty {
                Text("Pick a finished request and name the files, tables or screens it really affected. The app then investigates it again, once without the guide and once with it, and counts how many of those parts each report found.")
                    .font(.reading).fixedSize(horizontal: false, vertical: true)
            } else {
                if let verdict = ScoreVerdict(tests.compactMap { row in row.pair.map { ($0.found.count, $1.found.count, row.test.expected.count) } }) {
                    Text(verdict.words).font(.readingStrong).fixedSize(horizontal: false, vertical: true)
                }
                VStack(spacing: 0) {
                    ForEach(Array(tests.enumerated()), id: \.element.id) { index, row in
                        if index > 0 { Rule() }
                        ScoreRow(row: row) { model.perform { try model.assistant.deleteScoreCase(row.id) } }
                    }
                }.ledgerPanel()
            }
            HStack(spacing: 8) {
                if !tests.isEmpty { Button(openRuns > 0 ? "Running…" : "Run the tests") { isAsking = true }.buttonStyle(.normal).disabled(openRuns > 0) }
                Button { isAdding = true } label: { Label("Add a past request", systemImage: "plus") }.buttonStyle(.small)
                if openRuns > 0 { Text(Counted.of(openRuns, "run") + " left").font(.control).foregroundStyle(Theme.second) }
            }
        }
        .onChange(of: model.revision, initial: true, load)
        .sheet(isPresented: $isAdding) { AddScoreCase(project: project) }
        .confirmationDialog("Run \(Counted.of(tests.count * 2, "investigation"))?", isPresented: $isAsking) {
            Button("Run the Tests") { model.perform { try await model.assistant.runScores(project) } }
        } message: { Text("Each one uses your plan like a real request. They run after everything else that's waiting.") }
    }

    private func load() {
        tests = ((try? model.store.scoreCases(of: project.id)) ?? []).map { test in
            let results = (try? model.store.scoreResults(of: test.id)) ?? []
            return Test(test: test, without: results.first { $0.setup == .none }, with: results.first { $0.setup == .full })
        }
        openRuns = tests.isEmpty ? 0 : ((try? model.store.runs(of: project.id)) ?? []).filter { $0.stage == .score && $0.state.isOpen }.count
    }
}

extension ScoresSection.Test {
    var pair: (ScoreResult, ScoreResult)? {
        guard let without, let with else { return nil }
        return (without, with)
    }
}

/// The comparison in one sentence.
struct ScoreVerdict: Equatable {
    let words: String
    /// Each pair is (found without, found with, expected). Nil when nothing has been compared yet.
    init?(_ results: [(without: Int, with: Int, expected: Int)]) {
        guard !results.isEmpty else { return nil }
        let without = results.reduce(0) { $0 + $1.without }, with = results.reduce(0) { $0 + $1.with }
        let expected = results.reduce(0) { $0 + $1.expected }
        let counts = "\(with) of \(expected) parts found with the guide, \(without) without it."
        if with > without { words = "The guide helps: \(counts)" } else if with < without {
            words = "The guide makes it worse: \(counts) Correct it, or take it out."
        } else { words = "The guide makes no difference: \(counts)" }
    }
}

private struct ScoreRow: View {
    let row: ScoresSection.Test
    let delete: () -> Void
    @State private var isDeleting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(row.test.title.isEmpty ? row.test.message.firstWords : row.test.title).font(.readingStrong).lineLimit(2)
                Spacer(minLength: 8)
                IconButton(title: "Delete this test", symbol: "trash") { isDeleting = true }
            }
            result("Without the guide", row.without)
            result("With the guide and skills", row.with)
            if row.with == nil && row.without == nil {
                Text("Has to name: \(row.test.expected.joined(separator: ", "))").font(.control).foregroundStyle(Theme.second)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.leading, 14).padding(.trailing, 8).padding(.vertical, 9)
        .confirmationDialog("Delete this test?", isPresented: $isDeleting) {
            Button("Delete Test", role: .destructive, action: delete)
        } message: { Text("Its results go too. The past request it was made from stays.") }
    }

    @ViewBuilder private func result(_ title: String, _ result: ScoreResult?) -> some View {
        if let result {
            let missed = row.test.expected.filter { !result.found.contains($0) }
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(title).font(.control).foregroundStyle(Theme.second).frame(width: 160, alignment: .leading)
                Text("\(result.found.count) of \(row.test.expected.count) found").font(.controlStrong).monospacedDigit()
                if !missed.isEmpty {
                    Text("Missed: \(missed.joined(separator: ", "))").font(.control).foregroundStyle(Theme.second)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

private struct AddScoreCase: View {
    let project: Project
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var requests: [Request] = []
    @State private var chosen: RowID?
    @State private var parts = ""
    @State private var problem: String?

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 16) {
                Text("Add a past request").font(.screenTitle).accessibilityAddTraits(.isHeader)
                if requests.isEmpty {
                    Text("\(project.name) has no finished requests yet. Come back when one is done.").font(.reading)
                } else {
                    Field(title: "Request") {
                        Picker("Request", selection: $chosen) {
                            Text("Choose one").tag(RowID?.none)
                            ForEach(requests) { Text(model.store.name(of: $0)).tag(Optional($0.id)) }
                        }.labelsHidden()
                    }
                    Field(title: "What it really affected", note: "One on each line: a file, a table or a screen, written the way a report would name it.") {
                        TextEditor(text: $parts).font(.code).scrollContentBackground(.hidden).padding(8).frame(height: 130)
                            .background(Theme.panel).clipShape(RoundedRectangle(cornerRadius: 6))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Theme.control, lineWidth: 1))
                    }
                }
                if let problem { ProblemNote(text: problem) }
            }.padding(24).frame(maxWidth: .infinity, alignment: .leading)
            Rule()
            HStack(spacing: 8) {
                Spacer()
                Button("Cancel") { dismiss() }.buttonStyle(.normal).keyboardShortcut(.cancelAction)
                Button("Add the test", action: add).buttonStyle(.main).keyboardShortcut(.return).disabled(chosen == nil || lines.isEmpty)
            }.padding(.horizontal, 24).padding(.vertical, 14)
        }
        .frame(width: 540).background(Theme.window).foregroundStyle(Theme.ink)
        .onAppear { requests = (try? model.store.requests(in: project.id, states: [.done, .approved, .changeReady, .declined], limit: 200)) ?? [] }
    }
    private var lines: [String] {
        parts.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }
    private func add() {
        guard let chosen else { return }
        do {
            try model.assistant.addScoreCase(from: chosen, expected: lines)
            dismiss()
        } catch { problem = error.localizedDescription }
    }
}
