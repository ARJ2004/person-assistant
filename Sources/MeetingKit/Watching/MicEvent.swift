import Foundation

/// An app that is using the microphone.
public struct MicApp: Sendable, Hashable {
    /// The name the user knows, such as "Google Chrome", also when a helper process does the work.
    public let name: String
    public let bundleID: String
    public let pid: pid_t

    public init(name: String, bundleID: String, pid: pid_t) {
        self.name = name
        self.bundleID = bundleID
        self.pid = pid
    }
}

public enum MicEvent: Sendable, Equatable {
    case started(MicApp)
    case stopped(MicApp)
}

/// Turns the flicker of apps opening and closing the microphone into steady events.
struct MicDebouncer {
    let startDelay: TimeInterval
    let stopDelay: TimeInterval

    private struct Entry {
        var app: MicApp
        var isReported = false
        /// When the app changed to its present state.
        var since: TimeInterval
        var isUsing = true
    }

    private var entries: [String: Entry] = [:]

    init(startDelay: TimeInterval = 2, stopDelay: TimeInterval = 6) {
        self.startDelay = startDelay
        self.stopDelay = stopDelay
    }

    /// Takes the apps using the microphone right now and gives what is worth telling.
    mutating func update(using apps: [MicApp], at time: TimeInterval) -> [MicEvent] {
        var events: [MicEvent] = []
        // One app can use the microphone from several processes at once.
        let current = Dictionary(apps.map { ($0.bundleID, $0) }, uniquingKeysWith: { first, _ in first })

        for (id, app) in current {
            guard var entry = entries[id] else {
                entries[id] = Entry(app: app, since: time)
                continue
            }
            if !entry.isUsing {
                entry.isUsing = true
                entry.since = time
            }
            entries[id] = entry
        }

        for (id, var entry) in entries.sorted(by: { $0.key < $1.key }) {
            if current[id] == nil, entry.isUsing {
                entry.isUsing = false
                entry.since = time
            }
            let lasted = time - entry.since
            if entry.isUsing, !entry.isReported, lasted >= startDelay {
                entry.isReported = true
                events.append(.started(entry.app))
            } else if !entry.isUsing, entry.isReported, lasted >= stopDelay {
                events.append(.stopped(entry.app))
                entries[id] = nil
                continue
            } else if !entry.isUsing, !entry.isReported {
                entries[id] = nil
                continue
            }
            entries[id] = entry
        }
        return events
    }

    /// Seconds until a waiting change is due, or nil when nothing is waiting.
    func nextCheck(after time: TimeInterval) -> TimeInterval? {
        entries.values.compactMap { entry -> TimeInterval? in
            if entry.isUsing, !entry.isReported { return entry.since + startDelay - time }
            if !entry.isUsing, entry.isReported { return entry.since + stopDelay - time }
            return nil
        }.min().map { max(0, $0) }
    }
}
