import Foundation

/// Follows an output file as it grows and turns its lines into events.
struct StreamFollower: Sendable {
    let output: URL
    let errors: URL
    let timeout: Double
    let quietTimeout: Double
    let isRunning: @Sendable () -> Bool
    let exitCode: @Sendable () -> Int32?
    let wasStopped: @Sendable () -> Bool
    /// Asks the process to stop.
    let stop: @Sendable () -> Void
    /// Ends the process at once, for a run that turns out to have more than it was given.
    let kill: @Sendable () -> Void

    /// How long a process may stay after it has given its result.
    private static let goodbye = 10.0

    /// `makeReader` gives something that handles one line at a time. It returns the outcome once the engine has
    /// said how the run ended. The last event comes only after the process has ended, so its slot is free.
    func follow(makeReader: @escaping @Sendable () -> any StreamReader) -> AsyncStream<RunEvent> {
        AsyncStream { continuation in
            let task = Task.detached(priority: .utility) {
                var reader = makeReader()
                var pending = Data()
                var offset: UInt64 = 0
                // This clock pauses while the Mac sleeps, so closing the lid doesn't fail a run.
                let clock = SuspendingClock()
                let began = clock.now
                var lastSign = began
                var result: RunOutcome?
                var hasTimedOut = false, isUnsafe = false, isLeaving = false

                func handle(_ line: Data) {
                    for event in reader.read(line) {
                        guard case .finished(let outcome) = event else {
                            continuation.yield(event)
                            continue
                        }
                        // Nothing an unsafe run says afterwards can make it safe.
                        if isUnsafe { continue }
                        result = outcome
                        if case .failed(.unsafeTools) = outcome {
                            isUnsafe = true
                            kill()
                        }
                    }
                }
                func drain() {
                    guard let file = try? FileHandle(forReadingFrom: output) else { return }
                    defer { try? file.close() }
                    try? file.seek(toOffset: offset)
                    guard let data = try? file.readToEnd(), !data.isEmpty else { return }
                    offset += UInt64(data.count)
                    pending.append(data)
                    lastSign = clock.now
                    var start = pending.startIndex
                    while let end = pending[start...].firstIndex(of: 0x0A) {
                        handle(Data(pending[start..<end]))
                        start = pending.index(after: end)
                    }
                    pending = Data(pending[start...])
                }

                while !Task.isCancelled {
                    // Asked before the last read, so nothing it wrote is missed.
                    let isAlive = isRunning()
                    drain()
                    guard isAlive else { break }
                    let now = clock.now
                    if result == nil, !hasTimedOut, began.duration(to: now) > .seconds(timeout)
                        || lastSign.duration(to: now) > .seconds(quietTimeout) {
                        hasTimedOut = true
                        stop()
                    }
                    if result != nil, !isLeaving, lastSign.duration(to: now) > .seconds(Self.goodbye) {
                        isLeaving = true
                        stop()
                    }
                    try? await Task.sleep(for: .milliseconds(result == nil ? 80 : 20))
                }
                if !pending.isEmpty { handle(pending) }

                let outcome: RunOutcome
                if let result, case .answer = result {
                    outcome = result
                } else if wasStopped() {
                    outcome = .stopped
                } else if hasTimedOut && !isUnsafe {
                    outcome = .failed(.timedOut)
                } else if let result {
                    outcome = result
                } else {
                    let text = (try? String(contentsOf: errors, encoding: .utf8)) ?? ""
                    outcome = .failed(reader.failure(errors: text, exitCode: exitCode()))
                }
                continuation.yield(.finished(outcome))
                continuation.finish()
            }
            continuation.onTermination = { reason in if case .cancelled = reason { task.cancel() } }
        }
    }
}

extension StreamFollower {
    /// True when the saved output already holds one of these, so a run that ended while nobody watched has a result.
    static func hasLine(with marks: [String], in folder: URL) -> Bool {
        guard let data = try? Data(contentsOf: folder.appendingPathComponent("stream.jsonl"), options: .mappedIfSafe) else { return false }
        return marks.contains { data.range(of: Data($0.utf8)) != nil }
    }
}

/// The file in a run's folder that says which process belongs to it.
let processNote = "process"

/// Reads one engine's stream, a line at a time.
protocol StreamReader: Sendable {
    mutating func read(_ line: Data) -> [RunEvent]
    /// Why a run ended without a result.
    func failure(errors: String, exitCode: Int32?) -> RunFailure
}

/// A flag set once from any thread.
final class Flag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}
