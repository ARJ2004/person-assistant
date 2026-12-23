import Foundation

/// The commands and checks that are running for changes, so they can be stopped with their request or the app.
/// Each change has at most one set of them at a time.
final class CheckRunner: @unchecked Sendable {
    private let lock = NSLock()
    private var tasks: [RowID: (number: Int, task: Task<Void, Never>)] = [:]
    private var started = 0
    private var isClosed = false

    var count: Int { lock.withLock { tasks.count } }
    var takesWork: Bool { lock.withLock { !isClosed } }
    func isRunning(_ change: RowID) -> Bool { lock.withLock { tasks[change] != nil } }

    /// False when the app is about to quit.
    func start(_ change: RowID, _ work: @escaping @Sendable () async -> Void) -> Bool {
        lock.withLock {
            guard !isClosed else { return false }
            started += 1
            let number = started, before = tasks[change]?.task
            tasks[change] = (number, Task.detached {
                await before?.value
                await work()
                self.remove(change, number)
            })
            return true
        }
    }
    private func remove(_ change: RowID, _ number: Int) {
        lock.withLock { if tasks[change]?.number == number { tasks[change] = nil } }
    }

    /// Stops them and comes back once their processes are gone.
    func stop(_ change: RowID) async {
        let task = lock.withLock { tasks[change]?.task }
        task?.cancel()
        await task?.value
    }

    /// Starts nothing new from here on. What's running is stopped, or left to end.
    func close(stopping: Bool) async {
        let running = lock.withLock {
            isClosed = true
            return tasks.values.map(\.task)
        }
        if stopping { for task in running { task.cancel() } }
        for task in running { await task.value }
    }
}
