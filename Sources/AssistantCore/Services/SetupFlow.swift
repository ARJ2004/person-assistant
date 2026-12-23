import Foundation

/// What the app can see about a project by itself, without the AI.
public struct ProjectScan: Codable, Sendable, Hashable {
    public var languages: [String]
    public var fileCount: Int
    public var suggestedCommands: [String]
    /// Files that seem to hold live passwords or keys. Only their names are kept, never the values.
    public var secretFiles: [String]
}

public struct SetupDraft: Codable, Sendable, Hashable {
    public var guide: String
    public var questions: [QuestionDraft]
    public var answers: [String]
    public var commands: [ChangeOutput.Command]
    public var words: [String]
    public var isFinal: Bool
}

/// Fits the app to a project: a guide, a few skills, a map of the code and checks to run (SET-1 to SET-5, SET-8).
struct SetupFlow: Sendable {
    let store: Store
    let paths: AppPaths
    let flow: RequestFlow
    var knowledge: ProjectKnowledge { ProjectKnowledge(store: store, paths: paths) }

    func scan(_ project: Project) throws -> ProjectScan {
        let folders = try flow.workingFolders(project).map { URL(fileURLWithPath: $0, isDirectory: true) }
        return ProjectScanner.scan(folders, map: knowledge.codeMap(of: project.id))
    }

    func start(_ project: Project) throws {
        let found = try scan(project)
        // Answers from an earlier setup don't belong to this one's questions.
        if var old = draft(of: project.id) {
            old.answers = []
            try store.saveSetting(Self.key(project.id), old)
        }
        try enqueue(project, prompt: Prompts.join([
            """
            # Task
            Write a short guide for this project, for an AI that will investigate change requests in it. Read the code first. Put in \
            only what isn't obvious from file names: where the main parts are, how data flows, which tables matter most, what must \
            never be changed directly, rules hidden in triggers or jobs, and words the business uses that differ from the code. Keep \
            it under 60 lines. Every line must be true and useful. Leave out advice that fits any project.

            Then list at most six questions for the developer about things the code can't show: sensitive areas, who approves what, \
            what must never change without asking, and what the client calls things. Suggest an answer for each.

            Under check_commands, list the commands that test and build this project, as they're set up in it. Under words, list names \
            a client might use for this project.
            """,
            Prompts.section("What the app found", Prompts.bullets([
                "Languages: \(found.languages.joined(separator: ", "))", "Files: \(found.fileCount)",
                "Commands that may work: \(found.suggestedCommands.joined(separator: ", "))"])),
            try knowledge.guide(of: project).flatMap { Prompts.section("The guide so far", $0) },
            try knowledge.map(of: project)
        ]))
    }

    /// Sends the developer's answers and asks for the finished guide.
    func answer(_ project: Project, _ answers: [String]) throws {
        guard var draft = self.draft(of: project.id), answers.count == draft.questions.count else {
            throw AssistantError("Answer every question first, or leave one as \"Skip\".")
        }
        draft.answers = answers
        try store.saveSetting(Self.key(project.id), draft)
        let lines = zip(draft.questions, answers).map { "\($0.text) Answer: \($1)" }
        try enqueue(project, prompt: Prompts.join([
            """
            # Task
            Finish this project guide with the developer's answers. Check them against the code where you can. Keep it under 60 lines, and \
            leave out answers that say skip. Return the whole guide, no questions, and the same check_commands and words, corrected if needed.
            """,
            Prompts.section("The guide so far", draft.guide), Prompts.section("The developer's answers", Prompts.bullets(lines)),
            Prompts.section("Check commands so far", Prompts.bullets(draft.commands.map(\.command))),
            Prompts.section("Words so far", draft.words.joined(separator: ", "))
        ]))
    }

