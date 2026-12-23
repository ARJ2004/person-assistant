import Foundation

/// Seconds of recording time: it stands still while the recording is paused.
final class RecordingClock: @unchecked Sendable {
    private let now: @Sendable () -> TimeInterval
    private let lock = NSLock()
    private var counted: TimeInterval = 0
    private var runningSince: TimeInterval?

    init(now: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) {
        self.now = now
    }

    var elapsed: TimeInterval {
        lock.withLock { counted + (runningSince.map { now() - $0 } ?? 0) }
    }

    func start() {
        lock.withLock { if runningSince == nil { runningSince = now() } }
    }

    func pause() {
        lock.withLock {
            guard let since = runningSince else { return }
            counted += now() - since
            runningSince = nil
        }
    }
}
