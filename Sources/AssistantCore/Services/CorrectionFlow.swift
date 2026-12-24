import Foundation

/// Puts misheard words of a meeting's text right with the user's own Claude Code or Codex, before requests are looked for.
///
/// The lines go out in batches, one after the other in one conversation for each project, so the project is described only once.
/// Each batch is saved as soon as it's back, so a quit in the middle loses nothing.
struct CorrectionFlow: Sendable {
    let store: Store
    let paths: AppPaths
    let flow: RequestFlow
    let meetings: MeetingFlow

    static let stopped = "You stopped it."
    /// About five minutes of a call. A 60-minute meeting takes six to ten batches.
    static let mostLines = 120, mostLetters = 12_000
    /// A very long workshop gets a new conversation now and then, so none grows without end.
    static let longestConversation = 12

    /// Queues the correction, or goes straight to the search for requests when there's nothing to correct.
    func begin(_ id: RowID) throws {
        try store.write {
            if store.appSettings().correctsMeetings, try queue(id, isAskedFor: false) { return }
            try meetings.findRequests(in: id)
        }
    }

    /// Corrects because the user asked for it: what's left after a problem, or everything once more. No search follows.
    func again(_ id: RowID) throws {
        try store.write {
            guard try queue(id, isAskedFor: true) else { throw AssistantError("You've checked or changed every line yourself, so there's nothing left to correct.") }
        }
    }

    /// False when there's no line to send.
    private func queue(_ id: RowID, isAskedFor: Bool) throws -> Bool {
        var (meeting, parts) = try meetings.parts(of: id)
        let before = meeting.correction
        // After a problem, it goes on where it stopped. Otherwise it starts over, for example with new words.
        let goesOn = before?.problem != nil
        var note = CorrectionNote(engine: store.appSettings().engine, parts: [], returnsTo: isAskedFor ? (meeting.state == .correcting ? .ready : meeting.state) : nil)
        var isQueued = false
        for (project, lines) in parts {
            let old = before?.parts.first { $0.project == project.id }
            if let old, !isAskedFor || (goesOn && old.next == nil) {
                note.parts.append(old)
                continue
            }
            let start = old.flatMap { old in goesOn ? lines.firstIndex { $0.id == old.next } : nil } ?? 0
            guard let batch = Self.batch(in: lines, from: start, after: nil) else {
                note.parts.append(.init(project: project.id, next: nil))
                continue
            }
            note.engine = flow.engine(for: project)
            try open(batch, lines, project, in: id)
            note.parts.append(.init(project: project.id, next: batch.lines.first))
            isQueued = true
        }
        guard isQueued else { return false }
        meeting.state = .correcting
        meeting.problem = nil
        meeting.correction = note
        try store.save(meeting)
        return true
    }

    /// The next lines that are worth sending. Lines the user has settled go along, because the others make no sense without them.
    static func batch(in lines: [Segment], from start: Int, after last: CorrectionBatch?) -> CorrectionBatch? {
        guard let first = lines[min(start, lines.count)...].firstIndex(where: { !$0.isSettled }) else { return nil }
        var end = first, letters = 0
        while end < lines.count, end - first < mostLines {
            letters += lines[end].text.count + (lines[end].otherText?.count ?? 0)
            if end > first, letters > mostLetters { break }
            end += 1
        }
        let position = last.map { $0.position + 1 } ?? 0
        return CorrectionBatch(position: position, first: first + 1, lines: lines[first..<end].map(\.id))
    }

    // MARK: Runs

    private func open(_ batch: CorrectionBatch, _ lines: [Segment], _ project: Project, in meeting: RowID) throws {
        // Without the project's folder it can't look a name up, but it can still read.
        let folders = (try? flow.workingFolders(project)) ?? [], engine = flow.engine(for: project)
        let folder = folders.first ?? paths.empty.path
        let session = EngineSession(id: newID(), ownerID: meeting, engine: engine, externalID: newID(), purpose: "correct:\(project.id)",
                                    workingFolder: folder, createdAt: Date())
        try store.insert(session)
        var spec = RunSpec(
            access: folders.isEmpty ? .nothing : .readProject, conversation: .new(session.externalID), workingFolder: folder,
            extraFolders: Array(folders.dropFirst()),
            prompt: try Prompts(store: store, paths: paths).correct(batch, in: lines, project: project, words: project.speechWords, canRead: !folders.isEmpty),
            rules: Prompts.correctionRules, schema: Schemas.correct, model: engine == .claudeCode ? "sonnet" : nil, maxTurns: 14, timeout: 600,
            blockedFiles: project.blockedFiles)
        spec.batch = batch
        try insert(spec, engine: engine, session: session.id, project: project.id, meeting: meeting)
    }

    private func goOn(_ batch: CorrectionBatch, _ lines: [Segment], _ project: Project, after run: Run, in meeting: RowID) throws {
        guard batch.position % Self.longestConversation != 0, let session = try run.sessionID.flatMap({ try store.session($0) }) else {
            return try open(batch, lines, project, in: meeting)
        }
        var spec = run.spec
        spec.conversation = .resume(session.externalID)
        spec.prompt = Prompts.correctNext(batch, in: lines)
        spec.rebuildPrompt = try Prompts(store: store, paths: paths).correct(batch, in: lines, project: project, words: project.speechWords,
                                                                             canRead: spec.access == .readProject)
        spec.maxTurns = 8
        spec.batch = batch
        try insert(spec, engine: run.engine, session: session.id, project: project.id, meeting: meeting)
    }