    private func enqueue(_ project: Project, prompt: String) throws {
        try store.write {
            guard try !store.runs(of: project.id).contains(where: { $0.stage == .setup && $0.state.isOpen }) else { throw AssistantError("Setup is already running for \(project.name).") }
            let folders = try flow.workingFolders(project)
            try store.close(dedupeKey: "setup:\(project.id)")
            try store.insert(Run(
                id: newID(), projectID: project.id, engine: flow.engine(for: project), stage: .setup, attempt: 1, state: .queued,
                priority: 0, spec: RunSpec(access: .readProject, conversation: .oneOff, workingFolder: folders[0],
                                           extraFolders: Array(folders.dropFirst()), prompt: prompt, rules: Prompts.rules,
                                           schema: Schemas.setup, maxTurns: 120, timeout: 1800, blockedFiles: project.blockedFiles),
                queuedAt: Date()))
        }
    }

    static func key(_ project: RowID) -> String { "setup:\(project)" }
    func draft(of project: RowID) -> SetupDraft? { store.setting(Self.key(project)) }

    func finish(_ run: Run, _ outcome: RunOutcome) throws {
        guard let id = run.projectID else { return }
        try store.write {
            var ended = run
            ended.endedAt = Date()
            switch outcome {
            case .answer: ended.state = .succeeded
            case .failed(let failure): ended.state = .failed; ended.failure = failure
            case .stopped: ended.state = .cancelled
            }
            try store.update(ended)
            guard let project = try store.project(id) else { return }
            switch outcome {
            case .answer(let text):
                let output = try JSON.decode(SetupOutput.self, from: text)
                let isFinal = draft(of: id)?.answers.isEmpty == false || output.questions.isEmpty
                try store.saveSetting(Self.key(id), SetupDraft(
                    guide: output.guide, questions: isFinal ? [] : output.questions, answers: [], commands: output.checkCommands,
                    words: output.words, isFinal: isFinal))
                try store.open(AttentionItem(
                    id: newID(), projectID: id, kind: .guide,
                    need: isFinal ? "Check the guide for \(project.name) before it's saved." : "Answer a few questions about \(project.name).",
                    why: isFinal ? "Every later request in this project uses it." : "They cover what the code can't show.",
                    blocksWork: false, payload: "{}", dedupeKey: "setup:\(id)", createdAt: Date()))
            case .failed(let failure):
                try store.open(AttentionItem(
                    id: newID(), projectID: id, kind: .stuck, need: "Setup of \(project.name) didn't finish.", why: Wording.runProblem(failure),
                    blocksWork: false, payload: "{}", dedupeKey: "setup:\(id)", createdAt: Date()))
            case .stopped: break
            }
        }
    }

