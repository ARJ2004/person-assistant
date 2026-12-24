import Foundation

/// Meetings after they've been recorded: the transcript, its projects, and the requests heard in it.
struct MeetingFlow: Sendable {
    let store: Store
    let paths: AppPaths
    let flow: RequestFlow

    /// A meeting that's ready to be read by the AI, with each project's own part (PRJ-5).
    func parts(of id: RowID) throws -> (meeting: Meeting, parts: [(project: Project, lines: [Segment])]) {
        guard let meeting = try store.meeting(id) else { throw AssistantError("That meeting no longer exists.") }
        guard !meeting.projectIDs.isEmpty else { throw AssistantError("Choose the project this meeting was about.") }
        let segments = try store.segments(of: id)
        guard !segments.isEmpty else { throw AssistantError("There's no text to look through yet.") }
        guard try !store.runs(of: id).contains(where: { $0.state.isOpen }) else {
            throw AssistantError(meeting.state == .correcting ? "The app is still correcting this text." : "The app is already looking for requests in this meeting.")
        }
        guard meeting.textAgain == nil || meeting.textAgain?.problem != nil else {
            throw AssistantError("The text of this meeting is being made again. Requests are looked for after that.")
        }
        // Text that's marked for a project this meeting no longer belongs to goes to nobody.
        let parts = try meeting.projectIDs.compactMap { try store.project($0) }
            .map { (project: $0, lines: Self.part(of: segments, for: $0.id, isShared: meeting.projectIDs.count > 1)) }.filter { !$0.lines.isEmpty }
        guard !parts.isEmpty else { throw AssistantError("Mark which part of the meeting belongs to which project first.") }
        return (meeting, parts)
    }

    /// At least one run for each project, with only that project's part of the transcript.
    func findRequests(in id: RowID) throws {
        try store.write {
            var (meeting, parts) = try parts(of: id)
            // Looking again replaces what nobody has decided on, once there's an answer.
            let heard = try store.heardRequests(of: id)
            for var old in heard where old.state == .open {
                old.state = .replaced
                try store.save(old)
            }
            for (project, lines) in parts {
                let taken = heard.filter { $0.projectID == project.id && ($0.state == .kept || $0.state == .merged) }
                for piece in Self.pieces(of: lines) {
                    let prompt = Prompts(store: store, paths: paths)
                        .findRequests(piece, meeting: meeting, project: project, onlyPart: meeting.projectIDs.count > 1, taken: taken)
                    try store.insert(Run(
                        id: newID(), meetingID: id, projectID: project.id, engine: flow.engine(for: project), stage: .findRequests,
                        attempt: 1, state: .queued, priority: 1,
                        spec: RunSpec(access: .nothing, conversation: .oneOff, workingFolder: paths.empty.path, prompt: prompt,
                                      rules: Prompts.rules, schema: Schemas.findRequests, maxTurns: 6, timeout: 900),
                        queuedAt: Date()))
                }
            }
            meeting.state = .finding
            meeting.problem = nil
            try store.save(meeting)
            try openItem(for: meeting)
        }
    }

    /// A day-long workshop doesn't fit into one run, so a very long transcript gets one for each piece.
    static func pieces(of segments: [Segment], longest: Int = 150_000) -> [[Segment]] {
        var result: [[Segment]] = [], length = 0
        for segment in segments {
            let size = segment.text.count + segment.speaker.count + 10
            if result.isEmpty || length + size > longest { result.append([]); length = 0 }
            result[result.count - 1].append(segment)
            length += size
        }
        return result
    }

    /// What one project's run may see (PRJ-4).
    static func part(of segments: [Segment], for project: RowID, isShared: Bool) -> [Segment] {
        segments.filter { $0.projectID == project || ($0.projectID == nil && !isShared) }
    }

    func finish(_ run: Run, _ outcome: RunOutcome) throws {
        guard let id = run.meetingID, let projectID = run.projectID else { return }
        try store.write {
            var ended = run
            ended.endedAt = Date()
            switch outcome {
            case .answer(let text): ended.state = .succeeded; ended.result = text
            case .failed(let failure): ended.state = .failed; ended.failure = failure
            case .stopped: ended.state = .cancelled
            }
            try store.update(ended)
            guard var meeting = try store.meeting(id) else { return }
            switch outcome {
            case .answer(let text):
                let part = Self.part(of: try store.segments(of: id), for: projectID, isShared: meeting.projectIDs.count > 1)
                let words = part.map { Self.plain($0.text) }, found = try JSON.decode(FoundRequests.self, from: text).requests
                let heard = try store.allHeardRequests(of: id).filter { $0.projectID == projectID }
                for old in heard where old.state == .replaced { try store.deleteHeard(old.id) }
                for item in found {
                    // A quote that isn't really in the transcript is dropped.
                    guard let segment = Self.segment(for: item, in: part, words: words) else { continue }
                    let same = heard.filter { Self.isSame(item, at: segment, as: $0) }
                    if same.contains(where: { $0.state == .kept || $0.state == .merged }) { continue }
                    // Listed once more, so the one that was dropped before doesn't stay beside it.
                    for old in same where old.state == .dropped { try store.deleteHeard(old.id) }
                    try store.save(HeardRequest(
                        id: newID(), meetingID: id, projectID: projectID, title: String(item.title.prefix(100)),
                        summary: item.summary, quote: item.quote, speaker: segment.speaker, start: segment.start, state: .open))
                }
            case .failed(let failure): meeting.problem = Wording.runProblem(failure)
            case .stopped: meeting.problem = "You stopped it."
            }
            if try !store.runs(of: id).contains(where: { $0.state.isOpen }) {
                meeting.state = meeting.problem == nil ? .sorted : .ready
                // Nothing took their place, so they're still waiting.
                for var old in try store.allHeardRequests(of: id) where old.state == .replaced {
                    old.state = .open
                    try store.save(old)
                }
                try openItem(for: meeting)
            }
            try store.save(meeting)
        }
    }

