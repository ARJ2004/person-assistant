import Foundation

/// What's happening right now in one run. Kept in memory only.
public struct LiveRun: Sendable, Hashable {
    public var activity: String
    /// The chat answer so far.
    public var text: String
    public var startedAt: Date
    public init(activity: String, text: String, startedAt: Date) {
        self.activity = activity; self.text = text; self.startedAt = startedAt
    }
}

public enum EnginePause: Sendable, Hashable {
    case problem(RunFailure)
    case until(Date?)
}

/// The latest word on each run and engine, for the screens.
public final class LiveBoard: @unchecked Sendable {
    private let lock = NSLock()
    private var runs: [RowID: LiveRun] = [:]
    private var usage: [EngineID: PlanUsage] = [:]
    private var observer: (@Sendable () -> Void)?

    public func observe(_ action: @escaping @Sendable () -> Void) { lock.withLock { observer = action } }
    public func snapshot() -> [RowID: LiveRun] { lock.withLock { runs } }
    public func planUsage(of engine: EngineID) -> PlanUsage? { lock.withLock { usage[engine] } }

    func begin(_ run: RowID, at start: Date = Date()) {
        change { $0.runs[run] = LiveRun(activity: "Getting started", text: "", startedAt: start) }
    }
    func end(_ run: RowID) { change { $0.runs[run] = nil } }
    func activity(_ text: String, of run: RowID) { change { $0.runs[run]?.activity = text } }
    func append(_ text: String, to run: RowID) {
        change {
            guard var live = $0.runs[run] else { return }
            live.text = live.text.isEmpty ? String(text.drop { $0.isWhitespace }) : live.text + text
            live.activity = "Writing the answer"
            $0.runs[run] = live
        }
    }
    func report(_ usage: PlanUsage, of engine: EngineID) { change { $0.usage[engine] = usage } }

    private func change(_ body: (LiveBoard) -> Void) {
        let action = lock.withLock { () -> (@Sendable () -> Void)? in body(self); return observer }
        action?()
    }
}
