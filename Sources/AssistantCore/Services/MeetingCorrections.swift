import Foundation

extension Assistant {
    /// Saves a corrected line. A request heard in it that hasn't been decided on follows along, so a wrong
    /// number that was put right doesn't come back through its quote.
    public func correct(_ segment: Segment) throws {
        try store.write {
            let before = try store.segments(of: segment.meetingID).first { $0.id == segment.id }
            try store.save(segment)
            guard let before, before.text != segment.text else { return }
            for var heard in try store.heardRequests(of: segment.meetingID)
            where heard.state == .open && heard.start == before.start && heard.speaker == before.speaker && !segment.text.contains(heard.quote) {
                heard.quote = segment.text
                try store.save(heard)
            }
        }
    }

    /// Says which of the meeting's projects a heard request is for.
    public func setProject(_ project: RowID, ofHeard id: RowID, in meeting: RowID) throws {
        try store.write {
            guard var heard = try store.heardRequests(of: meeting).first(where: { $0.id == id && $0.state == .open }) else {
                throw AssistantError("That one was already sorted.")
            }
            heard.projectID = project
            try store.save(heard)
        }
    }
}

extension Segment {
    /// A new line of a transcript.
    public init(in meeting: RowID, start: Double, end: Double, speaker: String, text: String) {
        self.init(id: newID(), meetingID: meeting, start: start, end: end, speaker: speaker, text: text, projectID: nil, confirmed: false)
    }
}
