import Foundation

/// Follows an output file as it grows and turns its lines into events.
struct StreamFollower: Sendable {
    let output: URL
    let errors: URL
    let mark: ProcessMark?
    let timeout: Double
    let quietTimeout: Double
    let isRunning: @Sendable () -> Bool
    let exitCode: @Sendable () -> Int32?
    let wasStopped: @Sendable () -> Bool

    /// `read` handles one line. It returns the outcome once the engine has said how the run ended.
    func follow(stop: @escaping @Sendable () -> Void,
                makeReader: @escaping @Sendable () -> any StreamReader) -> AsyncStream<RunEvent> {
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
                var failure: RunFailure?

                func drain() {
                    guard let handle = try? FileHandle(forReadingFrom: output) else { return }
                    defer { try? handle.close() }
                    try? handle.seek(toOffset: offset)
                    guard let data = try? handle.readToEnd(), !data.isEmpty else { return }
                    offset += UInt64(data.count)
                    pending.append(data)
                    lastSign = clock.now
                    while let end = pending.firstIndex(of: 0x0A) {
                        let line = pending[pending.startIndex..<end]
                        pending = Data(pending[pending.index(after: end)...])
                        for event in reader.read(Data(line)) {
                            if case .finished(let outcome) = event {
                                result = outcome
                                if case .failed(.unsafeTools) = outcome { failure = .unsafeTools([]); stop() }
                            } else {
                                continuation.yield(event)
                            }
                        }
                    }
                }

                while true {
                    let alive = isRunning()
                    drain()
                    if !alive { drain(); break }
                    if case .failed(.unsafeTools)? = result { break }
                    let now = clock.now
                    if failure == nil, began.duration(to: now) > .seconds(timeout)
                        || lastSign.duration(to: now) > .seconds(quietTimeout) {
                        failure = .timedOut
                        stop()
                    }
                    try? await Task.sleep(for: .milliseconds(result == nil ? 80 : 20))
                }
                if !pending.isEmpty {
                    for case .finished(let outcome) in reader.read(pending) { result = outcome }
                }

                let outcome: RunOutcome
                if let result, case .answer = result {
                    outcome = result
                } else if wasStopped() {
                    outcome = .stopped
                } else if failure == .timedOut {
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