    /// Saves the guide as the user corrected it, in the repository or on this Mac (SET-3, SET-9).
    func save(_ guide: String, for project: Project, inRepository: Bool, commands: [String], words: [String]) throws {
        let text = guide.trimmingCharacters(in: .whitespacesAndNewlines) + "\n"
        if let secret = SecretFinder.find(in: text) { throw AssistantError("The guide looks like it holds \(secret). Take it out first.") }
        // The screen's copy may be older than what's saved.
        var updated = try store.project(project.id) ?? project
        if inRepository {
            guard let folder = try store.folders(of: project.id).first else { throw AssistantError("\(project.name) has no folder.") }
            // The real file, because writing to a link would replace the link.
            let current = try knowledge.guideFile(of: updated).flatMap { EvidenceChecker(folders: [folder.url]).resolve($0.path) }
            let file = current ?? folder.url.appendingPathComponent("AGENTS.md")
            try Data(text.utf8).write(to: file, options: .atomic)
            updated.guidePath = file.path
            try? FileManager.default.removeItem(at: knowledge.localGuide(of: project.id))
        } else {
            try AppPaths.writePrivate(Data(text.utf8), to: knowledge.localGuide(of: project.id))
            updated.guidePath = nil
        }
        updated.checkCommands = commands.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        updated.words = words.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }.joined(separator: ", ")
        try store.write {
            try store.save(updated)
            try store.database.run("DELETE FROM setting WHERE key = ?", [.text(Self.key(project.id))])
            try store.close(dedupeKey: "setup:\(project.id)")
        }
    }

    func addGuideLine(_ line: String, to project: Project) throws {
        if let secret = SecretFinder.find(in: line) { throw AssistantError("That line looks like it holds \(secret), so it wasn't added.") }
        let file = try knowledge.guideFile(of: project)?.resolvingSymlinksInPath()
        let text: String
        if let file {
            // Never start afresh over a guide that's there but can't be read.
            guard let found = try? String(contentsOf: file, encoding: .utf8) else {
                throw AssistantError("\(file.lastPathComponent) couldn't be read, so the line wasn't added.")
            }
            text = found
        } else { text = "# \(project.name)\n" }
        let data = Data(Self.adding(line, to: text).utf8)
        if let file { try data.write(to: file, options: .atomic) } else {
            try AppPaths.writePrivate(data, to: knowledge.localGuide(of: project.id))
        }
    }

    /// Puts a line at the end of its own section, wherever that is in the guide.
    static func adding(_ line: String, to guide: String) -> String {
        let heading = "## Learned from requests"
        var lines = guide.components(separatedBy: "\n")
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        if !lines.contains(heading) { lines += ["", heading, ""] }
        let start = (lines.firstIndex(of: heading) ?? 0) + 1
        var end = lines[start...].firstIndex { $0.hasPrefix("#") } ?? lines.count
        while end > start + 1, lines[end - 1].trimmingCharacters(in: .whitespaces).isEmpty { end -= 1 }
        let bullet = "- " + line.split(whereSeparator: \.isNewline).joined(separator: " ")
        lines.insert(bullet, at: end)
        while lines.last?.isEmpty == true { lines.removeLast() }
        return lines.joined(separator: "\n") + "\n"
    }

    static func starterSkills(for project: RowID) -> [ProjectSkill] {
        [ProjectSkill(projectID: project, name: "Trace a change", stages: [.gather, .investigate, .check], body: """
            Start from the words on the screen, then follow the data both ways: from the screen to the API, the service and the \
            table, and from the table to every reader. Search for the column name, the model's field name and the label separately. \
            Look for scheduled jobs, triggers, exports and cached values before you say what's affected.
            """),
         ProjectSkill(projectID: project, name: "Prepare a data change", stages: [.investigate], body: """
            Find every place that stores the same fact, such as totals, history and copies in other tables. Match rows by id, never by \
            name. Give the count query first. In the script: begin a transaction, copy the old rows to a backup table named with the \
            date, update, compare the number of changed rows with the expected number, and roll back if they differ.
            """),
         ProjectSkill(projectID: project, name: "Draft a client reply", stages: [.investigate], body: """
            Answer what they asked in the first line. Say what will change and what will stay the same, in their words. Ask for anything \
            missing as one clear question. Keep it under six lines, polite and plain. Give no dates and no technical terms.
            """)]
    }
}

enum ProjectScanner {
    private static let skipped: Set<String> = [
        ".git", "node_modules", "vendor", "dist", "build", ".build", "target", ".next", "venv", ".venv", "__pycache__", "Pods",
        "DerivedData", "coverage", ".idea", ".gradle", "bin", "obj", "worktrees"]
    private static let languages: [String: String] = [
        "swift": "Swift", "ts": "TypeScript", "tsx": "TypeScript", "js": "JavaScript", "jsx": "JavaScript", "py": "Python",
        "java": "Java", "kt": "Kotlin", "go": "Go", "rb": "Ruby", "php": "PHP", "cs": "C#", "rs": "Rust", "sql": "SQL",
        "vue": "Vue", "dart": "Dart", "scala": "Scala", "ex": "Elixir", "c": "C", "cpp": "C++"]

