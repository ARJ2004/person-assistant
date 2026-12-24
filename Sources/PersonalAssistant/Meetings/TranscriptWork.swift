import AssistantCore
import Foundation
import MeetingKit

/// Says which lines of a transcript belong to which project.
enum TranscriptMarks {
    static func assign(_ project: RowID?, to ids: Set<RowID>, in segments: [Segment]) -> [Segment] {
        segments.map { segment in
            var segment = segment
            if ids.contains(segment.id) { segment.projectID = project }
            return segment
        }
    }
    /// This line and everything said after it.
    static func assign(_ project: RowID?, from id: RowID, in segments: [Segment]) -> [Segment] {
        guard let start = segments.firstIndex(where: { $0.id == id }) else { return segments }
        return assign(project, to: Set(segments[start...].map(\.id)), in: segments)
    }
    /// Everything between two lines, whichever was pressed first.
    static func between(_ first: RowID, _ second: RowID, in segments: [Segment]) -> Set<RowID> {
        guard let a = segments.firstIndex(where: { $0.id == first }), let b = segments.firstIndex(where: { $0.id == second }) else { return [second] }
        return Set(segments[min(a, b)...max(a, b)].map(\.id))
    }
    /// Lines that hold work of the user's: corrected or checked by hand.
    static func byUser(_ segments: [Segment]) -> Int { segments.filter { $0.confirmed || $0.fix == .user }.count }
    static func unmarked(_ segments: [Segment], projects: [RowID]) -> Int {
        segments.filter { segment in !(segment.projectID.map(projects.contains) ?? false) }.count
    }
}

/// A line with names, amounts, numbers or dates that nobody has checked yet.
struct LineToCheck: Identifiable, Equatable, Sendable {
    var segment: Segment
    var words: [String]
    /// A request was heard in it, so a mistake here matters most.
    var isInRequest: Bool
    var id: RowID { segment.id }

    static func list(_ segments: [Segment], heard: [HeardRequest]) -> [LineToCheck] {
        let asked = heard.filter { $0.state == .open }
        let lines = segments.compactMap { segment -> LineToCheck? in
            guard !segment.confirmed, !Task.isCancelled else { return nil }
            var seen: Set<String> = []
            let words = Highlighter.marks(in: segment.text).map { String(segment.text[$0.range]) }.filter { seen.insert($0.lowercased()).inserted }
            guard !words.isEmpty else { return nil }
            return LineToCheck(segment: segment, words: words,
                               isInRequest: asked.contains { $0.start == segment.start && $0.speaker == segment.speaker })
        }
        return lines.filter(\.isInRequest) + lines.filter { !$0.isInRequest }
    }
}