    private static let letters = CharacterSet.alphanumerics.union(.nonBaseCharacters)
    /// Only letters and digits, so that commas and capitals don't count.
    static func plain(_ text: String) -> String {
        var result = String.UnicodeScalarView()
        result.append(contentsOf: text.lowercased().unicodeScalars.filter(letters.contains))
        return String(result)
    }

    /// `words` is the plain text of each segment. It's made once, because a long meeting has a lot of it.
    static func segment(for item: FoundRequests.Item, in segments: [Segment], words: [String]) -> Segment? {
        let wanted = plain(item.quote)
        guard wanted.count >= 4 else { return nil }
        // The line number comes from the AI, so it can be anything.
        if item.line >= 1, item.line <= segments.count, words[item.line - 1].contains(wanted) {
            return segments[item.line - 1]
        }
        return words.firstIndex { $0.contains(wanted) }.map { segments[$0] }
    }

    /// True when the user has already decided on this request. After the text was made again, the words can differ a little.
    static func isSame(_ item: FoundRequests.Item, at segment: Segment, as known: HeardRequest) -> Bool {
        if plain(item.quote) == plain(known.quote) { return true }
        guard known.start >= segment.start - 5, known.start <= segment.end + 5 else { return false }
        func words(_ text: String) -> Set<String> { Set(WordDiff.keys(of: text).filter { $0.count > 2 }) }
        func areAlike(_ one: Set<String>, _ other: Set<String>) -> Bool {
            let least = min(one.count, other.count)
            return least > 0 && Double(one.intersection(other).count) >= Double(least) * 0.5
        }
        return areAlike(words(item.quote), words(known.quote)) || areAlike(words(item.title), words(known.title))
    }

    /// Keeps the quotes of heard requests true to a line whose words changed.
    func follow(_ old: Segment, to new: Segment) throws {
        for var heard in try store.allHeardRequests(of: old.meetingID) where heard.start == old.start && heard.speaker == old.speaker {
            guard !new.text.contains(heard.quote) else { continue }
            let moved = WordDiff.quote(heard.quote, from: old.text, to: new.text)
            // Commas and capitals don't count, so it can still be the same words.
            if moved == nil, Self.plain(new.text).contains(Self.plain(heard.quote)) { continue }
            heard.quote = moved ?? new.text
            try store.save(heard)
        }
    }

    func openItem(for meeting: Meeting) throws {
        let open = try store.heardRequests(of: meeting.id).filter { $0.state == .open }
        guard !open.isEmpty else { return try store.close(dedupeKey: "heard:\(meeting.id)") }
        try store.open(AttentionItem(
            id: newID(), meetingID: meeting.id, projectID: meeting.projectIDs.first, kind: .heardRequests,
            need: open.count == 1 ? "One request was heard in \(meeting.title)." : "\(open.count) requests were heard in \(meeting.title).",
            why: "Keep the real ones. Each becomes a request of its own.", blocksWork: false, payload: "{}",
            dedupeKey: "heard:\(meeting.id)", createdAt: Date()))
    }

    /// Keeps one or more heard requests as a single request. More than one means they were merged.
    func keep(_ ids: [RowID], in meetingID: RowID) throws -> RowID {
        try store.write {
            guard let meeting = try store.meeting(meetingID) else { throw AssistantError("That meeting no longer exists.") }
            let chosen = try store.heardRequests(of: meetingID).filter { ids.contains($0.id) && $0.state == .open }
            guard let first = chosen.first else { throw AssistantError("Those were already sorted.") }
            guard chosen.allSatisfy({ $0.projectID == first.projectID }) else {
                throw AssistantError("Requests for different projects can't be merged.")
            }
            let now = Date()
            let request = Request(
                id: newID(), projectID: first.projectID, title: first.title, state: .draft, sender: first.speaker,
                channel: "Meeting", receivedAt: meeting.startedAt, createdAt: now, updatedAt: now)
            try store.insert(request)
            let text = chosen.map { heard in
                "\(heard.speaker) at \(Self.clock(heard.start)): \"\(heard.quote)\"\nWhat it seems to ask for: \(heard.summary)"
            }.joined(separator: "\n\n")
            try store.insert(Source(
                id: newID(), kind: .transcript, originalName: meeting.title, text: text, sha256: sha256(Data(text.utf8)),
                detail: "From \(meeting.title)", createdAt: now), for: request.id)
            for (index, heard) in chosen.enumerated() {
                var kept = heard
                kept.state = index == 0 ? .kept : .merged
                kept.requestID = request.id
                try store.save(kept)
            }
            try store.log("draft", "from \(meeting.title)", for: request.id)
            try openItem(for: meeting)
            return request.id
        }
    }

    func drop(_ id: RowID, in meetingID: RowID) throws {
        try store.write {
            guard let meeting = try store.meeting(meetingID),
                  var heard = try store.heardRequests(of: meetingID).first(where: { $0.id == id && $0.state == .open }) else { return }
            heard.state = .dropped
            try store.save(heard)
            try openItem(for: meeting)
        }
    }

    static func clock(_ seconds: Double) -> String {
        let total = Int(seconds)
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60)
            : String(format: "%02d:%02d", total / 60, total % 60)
    }
}
