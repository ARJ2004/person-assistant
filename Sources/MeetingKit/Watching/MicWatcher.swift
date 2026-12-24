import CoreAudio
import Foundation

/// Gives the apps that are using a microphone right now.
protocol MicUsageSource: AnyObject {
    func appsUsingMicrophone() -> [MicApp]
    /// Calls back on the queue when something may have changed. More calls than changes are fine.
    func startListening(on queue: DispatchQueue, _ onChange: @escaping () -> Void)
    func stopListening()
}

/// Notices when another app starts or stops using a microphone. It needs no permission.
public final class MicWatcher: @unchecked Sendable {
    /// Parts of macOS that listen for their own reasons and never mean a meeting.
    public static let systemListeners: Set<String> = [
        "com.apple.CoreSpeech",
        "com.apple.corespeechd",
        "com.apple.assistantd",
        "com.apple.Siri",
        "com.apple.SiriNCService",
        "com.apple.SpeechRecognitionCore.speechrecognitiond",
        "com.apple.speech.recognitionserver",
        "com.apple.VoiceControl",
        "com.apple.controlcenter",
        "com.apple.systemsettings",
        "com.apple.systempreferences",
        "com.apple.siri.launcher",
        "com.apple.inputmethod.ironwood",
        "com.apple.musicrecognition.mac",
        "com.shazam.mac.Shazam",
        "com.apple.VoiceMemos",
        "com.apple.Notes",
        "com.apple.QuickTimePlayerX",
        "com.apple.PhotoBooth",
        "com.apple.screencaptureui",
        "com.apple.iMovieApp",
        "com.apple.FinalCut",
        "com.apple.garageband10",
        "com.apple.logic10",
        "com.apple.audio.AudioMIDISetup"
    ]

    private let source: MicUsageSource
    private let ignored: Set<String>
    private let startDelay: TimeInterval
    private let stopDelay: TimeInterval
    /// Listening tells about changes at once. The slow check is there in case one is missed.
    private let checkInterval: TimeInterval
    private let queue = DispatchQueue(label: "MeetingKit.mic-watcher", qos: .utility)
    // Only touched on the queue.
    private var debouncer: MicDebouncer
    private var continuation: AsyncStream<MicEvent>.Continuation?
    private var session = 0
    private var timer: DispatchSourceTimer?
    private var due: DispatchWorkItem?

    /// - Parameter ignoring: more bundle ids to leave out, besides macOS's own listeners.
    public convenience init(
        ignoring: Set<String> = [],
        startDelay: TimeInterval = 2,
        stopDelay: TimeInterval = 6
    ) {
        self.init(
            source: CoreAudioMicUsage(),
            ignoring: ignoring,
            startDelay: startDelay,
            stopDelay: stopDelay,
            checkInterval: 3
        )
    }

    init(
        source: MicUsageSource,
        ignoring: Set<String>,
        startDelay: TimeInterval,
        stopDelay: TimeInterval,
        checkInterval: TimeInterval
    ) {
        self.source = source
        ignored = ignoring.union(Self.systemListeners)
        self.startDelay = startDelay
        self.stopDelay = stopDelay
        self.checkInterval = checkInterval
        debouncer = MicDebouncer(startDelay: startDelay, stopDelay: stopDelay)
    }

    deinit {
        timer?.cancel()
        source.stopListening()
        continuation?.finish()
    }

    /// Starts watching. An app already using the microphone is reported too. Calling it again ends
    /// the earlier stream.
    public func start() -> AsyncStream<MicEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: MicEvent.self)
        queue.async { [self] in
            endSession()
            session += 1
            let mine = session
            self.continuation = continuation
            debouncer = MicDebouncer(startDelay: startDelay, stopDelay: stopDelay)
            continuation.onTermination = { [weak self] _ in
                self?.queue.async { [weak self] in
                    if self?.session == mine { self?.endSession() }
                }
            }
            source.startListening(on: queue) { [weak self] in self?.look() }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now() + checkInterval, repeating: checkInterval, leeway: .milliseconds(200))
            timer.setEventHandler { [weak self] in self?.look() }
            timer.resume()
            self.timer = timer
            look()
        }
        return stream
    }

    public func stop() {
        queue.async { [weak self] in self?.endSession() }
    }

    private func endSession() {
        timer?.cancel()
        timer = nil
        due?.cancel()
        due = nil
        source.stopListening()
        let ended = continuation
        continuation = nil
        ended?.finish()
    }

    private func look() {
        guard let continuation else { return }
        due?.cancel()
        due = nil
        let apps = source.appsUsingMicrophone().filter { !ignored.contains($0.bundleID) }
        let now = ProcessInfo.processInfo.systemUptime
        for event in debouncer.update(using: apps, at: now) { continuation.yield(event) }
        if let wait = debouncer.nextCheck(after: now) {
            let work = DispatchWorkItem { [weak self] in self?.look() }
            due = work
            queue.asyncAfter(deadline: .now() + wait + 0.01, execute: work)
        }
    }
}

/// Reads microphone use from Core Audio's list of processes.
final class CoreAudioMicUsage: MicUsageSource {
    private let ownPID = ProcessInfo.processInfo.processIdentifier
    private let ownApp: URL?
    private var listListener: AudioPropertyListener?
    private var processListeners: [AudioObject: AudioPropertyListener] = [:]
    private var queue: DispatchQueue?
    private var onChange: (() -> Void)?

    init() {
        ownApp = AppIdentity.executablePath(pid: ownPID).flatMap(AppIdentity.outermostApp)
    }

    func startListening(on queue: DispatchQueue, _ onChange: @escaping () -> Void) {
        self.queue = queue
        self.onChange = onChange
        listListener = try? AudioPropertyListener(
            .system, kAudioHardwarePropertyProcessObjectList, queue: queue, onChange: onChange
        )
    }

    func stopListening() {
        listListener = nil
        processListeners = [:]
        queue = nil
        onChange = nil
    }

    func appsUsingMicrophone() -> [MicApp] {
        guard let processes = try? AudioObject.system.objects(kAudioHardwarePropertyProcessObjectList) else {
            return []
        }
        follow(processes)
        return processes.compactMap { process in
            // A process can go away between the list and these reads. Then there's nothing to say.
            guard (try? process.value(kAudioProcessPropertyIsRunningInput, initial: UInt32(0))) == 1,
                  let pid = try? process.value(kAudioProcessPropertyPID, initial: pid_t(-1)),
                  pid > 0, pid != ownPID, !isPartOfThisApp(pid)
            else { return nil }
            let bundleID = (try? process.string(kAudioProcessPropertyBundleID)) ?? ""
            return AppIdentity.app(pid: pid, bundleID: bundleID)
        }
    }

    private func isPartOfThisApp(_ pid: pid_t) -> Bool {
        guard let ownApp, let path = AppIdentity.executablePath(pid: pid) else { return false }
        return AppIdentity.outermostApp(of: path) == ownApp
    }

    private func follow(_ processes: [AudioObject]) {
        guard let queue, let onChange else { return }
        let current = Set(processes)
        for gone in processListeners.keys where !current.contains(gone) { processListeners[gone] = nil }
        for process in processes where processListeners[process] == nil {
            processListeners[process] = try? AudioPropertyListener(
                process, kAudioProcessPropertyIsRunningInput, queue: queue, onChange: onChange
            )
        }
    }
}