    private func insert(_ spec: RunSpec, engine: EngineID, session: RowID, project: RowID, meeting: RowID) throws {
        try store.insert(Run(id: newID(), meetingID: meeting, projectID: project, sessionID: session, engine: engine, stage: .correct,
                             attempt: 1, state: .queued, priority: 1, spec: spec, queuedAt: Date()))
    }

    func finish(_ run: Run, _ outcome: RunOutcome) throws {
        guard let id = run.meetingID, let projectID = run.projectID, let batch = run.spec.batch else { return }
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
            var note = meeting.correction ?? CorrectionNote(engine: run.engine, parts: [])
            var part = CorrectionNote.Part(project: projectID, next: batch.lines.first)
            switch outcome {
            case .answer(let text):
                let project = try store.project(projectID)
                try use(try JSON.decode(CorrectionOutput.self, from: text), of: batch, words: project?.speechWords ?? [], in: id)
                // The lines as they are now, because the user can have changed some of them in the meantime.
                let lines = MeetingFlow.part(of: try store.segments(of: id), for: projectID, isShared: meeting.projectIDs.count > 1)
                let done = lines.lastIndex { batch.lines.contains($0.id) }.map { $0 + 1 } ?? lines.count
                if let project, let next = Self.batch(in: lines, from: done, after: batch) {
                    try goOn(next, lines, project, after: run, in: id)
                    part.next = next.lines.first
                } else { part.next = nil }
            case .failed(let failure): part.problem = Wording.runProblem(failure)
            case .stopped: part.problem = Self.stopped
            }
            if let index = note.parts.firstIndex(where: { $0.project == projectID }) { note.parts[index] = part } else { note.parts.append(part) }
            meeting.correction = note
            try store.save(meeting)
            if try !store.runs(of: id).contains(where: { $0.state.isOpen }) { try goBack(meeting, note, wasStopped: outcome == .stopped) }
        }
    }

    /// A problem here never stands in the way of the search for requests. Only the user's own stop does.
    private func goBack(_ meeting: Meeting, _ note: CorrectionNote, wasStopped: Bool) throws {
        var meeting = meeting
        meeting.state = note.returnsTo ?? .ready
        meeting.problem = wasStopped && note.returnsTo == nil ? Self.stopped : nil
        try store.save(meeting)
        guard note.returnsTo == nil, !wasStopped else { return }
        do { try meetings.findRequests(in: meeting.id) } catch {
            meeting.problem = "The text is ready, but looking for requests didn't start. \(error.localizedDescription)"
            try store.save(meeting)
        }
    }

    // MARK: Using an answer

    private func use(_ output: CorrectionOutput, of batch: CorrectionBatch, words: [String], in meeting: RowID) throws {
        let all = try store.segments(of: meeting), people = Set(all.map(\.speaker).filter { !MeetingText.isGivenByApp($0) })
        let check = MishearingCheck(expected: words, people: Array(people)), known = Set(batch.lines)
        let lines = Dictionary(all.filter { known.contains($0.id) && !$0.isSettled }.map { ($0.id, $0) }) { $1 }
        // Only a line of this batch can be meant, and the first word on it counts.
        func line(_ number: Int) -> Segment? {
            guard number >= batch.first, number - batch.first < batch.lines.count else { return nil }
            return lines[batch.lines[number - batch.first]]
        }
        var result = lines.mapValues { line in
            var line = line
            // Reading once more doesn't answer what only the user can say.
            if line.unclear?.hasPrefix(Self.firstHeard) != true { line.unclear = nil }
            return line
        }
        var seen: Set<RowID> = []
        for item in output.unclear { if let line = line(item.line) { result[line.id]?.unclear = Self.short(item.why) } }
        for fix in output.fixes {
            guard let line = line(fix.line), seen.insert(line.id).inserted else { continue }
            let checked = check.apply(fix.changes, to: line.text, other: line.otherText)
            result[line.id]?.change(to: checked.text)
            // What the AI isn't sure of, or may not change by itself, is the user's to settle.
            if let maybe = checked.refused.first(where: { $0.why == .unsure || $0.why == .meaning })?.meant {
                result[line.id]?.unclear = Self.short("Could be \"\(maybe)\"")
            } else if let first = checked.toCheck.first {
                // Two programs heard two things, and it matters which one was said.
                result[line.id]?.unclear = Self.short("\(Self.firstHeard) \"\(first)\"")
            }
        }
        for (id, line) in result where line != lines[id] {
            try store.save(line)
            if let old = lines[id], old.text != line.text { try meetings.follow(old, to: line) }
        }
    }

    private static let firstHeard = "First heard as"

    /// A note from the AI, as one short line.
    private static func short(_ text: String) -> String {
        let line = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        return line.count > 120 ? line.prefix(118) + "…" : line
    }
}

private extension Segment {
    mutating func change(to text: String) {
        guard text != self.text else { return }
        let first = heardText ?? self.text
        self.text = text
        heardText = text == first ? nil : first
        fix = text == first ? nil : .assistant
    }
}