    static func scan(_ folders: [URL], map: URL?) -> ProjectScan {
        var counts: [String: Int] = [:], total = 0, commands: [String] = [], secrets: [String] = [], outline: [String] = []
        for folder in folders {
            commands += suggestedCommands(folder)
            if folders.count > 1 { outline.append("== \(folder.path)") }
            guard let walker = FileManager.default.enumerator(
                at: folder, includingPropertiesForKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey]) else { continue }
            for case let file as URL in walker {
                let values = try? file.resourceValues(forKeys: [.isDirectoryKey, .fileSizeKey, .isSymbolicLinkKey])
                if values?.isDirectory == true {
                    if skipped.contains(file.lastPathComponent) { walker.skipDescendants() }
                    continue
                }
                if values?.isSymbolicLink == true { continue }
                total += 1
                if total > 60_000 { break }
                let size = values?.fileSize ?? 0
                let path = String(file.standardizedFileURL.path.dropFirst(folder.standardizedFileURL.path.count + 1))
                if secrets.count < 20, size < 200_000, mayHoldSecrets(file), let text = try? String(contentsOf: file, encoding: .utf8),
                   SecretFinder.find(in: text) != nil { secrets.append(path) }
                guard let language = languages[file.pathExtension.lowercased()] else { continue }
                counts[language, default: 0] += 1
                if map != nil, outline.count < 1500, size < 400_000, let text = try? String(contentsOf: file, encoding: .utf8) {
                    let names = symbols(in: text)
                    if !names.isEmpty { outline.append("\(path): \(names.prefix(14).joined(separator: ", "))") }
                }
            }
        }
        if let map { try? AppPaths.writePrivate(Data(outline.joined(separator: "\n").utf8), to: map) }
        var seen: Set<String> = []
        return ProjectScan(languages: counts.sorted { $0.value > $1.value }.prefix(5).map(\.key), fileCount: total,
                           suggestedCommands: commands.filter { seen.insert($0).inserted }, secretFiles: secrets)
    }

    private static func mayHoldSecrets(_ file: URL) -> Bool {
        let name = file.lastPathComponent.lowercased()
        if name.contains("example") || name.contains("sample") || name.contains("template") { return false }
        return name.hasPrefix(".env") || name.contains("credential") || name.contains("secret") || name.hasPrefix("appsettings")
            || ["pem", "key", "p12", "properties"].contains(file.pathExtension.lowercased())
            || ["config.json", "settings.py", "config.yml", "config.yaml", "application.yml"].contains(name)
    }

    /// Names of classes, functions and tables. Rough on purpose: it only has to point the search the right way.
    static func symbols(in text: String) -> [String] {
        let pattern = /(?im)^\s*(?:export\s+|public\s+|private\s+|protected\s+|internal\s+|static\s+|final\s+|abstract\s+|async\s+|default\s+|@?open\s+)*(?:class|interface|struct|enum|protocol|function|func|def|fn|trait|type|create\s+table(?:\s+if\s+not\s+exists)?|create\s+(?:or\s+replace\s+)?(?:view|function|trigger|procedure))\s+["`\[]?([A-Za-z_][\w.]*)/
        var seen: Set<String> = []
        return text.matches(of: pattern).map { String($0.1) }.filter { $0.count > 2 && seen.insert($0).inserted }
    }

    static func suggestedCommands(_ folder: URL) -> [String] {
        func has(_ name: String) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(name).path) }
        var result: [String] = []
        if let data = try? Data(contentsOf: folder.appendingPathComponent("package.json")),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let tool = has("pnpm-lock.yaml") ? "pnpm" : has("yarn.lock") ? "yarn" : has("bun.lockb") ? "bun" : "npm"
            let scripts = object["scripts"] as? [String: String] ?? [:]
            result.append(tool == "npm" ? (has("package-lock.json") ? "npm ci" : "npm install") : "\(tool) install")
            for name in ["lint", "typecheck", "test", "build"] where scripts[name] != nil && !(scripts[name] ?? "").contains("no test specified") {
                result.append("\(tool) run \(name)")
            }
        }
        if has("Package.swift") { result += ["swift build", "swift test"] }
        if has("go.mod") { result += ["go build ./...", "go test ./..."] }
        if has("Cargo.toml") { result += ["cargo test"] }
        if has("pom.xml") { result += [has("mvnw") ? "./mvnw -q verify" : "mvn -q verify"] }
        if has("build.gradle") || has("build.gradle.kts") { result += [has("gradlew") ? "./gradlew check" : "gradle check"] }
        if has("pytest.ini") || has("conftest.py") || has("pyproject.toml") { result.append("python3 -m pytest") }
        if has("manage.py") { result.append("python3 manage.py test") }
        if has("composer.json") { result.append("composer test") }
        if has("Gemfile") { result.append("bundle exec rspec") }
        return result
    }
}
