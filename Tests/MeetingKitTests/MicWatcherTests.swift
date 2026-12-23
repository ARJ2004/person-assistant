import CoreAudio
import XCTest
@testable import MeetingKit

final class MicWatcherTests: XCTestCase {
    private let zoom = MicApp(name: "Zoom", bundleID: "us.zoom.xos", pid: 10)
    private let chrome = MicApp(name: "Google Chrome", bundleID: "com.google.Chrome", pid: 11)

    func testBriefUseIsNotReported() {
        var debouncer = MicDebouncer()
        XCTAssertEqual(debouncer.update(using: [zoom], at: 0), [])
        XCTAssertEqual(debouncer.update(using: [zoom], at: 1.9), [])
        XCTAssertEqual(debouncer.update(using: [], at: 1.95), [])
        XCTAssertEqual(debouncer.update(using: [zoom], at: 3), [])
        XCTAssertEqual(debouncer.update(using: [zoom], at: 4.9), [])
        XCTAssertEqual(debouncer.update(using: [zoom], at: 5), [.started(zoom)])
        XCTAssertEqual(debouncer.update(using: [zoom], at: 6), [])
    }

    func testAShortBreakDoesNotEndTheCall() {
        var debouncer = MicDebouncer()
        _ = debouncer.update(using: [zoom], at: 0)
        XCTAssertEqual(debouncer.update(using: [zoom], at: 2), [.started(zoom)])
        XCTAssertEqual(debouncer.update(using: [], at: 10), [])
        XCTAssertEqual(debouncer.update(using: [], at: 15.9), [])
        XCTAssertEqual(debouncer.update(using: [zoom], at: 15.95), [])
        XCTAssertEqual(debouncer.update(using: [], at: 20), [])
        XCTAssertEqual(debouncer.update(using: [], at: 26), [.stopped(zoom)])
        XCTAssertEqual(debouncer.update(using: [], at: 40), [])
    }

    func testAppsAreFollowedSeparately() {
        var debouncer = MicDebouncer()
        _ = debouncer.update(using: [zoom], at: 0)
        XCTAssertEqual(debouncer.update(using: [zoom, chrome], at: 2), [.started(zoom)])
        XCTAssertEqual(debouncer.update(using: [chrome], at: 4), [.started(chrome)])
        XCTAssertEqual(debouncer.update(using: [chrome], at: 10), [.stopped(zoom)])
    }

    func testHelpersOfOneAppCountAsOne() {
        var debouncer = MicDebouncer()
        let helper = MicApp(name: chrome.name, bundleID: chrome.bundleID, pid: 99)
        _ = debouncer.update(using: [chrome, helper], at: 0)
        XCTAssertEqual(debouncer.update(using: [helper], at: 2), [.started(chrome)])
    }

    func testKnowsWhenToLookAgain() {
        var debouncer = MicDebouncer()
        XCTAssertNil(debouncer.nextCheck(after: 0))
        _ = debouncer.update(using: [zoom], at: 0)
        XCTAssertEqual(debouncer.nextCheck(after: 0.5) ?? 0, 1.5, accuracy: 0.001)
        _ = debouncer.update(using: [zoom], at: 2)
        XCTAssertNil(debouncer.nextCheck(after: 2))
        _ = debouncer.update(using: [], at: 3)
        XCTAssertEqual(debouncer.nextCheck(after: 4) ?? 0, 5, accuracy: 0.001)
    }

    private final class FakeUsage: MicUsageSource, @unchecked Sendable {
        private let lock = NSLock()
        private var apps: [MicApp] = []
        private var onChange: (() -> Void)?
        private var queue: DispatchQueue?
        private(set) var isListening = false

        func appsUsingMicrophone() -> [MicApp] { lock.withLock { apps } }
        func startListening(on queue: DispatchQueue, _ onChange: @escaping () -> Void) {
            lock.withLock { self.queue = queue; self.onChange = onChange; isListening = true }
        }
        func stopListening() { lock.withLock { onChange = nil; isListening = false } }
        func set(_ apps: [MicApp]) {
            let (queue, onChange) = lock.withLock { () -> (DispatchQueue?, (() -> Void)?) in
                self.apps = apps
                return (self.queue, self.onChange)
            }
            queue?.async { onChange?() }
        }
    }

    func testReportsStartsAndStopsAndLeavesOutIgnoredApps() async {
        let usage = FakeUsage()
        let watcher = MicWatcher(
            source: usage, ignoring: ["com.example.dictation"], startDelay: 0.1, stopDelay: 0.2, checkInterval: 60
        )
        let events = Collector<MicEvent>()
        let stream = watcher.start()
        let ended = Collector<Bool>()
        Task {
            for await event in stream { events.add(event) }
            ended.add(true)
        }
        await eventually { usage.isListening }
        let siri = MicApp(name: "Siri", bundleID: "com.apple.Siri", pid: 5)
        let dictation = MicApp(name: "Dictation", bundleID: "com.example.dictation", pid: 6)
        usage.set([zoom, siri, dictation])
        await eventually { events.values == [.started(self.zoom)] }
        usage.set([siri, dictation])
        await eventually { events.values == [.started(self.zoom), .stopped(self.zoom)] }
        watcher.stop()
        await eventually { ended.values == [true] }
        XCTAssertFalse(usage.isListening)
    }

    func testCanStartAgain() async {
        let usage = FakeUsage()
        let watcher = MicWatcher(source: usage, ignoring: [], startDelay: 0.05, stopDelay: 0.05, checkInterval: 60)
        _ = watcher.start()
        usage.set([zoom])
        var iterator = watcher.start().makeAsyncIterator()
        let event = await iterator.next()
        XCTAssertEqual(event, .started(zoom))
        watcher.stop()
    }

    func testFindsTheAppAroundAHelper() {
        let path = "/Applications/Google Chrome.app/Contents/Frameworks/X.framework/Helpers/Google Chrome Helper.app/Contents/MacOS/Google Chrome Helper"
        XCTAssertEqual(AppIdentity.outermostApp(of: path)?.path, "/Applications/Google Chrome.app")
        XCTAssertNil(AppIdentity.outermostApp(of: "/usr/libexec/something"))
        XCTAssertNotNil(AppIdentity.executablePath(pid: ProcessInfo.processInfo.processIdentifier))
    }

    /// Only shows that the system calls work and don't report this process.
    func testReadsTheRealProcessList() throws {
        XCTAssertNoThrow(try AudioObject.system.objects(kAudioHardwarePropertyProcessObjectList))
        let own = ProcessInfo.processInfo.processIdentifier
        XCTAssertFalse(CoreAudioMicUsage().appsUsingMicrophone().contains { $0.pid == own })
    }
}
