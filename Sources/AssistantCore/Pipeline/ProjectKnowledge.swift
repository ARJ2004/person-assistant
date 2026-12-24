import Foundation

/// What each run is told about a project: its guide, its skills and a map of the code.
struct ProjectKnowledge: Sendable {
    let store: Store
    let paths: AppPaths
    static let guideNames = ["AGENTS.md", "CLAUDE.md"]

    func localGuide(of project: RowID) -> URL { paths.guides.appendingPathComponent("\(project).md") }
    func codeMap(of project: RowID) -> URL { paths.guides.appendingPathComponent("\(project)-map.txt") }

    /// The guide file in use: the one the user chose, the one kept on this Mac, or the first one in the project.
    func guideFile(of project: Project) throws -> URL? {
        let manager = FileManager.default
        if let chosen = project.guidePath, manager.isReadableFile(atPath: chosen) { return URL(fileURLWithPath: chosen) }
        let local = localGuide(of: project.id)
        if manager.isReadableFile(atPath: local.path) { return local }
        let folders = try store.folders(of: project.id).map(\.url), checker = EvidenceChecker(folders: folders)
        for folder in folders {
            for name in Self.guideNames {
                let file = folder.appendingPathComponent(name)
                // A repository can hold a link to anything on this Mac, and the guide goes into every prompt.
                if checker.resolve(file.path) != nil { return file }
            }
        }
        return nil
    }

    func guide(of project: Project) throws -> String? {
        guard let file = try guideFile(of: project), let text = Self.start(of: file) else { return nil }
        return text.count > 20_000 ? String(text.prefix(20_000)) + "\n(The rest was cut.)" : text
    }

    /// The first 100 KB, which is more than is ever used.
    private static func start(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        let limit = 100_000, data = (try? handle.read(upToCount: limit)) ?? Data()
        // A cut can fall inside a letter.
        return String(data: data, encoding: .utf8) ?? (data.count == limit ? String(decoding: data, as: UTF8.self) : nil)
    }

    func skills(of project: RowID, for stage: Stage) throws -> String? {
        let skills = try store.skills(of: project).filter { $0.isOn && $0.stages.contains(stage) }
        guard !skills.isEmpty else { return nil }
        return skills.map { "# How to: \($0.name)\n\($0.body)" }.joined(separator: "\n\n")
    }

    func map(of project: Project) throws -> String? {
        guard let text = try? String(contentsOf: codeMap(of: project.id), encoding: .utf8), !text.isEmpty else { return nil }
        return "# Map of the code\nMade by the app from file and symbol names. It may be out of date, so check before you rely on it.\n"
            + String(text.prefix(24_000))
    }
}

/// A short working method that's added to the prompt of the steps it helps.
public struct ProjectSkill: Codable, Sendable, Identifiable, Hashable {
    public var id: RowID
    public var projectID: RowID
    public var name: String
    public var stages: [Stage]
    public var body: String
    public var isOn: Bool
    public init(id: RowID = newID(), projectID: RowID, name: String, stages: [Stage], body: String, isOn: Bool = true) {
        self.id = id; self.projectID = projectID; self.name = name; self.stages = stages; self.body = body; self.isOn = isOn
    }
}

extension Store {
    public func skills(of project: RowID) throws -> [ProjectSkill] {
        try database.query("SELECT * FROM project_skill WHERE project_id = ? ORDER BY name", [.text(project)]).map { row in
            ProjectSkill(id: try row.text("id"), projectID: project, name: try row.text("name"),
                         stages: try row.json("stages_json") ?? [], body: try row.text("body"), isOn: row.bool("is_on"))
        }
    }
    func save(_ skill: ProjectSkill) throws {
        try write {
            try database.run("""
                INSERT INTO project_skill (id, project_id, name, stages_json, body, is_on) VALUES (?,?,?,?,?,?)
                ON CONFLICT (project_id, name) DO UPDATE SET stages_json = excluded.stages_json, body = excluded.body,
                  is_on = excluded.is_on
                """, [.text(skill.id), .text(skill.projectID), .text(skill.name), .text(try JSON.encode(skill.stages)),
                      .text(skill.body), DBValue(skill.isOn)])
        }
    }
    func deleteSkill(_ id: RowID) throws {
        try write { try database.run("DELETE FROM project_skill WHERE id = ?", [.text(id)]) }
    }
}
