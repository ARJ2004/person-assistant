import Foundation

/// Takes the result of a run and decides what comes next.
protocol RunResultHandler: Sendable {
    /// What's wrong with an answer, in words the AI can act on. Nil when it can be used.
    func problem(with answer: String, of run: Run) -> String?
    /// Saves the result, the new state and the next step together.
    func finish(_ run: Run, _ outcome: RunOutcome) async
}

/// The queue. Owns every engine process: how many at once, in which order, and what happens to them when
/// the app quits or comes back.
actor RunCenter {
    private let store: Store
    private let paths: AppPaths
    private let engines: [EngineID: any Engine]
    private let live: LiveBoard
    private var handler: (any RunResultHandler)?

    private var active: [RowID: RunHandle] = [:]
    private var starting: Set<RowID> = []
    private var stopRequested: Set<RowID> = []
    private var pauses: [EngineID: Date?] = [:]
    private var probes: [EngineID: (probe: EngineProbe, at: Date)] = [:]
    private var isQuitting = false
    private var isOpen = false

    init(store: Store, paths: AppPaths, engines: [any Engine], live: LiveBoard) {
        self.store = store; self.paths = paths; self.live = live
        self.engines = Dictionary(uniqueKeysWithValues: engines.map { ($0.id, $0) })
    }

    func setHandler(_ handler: any RunResultHandler) { self.handler = handler }

    // MARK: The queue

    func kick() {
        guard isOpen, !isQuitting else { return }
        let limit = store.appSettings().runsAtOnce
        guard let queue = try? store.runs(states: [.queued]) else { return }
        for run in queue where active.count + starting.count < limit {
            guard !starting.contains(run.id), active[run.id] == nil, pauses[run.engine] == nil else { continue }
            starting.insert(run.id)
            Task { await start(run) }
        }
    }

    private func start(_ queued: Run) async {
        var run = queued
        defer { starting.remove(run.id); kick() }
        guard let engine = engines[run.engine] else { return }
        let probe = await freshProbe(of: engine)
        if let problem = Self.problem(with: probe) {
            pause(run.engine, for: problem)
            return
        }
        guard await !engineIsPaused(run.engine), isStillQueued(run.id) else { return }
        do {
            run = try await prepareConversation(run, engine: engine)
            if run.stage == .investigate || run.stage == .change {
                run.codeState = await Git.codeState(of: URL(fileURLWithPath: run.spec.workingFolder))
            }
            // Saved before the process starts, so a crash can't leave a run nobody knows about.
            run.state = .starting
            run.startedAt = Date()
            run.engineVersion = probe.version
            try store.update(run)
            live.begin(run.id)
            let folder = paths.run(run.id)
            try AppPaths.makePrivateFolder(folder)
            let handle = try await engine.launch(run.spec, folder: folder, probe: probe)
            try begin(run, handle)
        } catch {
            live.end(run.id)
            await finish(run, .failed(error as? RunFailure ?? .other(error.localizedDescription)))
        }
    }

    private func begin(_ started: Run, _ handle: RunHandle) throws {
        var run = started
        run.state = .running
        run.pid = handle.process?.pid
        run.pidStartedAt = handle.process?.startedAt
        active[run.id] = handle
        try store.update(run)
        if stopRequested.contains(run.id) { handle.stop() }
        Task { await follow(run, handle) }
    }

    private func follow(_ started: Run, _ handle: RunHandle) async {
        let run = started
        for await event in handle.events {
            switch event {
            case .started(let conversation, _):
                if let session = run.sessionID { try? store.setExternalID(conversation, of: session) }
            case .activity(let text): live.activity(text, of: run.id)
            case .text(let text): live.append(text, to: run.id)
            case .planUsage(let usage): live.report(usage, of: run.engine)
            case .finished(let outcome):
                active[run.id] = nil
                await finish((try? store.run(run.id)) ?? run, outcome)
                live.end(run.id)
            }
        }
        kick()
    }

    private func finish(_ ended: Run, _ result: RunOutcome) async {
        var run = ended
        var outcome = result
        if case .answer(let text) = result, let problem = handler?.problem(with: text, of: run) {
            outcome = .failed(.badAnswer(problem))
        }
        run.endedAt = Date()
        let wasAsked = stopRequested.remove(run.id) != nil
        if case .stopped = outcome, isQuitting, !wasAsked {
            run.state = .interrupted
            try? store.update(run)
            return
        }
        if case .failed(let failure) = outcome {
            if failure.stopsWholeEngine {
                requeue(run)
                pause(run.engine, for: failure)
                return
            }
            if let next = await automaticRetry(of: run, after: failure) {
                run.state = .failed
                run.failure = failure
                do {
                    try store.write { try store.update(run); try store.insert(next) }
                    return
                } catch { /* Falls through, so the user hears about the failure. */ }
            }
        }
        await handler?.finish(run, outcome)
    }

    private func requeue(_ run: Run) {
        var again = run
        again.state = .queued
        again.pid = nil; again.pidStartedAt = nil; again.startedAt = nil; again.endedAt = nil
        if case .new = again.spec.conversation { again.spec.conversation = .new(newID()) }
        try? store.update(again)
    }

    private func isStillQueued(_ id: RowID) -> Bool { (try? store.run(id))?.state == .queued }

    // MARK: Conversations

    /// Makes sure the conversation exists before it's continued. If the engine has cleaned it up, the
    /// same work starts again from what the app has saved.
    private func prepareConversation(_ original: Run, engine: any Engine) async throws -> Run {
        var run = original
        switch run.spec.conversation {
        case .oneOff:
            return run
        case .new(let id):
            if let sessionID = run.sessionID { try store.setExternalID(id, of: sessionID) }
            return run
        case .resume(let id):
            // The id may have changed since this was queued: Codex picks its own.
            let known = try run.sessionID.flatMap { try store.session($0) }?.externalID ?? id
            if await engine.canResume(known) {
                run.spec.conversation = .resume(known)
                return run
            }
            return try startOver(run)
        }
    }

    private func startOver(_ original: Run) throws -> Run {
        var run = original
        let fresh = newID()
        run.spec.conversation = .new(fresh)
        run.spec.prompt = run.spec.rebuildPrompt ?? run.spec.prompt
        if let old = try run.sessionID.flatMap({ try store.session($0) }) {
            let session = EngineSession(id: newID(), ownerID: old.ownerID, engine: old.engine, externalID: fresh,
                                        purpose: old.purpose, workingFolder: old.workingFolder,
                                        replacesID: old.id, createdAt: Date())
            try store.insert(session)
            run.sessionID = session.id
        }
        return run
    }

    /// One more try, by itself, for problems that often go away. Continues the conversation when there is one.
    private func automaticRetry(of run: Run, after failure: RunFailure) async -> Run? {
        guard run.attempt < 2, let engine = engines[run.engine] else { return nil }
        let instruction: String
        switch failure {
        case .noAnswer: instruction = "Your last turn ended without the answer. Give the complete answer now, in the required form."
        case .badAnswer(let problem):
            instruction = "Your last answer couldn't be used: \(problem) Give the complete answer again, in the required form, with that fixed."
        case .turnLimit: instruction = "You ran out of turns. Finish with what you have now and give the complete answer."
        case .crashed, .conversationGone, .serviceBusy: instruction = "The last turn was cut off. Carry on and give the complete answer."
        default: return nil
        }
        var next = run
        next.id = newID(); next.attempt = run.attempt + 1; next.state = .queued; next.priority = run.priority + 1
        next.pid = nil; next.pidStartedAt = nil; next.result = nil; next.failure = nil
        next.queuedAt = Date(); next.startedAt = nil; next.endedAt = nil
        let conversation = (try? run.sessionID.flatMap { try store.session($0) })??.externalID
        let isSaved = if let conversation { await engine.canResume(conversation) } else { false }
        if isSaved, failure != .conversationGone, let conversation {
            next.spec.rebuildPrompt = run.spec.rebuildPrompt ?? run.spec.prompt
            next.spec.conversation = .resume(conversation)
            next.spec.prompt = instruction
        } else if case .oneOff = run.spec.conversation {
            // Nothing was saved, so it simply runs again.
        } else {
            guard let restarted = try? startOver(next) else { return nil }
            next = restarted
        }
        return next
    }

    // MARK: Engines

    func probe(_ engine: EngineID, fresh: Bool = true) async -> EngineProbe {
        guard let engine = engines[engine] else { return .missing }
        if fresh { probes[engine.id] = nil }
        return await freshProbe(of: engine)
    }

    private func freshProbe(of engine: any Engine) async -> EngineProbe {
        if let known = probes[engine.id], known.probe.isReady, Date().timeIntervalSince(known.at) < 20 { return known.probe }
        let probe = await engine.probe()
        probes[engine.id] = (probe, Date())
        return probe
    }

    static func problem(with probe: EngineProbe) -> RunFailure? {
        if probe.program == nil { return .notInstalled }
        if probe.fit == .tooOld { return .tooOld(probe.version ?? "") }
        switch probe.signIn {
        case .subscription: return nil
        case .signedOut: return .signedOut
        case .notSubscription(let method): return .notSubscription(method)
        case .unknown(let reason): return .cantConfirmSignIn(reason)
        }
    }

    private func engineIsPaused(_ engine: EngineID) async -> Bool { pauses[engine] != nil }

    /// Every waiting run would fail the same way, so the user gets one clear item and the rest wait.
    private func pause(_ engine: EngineID, for failure: RunFailure) {
        var until: Date?
        if case .planLimit(let resets) = failure { until = resets ?? Date().addingTimeInterval(1800) }
        pauses[engine] = .some(until)
        let words = Wording.engineProblem(failure, engine: engine)
        _ = try? store.open(AttentionItem(
            id: newID(), requestID: nil, meetingID: nil, projectID: nil, runID: nil, kind: .stuck,
            need: words.need, why: words.why, blocksWork: true,
            payload: (try? JSON.encode(EngineProblem(engine: engine, failure: failure, action: words.action))) ?? "{}",
            dedupeKey: "engine:\(engine.rawValue)", createdAt: Date(), notifiedAt: nil))
        if let until {
            Task {
                try? await Task.sleep(for: .seconds(max(5, until.timeIntervalSinceNow + 30)))
                if let current = pauses[engine], current == until { resume(engine) }
            }
        }
    }

    func resume(_ engine: EngineID) {
        pauses[engine] = nil
        probes[engine] = nil
        try? store.close(dedupeKey: "engine:\(engine.rawValue)")
        kick()
    }

    func engine(_ id: EngineID) -> (any Engine)? { engines[id] }

    // MARK: Stopping, quitting and coming back

    /// Stops one run because the user asked. Its result, if it still gives one, is dropped.
    func stop(_ id: RowID) {
        guard let run = try? store.run(id), run.state.isOpen else { return }
        if let handle = active[id] {
            stopRequested.insert(id)
            var stopping = run
            stopping.state = .stopping
            try? store.update(stopping)
            handle.stop()
        } else if starting.contains(id) {
            stopRequested.insert(id)
            var cancelled = run
            cancelled.state = .cancelled
            if run.state == .queued { try? store.update(cancelled) }
        } else {
            var cancelled = run
            cancelled.state = .cancelled
            cancelled.endedAt = Date()
            try? store.update(cancelled)
        }
    }

    var activeCount: Int { active.count + starting.count }

    /// Stops everything safely. The runs carry on at the next launch.
    func prepareToQuit() async {
        isQuitting = true
        for handle in active.values { handle.stop() }
        let deadline = Date().addingTimeInterval(12)
        while !active.isEmpty || !starting.isEmpty, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// Lets running work end, and starts nothing new.
    func finishThenStop() async {
        isQuitting = true
        while !active.isEmpty || !starting.isEmpty { try? await Task.sleep(for: .milliseconds(200)) }
    }

    /// Puts everything right after a restart, then opens the queue.
    func recover() async {
        for run in (try? store.runs(states: [.starting, .running, .stopping])) ?? [] {
            let mark = run.pid.map { ProcessMark(pid: $0, startedAt: run.pidStartedAt ?? 0) }
            if run.state != .stopping, let engine = engines[run.engine],
               let handle = await engine.reattach(run.spec, folder: paths.run(run.id), process: mark) {
                live.begin(run.id)
                try? begin(run, handle)
            } else {
                var ended = run
                ended.state = run.state == .stopping ? .cancelled : .interrupted
                ended.endedAt = Date()
                try? store.update(ended)
            }
        }
        for run in (try? store.runs(states: [.interrupted])) ?? [] { await continueInterrupted(run) }
        isOpen = true
        kick()
    }

    private func continueInterrupted(_ run: Run) async {
        guard let owner = run.ownerID, let newest = try? store.runs(of: owner).last, newest.id == run.id,
              isWaiting(for: run) else { return }
        var again = run
        again.attempt = max(0, run.attempt - 1)
        guard var next = await automaticRetry(of: again, after: .crashed("interrupted")) else { return }
        next.attempt = run.attempt
        try? store.insert(next)
    }

    private func isWaiting(for run: Run) -> Bool {
        guard let request = run.requestID else { return true }
        return (try? store.request(request))?.state.isWorking ?? false
    }
}

/// What an engine item carries, for the button that fixes it.
public struct EngineProblem: Codable, Sendable, Hashable {
    public var engine: EngineID
    public var failure: RunFailure
    /// A command to run in Terminal, when that's the fix.
    public var action: String?
}
