import Foundation

/// Takes the result of a run and decides what comes next.
protocol RunResultHandler: Sendable {
    /// What's wrong with an answer, in words the AI can act on. Nil when it can be used.
    func problem(with answer: String, of run: Run) -> String?
    /// Saves the result, the new state and the next step together.
    func finish(_ run: Run, _ outcome: RunOutcome) async
    /// Does the look-ups a queued run waits for, and gives it back with what they brought. Nil when it was stopped before that.
    func lookUp(for run: Run) async throws -> Run?
}

/// The queue. Owns every engine process: how many at once, in which order, and what happens to them when
/// the app quits or comes back.
///
/// Other work can slip in at every `await` here, so a run is looked at again after each one, right before
/// something is saved or started for it.
actor RunCenter {
    private struct Pause { var until: Date? }
    private enum Quitting { case no, whenDone, now }

    private let store: Store
    private let paths: AppPaths
    private let engines: [EngineID: any Engine]
    private let live: LiveBoard
    private var handler: (any RunResultHandler)?

    /// Runs with a process.
    private var active: [RowID: RunHandle] = [:]
    /// Runs on their way to one.
    private var starting: Set<RowID> = []
    /// Runs that wait for the database before their process starts.
    private var lookingUp: [RowID: Task<Run?, any Error>] = [:]
    /// Runs whose process has ended and whose result is being dealt with.
    private var settling: Set<RowID> = []
    private var stopRequested: Set<RowID> = []
    private var pauses: [EngineID: Pause] = [:]
    private var probes: [EngineID: (probe: EngineProbe, at: Date)] = [:]
    private var probing: [EngineID: Task<EngineProbe, Never>] = [:]
    private var quitting = Quitting.no
    private var isOpen = false
    /// The wait after a plan limit's reset time, so the first run isn't refused again.
    private var resetMargin = 30.0

    init(store: Store, paths: AppPaths, engines: [any Engine], live: LiveBoard) {
        self.store = store; self.paths = paths; self.live = live
        self.engines = Dictionary(uniqueKeysWithValues: engines.map { ($0.id, $0) })
    }

    func setHandler(_ handler: any RunResultHandler) { self.handler = handler }
    func setResetMargin(_ seconds: Double) { resetMargin = seconds }

    // MARK: The queue

    func kick() {
        guard isOpen, quitting == .no else { return }
        let limit = store.appSettings().runsAtOnce
        guard let queue = try? store.runs(states: [.queued]) else { return }
        for run in queue where active.count + starting.count < limit {
            guard !starting.contains(run.id), active[run.id] == nil, pauses[run.engine] == nil else { continue }
            starting.insert(run.id)
            Task { await start(run) }
        }
    }

    private func mayStart(_ run: Run) -> Bool {
        quitting == .no && pauses[run.engine] == nil && !stopRequested.contains(run.id) && saved(run.id)?.state == .queued
    }
    private func saved(_ id: RowID) -> Run? { (try? store.run(id)) ?? nil }

    private func start(_ queued: Run) async {
        defer {
            starting.remove(queued.id)
            if active[queued.id] == nil { stopRequested.remove(queued.id) }
            kick()
        }
        guard let engine = engines[queued.engine] else { return pause(queued.engine, for: .notInstalled) }
        let probe = await freshProbe(of: engine)
        if let problem = Self.problem(with: probe) {
            if mayStart(queued) { pause(queued.engine, for: problem) }
            return
        }
        guard mayStart(queued) else { return }
        var run = queued
        if run.spec.waitsForLookups == true, let handler {
            live.begin(run.id)
            let work = Task { try await handler.lookUp(for: queued) }
            lookingUp[run.id] = work
            let result = await work.result
            lookingUp[run.id] = nil
            if case .failure(let error) = result { return await settle(run, .failed(.other(error.localizedDescription))) }
            guard case .success(let ready?) = result, mayStart(ready) else { return live.end(run.id) }
            run = ready
        }
        let isSaved = await conversationIsSaved(for: run, engine)
        if run.stage == .investigate || run.stage == .change {
            run.codeState = await Git.codeState(of: URL(fileURLWithPath: run.spec.workingFolder))
        }
        guard mayStart(run) else { return }
        do {
            // Saved before the process starts, so a crash can't leave a run nobody knows about.
            run = try store.write {
                var ready = try prepareConversation(run, isSaved: isSaved)
                ready.state = .starting
                ready.startedAt = Date()
                ready.engineVersion = probe.version
                try store.update(ready)
                return ready
            }
            live.begin(run.id)
            let folder = paths.run(run.id)
            try AppPaths.makePrivateFolder(folder)
            try? FileManager.default.removeItem(at: folder.appendingPathComponent(processNote))
            begin(run, try await engine.launch(run.spec, folder: folder, probe: probe))
        } catch {
            await settle(run, .failed(error as? RunFailure ?? .other(error.localizedDescription)))
        }
    }

    private func begin(_ started: Run, _ handle: RunHandle) {
        var run = started
        let isUnwanted = stopRequested.contains(run.id)
        run.state = isUnwanted ? .stopping : .running
        run.pid = handle.process?.pid
        run.pidStartedAt = handle.process?.startedAt
        active[run.id] = handle
        // If this can't be saved, the note in the run's folder still leads to the process after a crash.
        try? store.update(run)
        if isUnwanted || quitting == .now { handle.stop() }
        Task { await follow(run, handle) }
    }

    private func follow(_ run: Run, _ handle: RunHandle) async {
        for await event in handle.events {
            switch event {
            case .started(let conversation, _):
                keep(conversation, of: run.id)
            case .activity(let text): live.activity(text, of: run.id)
            case .text(let text): live.append(text, to: run.id)
            case .planUsage(let usage): live.report(usage, of: run.engine)
            case .finished(let outcome):
                settling.insert(run.id)
                active[run.id] = nil
                await settle(saved(run.id) ?? run, outcome)
            }
        }
        kick()
    }

    /// Remembers the id the engine gave the conversation. One that was continued can come back under a new id, and then
    /// both are kept: the new one to go on with, the old one so that it's deleted too when the time comes.
    private func keep(_ conversation: String, of id: RowID) {
        guard var run = saved(id), let sessionID = run.sessionID, let old = (try? store.session(sessionID)) ?? nil,
              old.externalID != conversation else { return }
        guard case .resume = run.spec.conversation else {
            try? store.setExternalID(conversation, of: sessionID)
            return
        }
        let session = EngineSession(id: newID(), ownerID: old.ownerID, engine: old.engine, externalID: conversation, purpose: old.purpose,
                                    workingFolder: old.workingFolder, replacesID: old.id, createdAt: Date())
        run.sessionID = session.id
        try? store.write {
            try store.insert(session)
            try store.update(run)
        }
    }

    /// Decides what a result means for the queue. Most go on to the part of the app that asked for the run.
    private func settle(_ ended: Run, _ result: RunOutcome) async {
        settling.insert(ended.id)
        defer {
            settling.remove(ended.id)
            stopRequested.remove(ended.id)
            live.end(ended.id)
        }
        var run = ended, outcome = result
        run.endedAt = Date()
        if case .answer(let text) = result, let problem = handler?.problem(with: text, of: run) {
            outcome = .failed(.badAnswer(problem))
        }
        let isSaved = if case .failed(let failure) = outcome, run.attempt < 2, Self.instruction(after: failure) != nil,
                         let engine = engines[run.engine] { await conversationIsSaved(for: run, engine) } else { false }

        if case .failed = outcome, stopRequested.contains(run.id) || !isWanted(run) { outcome = .stopped }
        if case .stopped = outcome, quitting == .now, !stopRequested.contains(run.id), isWanted(run) {
            run.state = .interrupted
            if (try? store.update(run)) != nil { return }
        }
        if case .failed(let failure) = outcome {
            if failure.stopsWholeEngine {
                if requeue(run) { return pause(run.engine, for: failure) }
            } else if tryOnceMore(run, after: failure, isSaved: isSaved) {
                return
            }
        }
        await handler?.finish(run, outcome)
    }

    /// Puts a run that was cut off back in the queue. Its conversation is carried on if it was saved.
    private func requeue(_ run: Run) -> Bool {
        var again = run
        again.state = .queued
        again.pid = nil; again.pidStartedAt = nil; again.startedAt = nil; again.endedAt = nil
        return (try? store.update(again)) != nil
    }

    /// True while something still waits for this run's result.
    private func isWanted(_ run: Run) -> Bool {
        if let id = run.requestID { return ((try? store.request(id)) ?? nil)?.state.isWorking ?? false }
        if let id = run.chatID { return ((try? store.chat(id)) ?? nil) != nil }
        if let id = run.meetingID { return ((try? store.meeting(id)) ?? nil) != nil }
        return run.projectID.map { ((try? store.project($0)) ?? nil) != nil } ?? false
    }

    // MARK: Conversations

    /// The id the engine knows the conversation by. Codex picks its own, so the saved one counts.
    private func knownConversation(of run: Run) -> String? {
        let saved = run.sessionID.flatMap { ((try? store.session($0)) ?? nil)?.externalID }
        switch run.spec.conversation {
        case .oneOff: return nil
        case .new(let id), .resume(let id): return saved ?? id
        }
    }
    private func conversationIsSaved(for run: Run, _ engine: any Engine) async -> Bool {
        guard let id = knownConversation(of: run) else { return false }
        return await engine.canResume(id)
    }

    /// Makes sure a conversation exists before it's continued, and isn't started twice. If the engine has
    /// cleaned it up, the same work starts again from what the app has saved.
    private func prepareConversation(_ original: Run, isSaved: Bool) throws -> Run {
        var run = original
        let known = knownConversation(of: run)
        switch run.spec.conversation {
        case .oneOff: return run
        case .new(let id):
            guard isSaved, let known else {
                if let session = run.sessionID { try store.setExternalID(id, of: session) }
                return run
            }
            // It was cut off before, by a quit or a plan limit, and holds the whole task.
            run.spec.rebuildPrompt = run.spec.rebuildPrompt ?? run.spec.prompt
            run.spec.prompt = run.spec.promptToCarryOn
            run.spec.conversation = .resume(known)
        case .resume(let id):
            guard isSaved else { return try startOver(run) }
            run.spec.conversation = .resume(known ?? id)
        }
        return run
    }

    private func startOver(_ original: Run) throws -> Run {
        var run = original
        let fresh = newID()
        run.spec.conversation = .new(fresh)
        run.spec.prompt = run.spec.rebuildPrompt ?? run.spec.prompt
        if let old = try run.sessionID.flatMap({ try store.session($0) }) {
            let session = EngineSession(id: newID(), ownerID: old.ownerID, engine: old.engine, externalID: fresh,
                                        purpose: old.purpose, workingFolder: run.spec.workingFolder,
                                        replacesID: old.id, createdAt: Date())
            try store.insert(session)
            run.sessionID = session.id
        }
        return run
    }

    /// What to say on a second try. Nil when another try wouldn't help.
    private static func instruction(after failure: RunFailure) -> String? {
        switch failure {
        case .noAnswer: "Your last turn ended without the answer. Give the complete answer now, in the required form."
        case .badAnswer(let problem):
            "Your last answer couldn't be used: \(problem) Give the complete answer again, in the required form, with that fixed."
        case .turnLimit: "You ran out of turns. Finish with what you have now and give the complete answer."
        case .timedOut: "You ran out of time. Finish with what you have now and give the complete answer."
        case .crashed, .conversationGone, .serviceBusy: RunSpec.carryOn
        default: nil
        }
    }

    /// One more try, by itself, for problems that often go away. Continues the conversation when there is one.
    private func tryOnceMore(_ run: Run, after failure: RunFailure, isSaved: Bool) -> Bool {
        // An account or an organization can be without the small model that some steps ask for. The user's own always works.
        let dropsModel = if case .other = failure { run.spec.model != nil } else { false }
        guard run.attempt < 2, let instruction = Self.instruction(after: failure) ?? (dropsModel ? RunSpec.carryOn : nil) else { return false }
        var ended = run
        ended.state = .failed
        ended.failure = failure
        var next = run
        next.id = newID(); next.attempt = run.attempt + 1; next.state = .queued; next.priority = run.priority + 1
        next.pid = nil; next.pidStartedAt = nil; next.result = nil; next.failure = nil
        next.queuedAt = Date(); next.startedAt = nil; next.endedAt = nil
        if dropsModel { next.spec.model = nil }
        do {
            try store.write {
                if isSaved, failure != .conversationGone, let known = knownConversation(of: run) {
                    next.spec.rebuildPrompt = run.spec.rebuildPrompt ?? run.spec.prompt
                    next.spec.conversation = .resume(known)
                    next.spec.prompt = instruction == RunSpec.carryOn ? run.spec.promptToCarryOn : instruction
                } else {
                    if run.spec.conversation != .oneOff { next = try startOver(next) }
                    if case .badAnswer(let problem) = failure {
                        next.spec.prompt += "\n\n# Note\nAn earlier answer to this couldn't be used: \(problem)"
                    }
                }
                try store.update(ended)
                try store.insert(next)
            }
            return true
        } catch {
            // The user hears about the failure instead.
            return false
        }
    }

    // MARK: Engines

    func probe(_ engine: EngineID, fresh: Bool = true) async -> EngineProbe {
        guard let engine = engines[engine] else { return .missing }
        if fresh { forgetProbe(of: engine.id) }
        return await freshProbe(of: engine)
    }

    private func forgetProbe(of engine: EngineID) {
        probes[engine] = nil
        probing[engine] = nil
    }

    /// Several runs that start together share one look.
    private func freshProbe(of engine: any Engine) async -> EngineProbe {
        if let known = probes[engine.id], known.probe.isReady, Date().timeIntervalSince(known.at) < 20 { return known.probe }
        if let running = probing[engine.id] { return await running.value }
        let task = Task { await engine.probe() }
        probing[engine.id] = task
        let probe = await task.value
        // Unless someone asked for a newer look in the meantime.
        if probing[engine.id] == task {
            probing[engine.id] = nil
            probes[engine.id] = (probe, Date())
        }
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

    private static func itemKey(_ engine: EngineID) -> String { "engine:\(engine.rawValue)" }

    /// Every waiting run would fail the same way, so the user gets one clear item and the rest wait.
    private func pause(_ engine: EngineID, for failure: RunFailure) {
        var until: Date?
        if case .planLimit(let resets) = failure { until = resets ?? Date().addingTimeInterval(1800) }
        let words = Wording.engineProblem(failure, engine: engine)
        _ = try? store.open(AttentionItem(
            id: newID(), requestID: nil, meetingID: nil, projectID: nil, runID: nil, kind: .stuck,
            need: words.need, why: words.why, blocksWork: true,
            payload: (try? JSON.encode(EngineProblem(engine: engine, failure: failure, action: words.action))) ?? "{}",
            dedupeKey: Self.itemKey(engine), createdAt: Date(), notifiedAt: nil))
        hold(engine, until: until)
    }

    private func hold(_ engine: EngineID, until: Date?) {
        pauses[engine] = Pause(until: until)
        probes[engine] = nil
        guard let until else { return }
        let wait = max(0, until.timeIntervalSinceNow) + resetMargin
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(wait))
            await self?.resume(engine, ifPausedUntil: until)
        }
    }
    private func resume(_ engine: EngineID, ifPausedUntil until: Date) {
        if let pause = pauses[engine], pause.until == until { resume(engine) }
    }

    func resume(_ engine: EngineID) {
        pauses[engine] = nil
        forgetProbe(of: engine)
        try? store.close(dedupeKey: Self.itemKey(engine))
        kick()
    }

    func engine(_ id: EngineID) -> (any Engine)? { engines[id] }

    // MARK: Stopping, quitting and coming back

    /// Stops one run because the user asked. Its result, if it still gives one, is dropped.
    func stop(_ id: RowID) async {
        guard let run = saved(id), run.state.isOpen else { return }
        stopRequested.insert(id)
        lookingUp[id]?.cancel()
        if let handle = active[id] {
            var stopping = run
            stopping.state = .stopping
            try? store.update(stopping)
            handle.stop()
        } else if settling.contains(id) || (starting.contains(id) && run.state != .queued) {
            // It ends by itself. The request to stop is looked at when it does.
        } else {
            // Still in the queue, or left from before a restart.
            if let left = mark(of: run), ChildProcess.isRunning(left) { ChildProcess.kill(left) }
            var ended = run
            ended.endedAt = Date()
            ended.state = .cancelled
            try? store.update(ended)
            await handler?.finish(ended, .stopped)
            if !starting.contains(id) { stopRequested.remove(id) }
        }
    }

    /// Stops a run and comes back once its process is gone and its result is dealt with.
    func stopAndWait(_ id: RowID) async {
        await stop(id)
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline, active[id] != nil || settling.contains(id)
            || (starting.contains(id) && saved(id)?.state.isOpen == true) {
            try? await Task.sleep(for: .milliseconds(20))
        }
    }

    var activeCount: Int { active.count + starting.count + settling.count }

    /// Stops everything safely. The runs carry on at the next launch.
    func prepareToQuit() async {
        quitting = .now
        for handle in active.values { handle.stop() }
        for work in lookingUp.values { work.cancel() }
        let deadline = Date().addingTimeInterval(12)
        while activeCount > 0, Date() < deadline { try? await Task.sleep(for: .milliseconds(50)) }
    }

    /// Lets running work end, and starts nothing new.
    func finishThenStop() async {
        if quitting == .no { quitting = .whenDone }
        while activeCount > 0 { try? await Task.sleep(for: .milliseconds(100)) }
    }

    /// Puts everything right after a restart, then opens the queue.
    func recover() async {
        restorePauses()
        for run in (try? store.runs(states: [.starting, .running, .stopping, .interrupted])) ?? [] {
            let left = mark(of: run)
            if run.state != .stopping, isWanted(run) {
                if run.state != .interrupted, let engine = engines[run.engine],
                   let handle = await engine.reattach(run.spec, folder: paths.run(run.id), process: left) {
                    live.begin(run.id, at: run.startedAt ?? Date())
                    begin(run, handle)
                } else {
                    _ = requeue(run)
                }
            } else {
                if let left, ChildProcess.isRunning(left) { ChildProcess.kill(left) }
                await handler?.finish(run, .stopped)
            }
        }
        isOpen = true
        kick()
    }

    private func mark(of run: Run) -> ProcessMark? {
        if let pid = run.pid { return ProcessMark(pid: pid, startedAt: run.pidStartedAt ?? 0) }
        // The app ended between starting the process and saving which one it was.
        return run.state == .starting ? ChildProcess.mark(from: paths.run(run.id).appendingPathComponent(processNote)) : nil
    }

    /// A plan limit outlasts a restart. Any other problem is looked at again when a run needs the engine.
    private func restorePauses() {
        for item in (try? store.attention()) ?? [] where item.dedupeKey.hasPrefix("engine:") {
            if let problem = try? JSON.decode(EngineProblem.self, from: item.payload),
               case .planLimit(let resets?) = problem.failure, resets > Date() {
                hold(problem.engine, until: resets)
            } else {
                try? store.close(item.id)
            }
        }
    }
}

/// What an engine item carries, for the button that fixes it.
public struct EngineProblem: Codable, Sendable, Hashable {
    public var engine: EngineID
    public var failure: RunFailure
    /// A command to run in Terminal, when that's the fix.
    public var action: String?
}
