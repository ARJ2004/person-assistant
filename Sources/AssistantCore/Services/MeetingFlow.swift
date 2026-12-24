import Foundation

/// Meetings after they've been recorded: the transcript, its projects, and the requests heard in it.
struct MeetingFlow: Sendable {
    let store: Store
    let paths: AppPaths
    let flow: RequestFlow

    /// At least one run for each project, with only that project's part of the transcript (PRJ-5).
    func findRequests(in id: RowID) throws {
        try store.write {
            guard var meeting = try store.meeting(id) else { throw AssistantError("That meeting no longer exists.") }
            guard !meeting.projectIDs.isEmpty else { throw AssistantError("Choose the project this meeting was about.") }
            let segments = try store.segments(of: id)
            guard !segments.isEmpty else { throw AssistantError("There's no text to look through yet.") }
            let isShared = meeting.projectIDs.count > 1
            guard try !store.runs(of: id).contains(where: { $0.state.isOpen }) else {
                throw AssistantError("The app is already looking for requests in this meeting.")
            }
            // Text that's marked for a project this meeting no longer belongs to goes to nobody.
            let parts = try meeting.projectIDs.compactMap { try store.project($0) }
                .map { ($0, Self.part(of: segments, for: $0.id, isShared: isShared)) }.filter { !$0.1.isEmpty }
            guard !parts.isEmpty else { throw AssistantError("Mark which part of the meeting belongs to which project first.") }
            // Looking again replaces what nobody has decided on.
            for heard in try store.heardRequests(of: id) where heard.state == .open {
                var dropped = heard
                dropped.state = .dropped
                try store.save(dropped)
            }
            for (project, piece) in parts.flatMap({ part in Self.pieces(of: part.1).map { (part.0, $0) } }) {
                let prompt = Prompts(store: store, paths: paths)
                    .findRequests(piece, meeting: meeting, project: project, onlyPart: isShared)
                try store.insert(Run(
                    id: newID(), meetingID: id, projectID: project.id, engine: flow.engine(for: project), stage: .findRequests,
                    attempt: 1, state: .queued, priority: 1,
                    spec: RunSpec(access: .nothing, conversation: .oneOff, workingFolder: paths.empty.path, prompt: prompt,
                                  rules: Prompts.rules, schema: Schemas.findRequests, maxTurns: 6, timeout: 900),
                    queuedAt: Date()))
            }
            meeting.state = .finding
            meeting.problem = nil
            try store.save(meeting)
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
                let words = part.map { Self.plain($0.text) }
                for item in try JSON.decode(FoundRequests.self, from: text).requests {
                    // A quote that isn't really in the transcript is dropped.
                    guard let segment = Self.segment(for: item, in: part, words: words) else { continue }
                    try store.save(HeardRequest(
                        id: newID(), meetingID: id, projectID: projectID, title: String(item.title.prefix(100)),
                        summary: item.summary, quote: item.quote, speaker: segment.speaker, start: segment.start, state: .open))
                }
            case .failed(let failure): meeting.problem = Wording.runProblem(failure)
            case .stopped: meeting.problem = "You stopped it."
            }
            if try !store.runs(of: id).contains(where: { $0.state.isOpen }) {
                meeting.state = meeting.problem == nil ? .sorted : .ready
                try openItem(for: meeting)
            }
            try store.save(meeting)
        }
    }

    private static let letters = CharacterSet.alphanumerics.union(.nonBaseCharacters)
    /// Only letters and digits, so that commas and capitals don't count.
    private static func plain(_ text: String) -> String {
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

    private func openItem(for meeting: Meeting) throws {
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
