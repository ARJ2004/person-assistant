import Foundation

/// Puts a new text in the place of an old one, and carries over what the user did with the old one where it still fits.
enum MeetingText {
    /// Names the app gives by itself. Any other name was given by the user.
    static func isGivenByApp(_ speaker: String) -> Bool {
        speaker == "You" || speaker.range(of: #"^(Caller|Speaker)( \d+)?$"#, options: .regularExpression) != nil
    }

    /// The new lines with the speakers' names and the project marks of the old ones, by when each was said.
    static func carryOver(from old: [Segment], to new: [Segment]) -> [Segment] {
        guard !old.isEmpty else { return new }
        let old = old.sorted { $0.start < $1.start }
        var shares: [String: [String: Double]] = [:], projects: [RowID?] = []
        var nearest = 0
        for line in new {
            while nearest + 1 < old.count, old[nearest + 1].start <= line.start { nearest += 1 }
            var best: (Segment, Double)?
            // Two people can talk at the same time, so the lines just before count too.
            for other in old[max(0, nearest - 3)...] {
                if other.start >= line.end { break }
                let shared = min(line.end, other.end) - max(line.start, other.start)
                guard shared > 0 else { continue }
                shares[line.speaker, default: [:]][other.speaker, default: 0] += shared
                if shared > best?.1 ?? 0 { best = (other, shared) }
            }
            projects.append((best?.0 ?? old[nearest]).projectID)
        }
        // A name goes to whoever was mostly heard where it was. One that's spread over several voices fits nobody any more.
        let names = shares.compactMapValues { heard -> String? in
            let total = heard.values.reduce(0, +)
            guard let most = heard.max(by: { $0.value < $1.value }), most.value >= total * 0.6, !isGivenByApp(most.key) else { return nil }
            return most.key
        }
        return zip(new, projects).map { line, project in
            var line = line
            line.speaker = names[line.speaker] ?? line.speaker
            line.projectID = project
            return line
        }
    }
}

extension Assistant {
    /// Saves the text of a meeting. One that was there is replaced in the same moment, never before.
    public func setText(_ segments: [Segment], of id: RowID, madeWith setup: TextSetup) throws {
        try store.write {
            guard var meeting = try store.meeting(id) else { return }
            let old = try store.segments(of: id), lines = MeetingText.carryOver(from: old, to: segments)
            if !old.isEmpty, lines.isEmpty { throw AssistantError("No speech was found this time.") }
            try store.replaceSegments(lines, of: id)
            // Requests nobody has decided on point to a line of the new text, until the next search replaces them.
            for var heard in try store.heardRequests(of: id) where heard.state == .open && !lines.isEmpty {
                let near = lines.first { MeetingFlow.plain($0.text).contains(MeetingFlow.plain(heard.quote)) }
                guard let line = near ?? lines.min(by: { abs($0.start - heard.start) < abs($1.start - heard.start) }) else { continue }
                if near == nil { heard.quote = line.text }
                heard.start = line.start
                heard.speaker = line.speaker
                try store.save(heard)
            }
            meeting.state = .ready
            meeting.problem = lines.isEmpty ? "No speech was found in this recording." : nil
            meeting.duration = max(meeting.duration, lines.last?.end ?? 0)
            meeting.textSetup = setup
            meeting.textAgain = nil
            meeting.correction = nil
            try store.save(meeting)
        }
    }

    /// Remembers that the text is to be made again, so a quit or a crash on the way doesn't forget it. The old text stays as it is.
    /// - Parameter model: the id of a speech model that has to be downloaded first, when that's the reason to do it again.
    public func beginTextAgain(of id: RowID, waitingFor model: String? = nil) throws {
        try store.write {
            guard var meeting = try store.meeting(id) else { throw AssistantError("That meeting no longer exists.") }
            guard meeting.audioFolder != nil else { throw AssistantError("The sound of this meeting was deleted, so its text can't be made again.") }
            guard try !store.runs(of: id).contains(where: { $0.state.isOpen }) else {
                throw AssistantError("The app is still working on this text. Wait for that, or stop it first.")
            }
            meeting.textAgain = TextAgain(askedAt: Date(), waitsFor: model)
            try store.save(meeting)
        }
    }
    /// It ended without a new text: because the user stopped it, or because of a problem.
    public func endTextAgain(of id: RowID, problem: String?) throws {
        guard var meeting = try store.meeting(id), let again = meeting.textAgain else { return }
        meeting.textAgain = problem.map { TextAgain(askedAt: again.askedAt, problem: $0, waitsFor: again.waitsFor) }
        try store.save(meeting)
    }

    /// Corrects misheard words, then looks for requests. Goes straight to the search when correcting is switched off or was already
    /// tried for these projects.
    public func correctTranscript(of meeting: RowID) async throws {
        try correctionFlow.begin(meeting)
        await center.kick()
    }
    /// Corrects once more because the user asked for it, for example with new words or after a problem. No search follows.
    public func correctAgain(_ meeting: RowID) async throws {
        try correctionFlow.again(meeting)
        await center.kick()
    }
}
