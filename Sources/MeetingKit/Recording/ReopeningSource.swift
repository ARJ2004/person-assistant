import Foundation

/// Keeps a capture going through device changes: it opens it again when a device changes, when
/// opening fails, when audio stops arriving, and when it has only ever been plain zeros.
final class ReopeningSource: AudioSource, @unchecked Sendable {
    struct Timing {
        /// Devices settle in a few steps when headphones connect, so wait for the last one.
        var settle: TimeInterval = 0.4
        /// No audio at all for this long means the device is stuck.
        var stall: TimeInterval = 4
        var firstRetry: TimeInterval = 1
        var longestRetry: TimeInterval = 15
        /// Only zeros since the start for this long can mean that the permission was off when the
        /// device was opened. Nothing is lost by opening it again, and by now it may be on.
        var unheard: TimeInterval?
        var longestUnheard: TimeInterval = 120
    }

    private let capture: AudioCapture
    private let timing: Timing
    private let queue: DispatchQueue
    // Everything below is only touched on the queue, apart from the gate.
    private var handler: (@Sendable (AudioSourceEvent) -> Void)?
    private var isLost = false
    private var retryDelay: TimeInterval
    private var reopening: DispatchWorkItem?
    private var stallTimer: DispatchSourceTimer?
    private var unheardDelay: TimeInterval
    private let gate = Gate()

    /// Decides whether events are still wanted. A stopped or replaced capture has an old number.
    private final class Gate: @unchecked Sendable {
        private let lock = NSLock()
        private var current = 0
        private var isClosedForGood = false
        private var lastAudio: TimeInterval = 0
        private var openedAt: TimeInterval = 0
        private var hasHeardSound = false

        /// Gives nil after a stop.
        func open() -> Int? {
            lock.withLock {
                guard !isClosedForGood else { return nil }
                current += 1
                lastAudio = ProcessInfo.processInfo.systemUptime
                openedAt = lastAudio
                return current
            }
        }

        func close(forGood: Bool = false) {
            lock.withLock {
                current += 1
                if forGood { isClosedForGood = true }
            }
        }

        /// Holding the lock while the block runs means nothing slips through after `close`.
        func pass(_ number: Int, _ body: () -> Void) {
            lock.withLock {
                guard number == current else { return }
                lastAudio = ProcessInfo.processInfo.systemUptime
                body()
            }
        }

        func heard(_ chunk: AudioChunk) {
            lock.withLock { if !hasHeardSound, chunk.hasSound { hasHeardSound = true } }
        }

        /// How long this opening has given nothing but zeros. Nil once there was ever any sound.
        var unheardFor: TimeInterval? {
            lock.withLock { hasHeardSound ? nil : ProcessInfo.processInfo.systemUptime - openedAt }
        }

        var quietFor: TimeInterval {
            lock.withLock { ProcessInfo.processInfo.systemUptime - lastAudio }
        }
    }

    init(_ capture: AudioCapture, name: String, timing: Timing = Timing()) {
        self.capture = capture
        self.timing = timing
        retryDelay = timing.firstRetry
        unheardDelay = timing.unheard ?? 0
        queue = DispatchQueue(label: "MeetingKit.source.\(name)", qos: .userInitiated)
        capture.onDeviceChange = { [weak self] in self?.deviceChanged() }
    }

    func start(_ handler: @escaping @Sendable (AudioSourceEvent) -> Void) {
        queue.async { [self] in
            guard self.handler == nil else { return }
            self.handler = handler
            retryDelay = timing.firstRetry
            open()
            watchForStalls()
        }
    }

    /// Doesn't wait for the device: the first use of the call's sound can hold the queue for as long
    /// as macOS's permission question is open. The device is let go of when that call returns.
    func stop() {
        gate.close(forGood: true)
        queue.async { [self] in
            handler = nil
            reopening?.cancel()
            reopening = nil
            stallTimer?.cancel()
            stallTimer = nil
            capture.close()
        }
    }

    private func deviceChanged() {
        queue.async { [weak self] in
            guard let self, handler != nil else { return }
            reopen(after: timing.settle)
        }
    }

    private func reopen(after delay: TimeInterval) {
        reopening?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, handler != nil else { return }
            reopening = nil
            gate.close()
            capture.close()
            open()
        }
        reopening = work
        queue.asyncAfter(deadline: .now() + delay, execute: work)
    }

    private func open() {
        guard let handler, let number = gate.open() else { return }
        let gate = gate
        do {
            try capture.open { chunk in
                gate.heard(chunk)
                gate.pass(number) { handler(.audio(chunk)) }
            }
            isLost = false
            gate.pass(number) { handler(.started) }
        } catch {
            gate.pass(number) { handler(.lost(error.localizedDescription)) }
            gate.close()
            capture.close()
            isLost = true
            reopen(after: retryDelay)
            retryDelay = min(retryDelay * 2, timing.longestRetry)
        }
    }

    private func watchForStalls() {
        let timer = DispatchSource.makeTimerSource(queue: queue)
        let step = max(0.02, timing.stall / 4)
        timer.schedule(deadline: .now() + step, repeating: step)
        timer.setEventHandler { [weak self] in self?.checkForStall() }
        timer.resume()
        stallTimer = timer
    }

    private func checkForStall() {
        guard handler != nil, !isLost, reopening == nil else { return }
        let quiet = gate.quietFor
        if quiet < timing.stall / 2 { retryDelay = timing.firstRetry }
        if quiet >= max(timing.stall, retryDelay) {
            // Wait longer each time, in case this device just doesn't send anything.
            retryDelay = min(max(retryDelay, timing.stall) * 2, max(timing.longestRetry, timing.stall))
            reopen(after: 0)
        } else if timing.unheard != nil, let unheard = gate.unheardFor, unheard >= unheardDelay {
            unheardDelay = min(unheardDelay * 2, timing.longestUnheard)
            reopen(after: 0)
        }
    }
}
