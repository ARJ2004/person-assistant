import Foundation

extension Assistant {
    /// Saves a line the user corrected or checked. A request heard in it that hasn't been decided on follows along, so a wrong
    /// number that was put right doesn't come back through its quote.
    public func correct(_ segment: Segment) throws {
        try store.write {
            guard let before = try store.segments(of: segment.meetingID).first(where: { $0.id == segment.id }) else {
                throw AssistantError("That line isn't in the text any more.")
            }
            if let again = try store.meeting(segment.meetingID)?.textAgain, again.problem == nil {
                throw AssistantError("The text of this meeting is being made again, so a correction would be lost. Wait for the new text, or stop it first.")
            }
            // Only the words and the check mark are the user's. The rest can have changed since the screen read it.
            var line = before
            line.confirmed = segment.confirmed
            line.unclear = nil
            if before.text != segment.text {
                line.text = segment.text
                line.heardText = before.heardText ?? before.text
                line.fix = .user
            }
            try store.save(line)
            guard before.text != line.text else { return }
            for var heard in try store.heardRequests(of: line.meetingID)
            where heard.state == .open && heard.start == before.start && heard.speaker == before.speaker && !line.text.contains(heard.quote) {
                heard.quote = line.text
                try store.save(heard)
            }
            // Typing back what was heard isn't a correction.
            if line.text != line.heardText { try offerWords(from: before, to: line) }
        }
    }

    /// Brings back what was first heard in one line, and leaves the line alone from then on.
    public func putBack(_ line: RowID, in meeting: RowID) throws {
        try store.write {
            guard let found = try store.segments(of: meeting).first(where: { $0.id == line }) else { return }
            try putBack([found], as: .putBack)
        }
    }
    /// Brings back every line the AI changed. What the user has changed or checked since stays.
    public func putAllBack(in id: RowID) throws {
        try store.write {
            try putBack(try store.segments(of: id).filter { $0.fix == .assistant && !$0.confirmed }, as: nil)
            guard var meeting = try store.meeting(id), meeting.correction != nil else { return }
            meeting.correction?.isPutBack = true
            try store.save(meeting)
        }
    }
    private func putBack(_ lines: [Segment], as fix: Segment.Fix?) throws {
        for old in lines {
            guard let heard = old.heardText else { continue }
            var line = old
            line.text = heard
            line.heardText = nil
            line.fix = fix
            line.confirmed = false
            line.unclear = nil
            try store.save(line)
            try meetingFlow.follow(old, to: line)
        }
    }

    /// Saves which project each line is for, and nothing else about it.
    public func saveMarks(_ lines: [Segment], of meeting: RowID) throws { try store.saveMarks(lines, of: meeting) }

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
    /// A new line of a transcript. `otherText` is what the other speech model heard, when two were used.
    public init(in meeting: RowID, start: Double, end: Double, speaker: String, text: String, otherText: String? = nil) {
        self.init(id: newID(), meetingID: meeting, start: start, end: end, speaker: speaker, text: text, projectID: nil, confirmed: false,
                  otherText: otherText)
    }
}
