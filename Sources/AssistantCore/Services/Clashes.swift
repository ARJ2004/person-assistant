import Foundation

/// Another open request that touches the same files, or an earlier "no" that reads like this one (CHG-5).
public struct Clash: Sendable, Hashable, Identifiable {
    public var requestID: RowID
    public var title: String
    public var files: [String]
    public var wasDeclined: Bool
    public var id: RowID { requestID }
}

extension ChangeFlow {
    func clashes(of id: RowID) throws -> [Clash] {
        guard let request = try store.request(id), let project = request.projectID else { return [] }
        let files = try touchedFiles(by: id)
        let open = try store.requests(in: project, states: [.reportReady, .approved, .changing, .changeReady]).filter { $0.id != id }
        var result = try open.compactMap { other -> Clash? in
            let shared = files.intersection(try touchedFiles(by: other.id))
            return shared.isEmpty ? nil : Clash(requestID: other.id, title: other.title, files: shared.sorted(), wasDeclined: false)
        }
        result += try store.similar(to: request.title, project: project, excluding: id)
            .filter { $0.state == .declined && Self.readsAlike($0.title, request.title) }.map { Clash(requestID: $0.id, title: $0.title, files: [], wasDeclined: true) }
        return result
    }
    /// At least half of the longer words of the shorter title are in the other one.
    static func readsAlike(_ first: String, _ second: String) -> Bool {
        func words(_ text: String) -> Set<String> {
            Set(text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { $0.count > 3 })
        }
        let one = words(first), two = words(second), shared = one.intersection(two).count
        return shared > 0 && shared * 2 >= min(one.count, two.count)
    }
    private func touchedFiles(by id: RowID) throws -> Set<String> {
        guard let report = try store.reports(of: id).last else { return [] }
        let claims = Dictionary(report.body.claims.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        // Only files the report says would change, not everything it read.
        return Set(report.body.changes.flatMap(\.claims).compactMap { claims[$0] }.flatMap(\.evidence).map(\.file))
    }
}
