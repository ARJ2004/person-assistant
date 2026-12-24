import AppKit
import AudioToolbox
import CoreAudio
import Foundation
import MeetingKitRealtime

/// Everything other apps are playing, through a Core Audio process tap.
///
/// The tap is read through a private aggregate device that also holds the output device, which gives
/// it a clock that runs even when nothing is playing. macOS removes both by itself if the app dies.
final class CallCapture: AudioCapture {
    static let usageKey = "NSAudioCaptureUsageDescription"

    /// What starting gives when the permission question stays open for a minute: a Mach timeout.
    private static let noAnswer: OSStatus = 0x1000_4003

    var onDeviceChange: (@Sendable () -> Void)?

    private let needsUsageText: Bool
    private var tap = AudioObjectID(kAudioObjectUnknown)
    private var aggregate = AudioObjectID(kAudioObjectUnknown)
    private var procedure: AudioDeviceIOProcID?
    private var reader: OpaquePointer?
    private var isStarted = false
    private var listeners: [AudioPropertyListener] = []
    private var drainTimer: DispatchSourceTimer?
    private let drainQueue = DispatchQueue(label: "MeetingKit.call.drain", qos: .userInitiated)
    private let listenerQueue = DispatchQueue(label: "MeetingKit.call.changes")
    private var settingsObserver: NSObjectProtocol?
    private let heard = Flag()

    /// Set once there has been any sound, which proves that the permission is on.
    private final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var isSet: Bool { lock.withLock { value } }
        func set() { lock.withLock { value = true } }
    }

    /// Tests run without an app bundle, so they can turn the usage text check off.
    init(needsUsageText: Bool = true) { self.needsUsageText = needsUsageText }

    deinit { close() }

    func open(_ onAudio: @escaping @Sendable (AudioChunk) -> Void) throws {
        close()
        if needsUsageText, Bundle.main.object(forInfoDictionaryKey: Self.usageKey) == nil {
            throw RecorderError.missingUsageText(Self.usageKey)
        }
        do {
            try openTap(onAudio)
        } catch {
            close()
            throw error
        }
    }

    private func openTap(_ onAudio: @escaping @Sendable (AudioChunk) -> Void) throws {
        let changed = onDeviceChange
        let output = try AudioObject.defaultOutputDevice()
        // Each listener checks that something is really different. Setting up a device can send the
        // same messages, and opening again for those would never end.
        listeners = [
            try AudioPropertyListener(
                .system, kAudioHardwarePropertyDefaultOutputDevice, queue: listenerQueue
            ) {
                if (try? AudioObject.defaultOutputDevice()) != output { changed?() }
            }
        ]
        guard output.isKnown else {
            throw CaptureError("There's no sound output, so the call can't be recorded. Connect speakers or headphones.")
        }

        watchSettings()

        // The app's own sounds stay out of the recording. Without that it's still worth recording.
        let thisApp = try? AudioObject.process(pid: ProcessInfo.processInfo.processIdentifier)
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: thisApp.map { [$0.id] } ?? [])
        description.name = "Call recording"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tap), "Listening to the call")

        let holdsOutput = try createAggregate(tapID: description.uuid.uuidString, output: output)

        // A headset's own microphone comes before the tap in the same device.
        let own = holdsOutput ? try? output.objects(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput) : nil
        let streams = try inputStreams(atLeast: (own?.count ?? 0) + 1)
        let format = try streams[streams.count - 1].value(
            kAudioStreamPropertyVirtualFormat, initial: AudioStreamBasicDescription()
        )
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32, format.mSampleRate > 0
        else { throw CaptureError("The call's sound is in a format the app can't record.") }

        // All streams of an aggregate device run at the device's own rate. The tap's stream can still
        // name another one, such as 48000 while a headset's microphone holds the device at 24000.
        let device = AudioObject(id: aggregate)
        let nominal = (try? device.value(kAudioDevicePropertyNominalSampleRate, initial: Float64(0))) ?? 0
        let rate = nominal > 0 ? nominal : format.mSampleRate

        // Four seconds of room, far more than the timer below ever needs.
        guard let reader = MKTapReaderCreate(UInt32(max(rate, format.mSampleRate) * 4)) else {
            throw AudioReadError.outOfMemory
        }
        self.reader = reader
        try check(
            AudioDeviceCreateIOProcID(aggregate, MKTapReaderIOProc, UnsafeMutableRawPointer(reader), &procedure),
            "Connecting to the call's sound"
        )
        if let procedure {
            // Only a saving: the reader takes the last stream either way.
            _ = MKUseOnlyLastInputStream(aggregate, procedure, UInt32(streams.count))
        }
        for selector in [kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyDeviceIsAlive] {
            // Without it, the silence that follows a lost device is noticed a few seconds later.
            guard let listener = try? AudioPropertyListener(device, selector, queue: listenerQueue, onChange: {
                let isAlive = (try? device.value(kAudioDevicePropertyDeviceIsAlive, initial: UInt32(0))) == 1
                let rateNow = try? device.value(kAudioDevicePropertyNominalSampleRate, initial: Float64(0))
                if !isAlive || rateNow != nominal { changed?() }
            }) else { continue }
            listeners.append(listener)
        }
        // The first time, this waits while macOS asks for permission.
        let status = AudioDeviceStart(aggregate, procedure)
        if status == Self.noAnswer {
            throw CaptureError("macOS is waiting for an answer: allow this app to record system audio.")
        }
        try check(status, "Starting the call recording")
        isStarted = true
        startDraining(MKTapReaderRing(reader), rate: rate, onAudio)
    }

    /// Returns whether the output device is part of it.
    private func createAggregate(tapID: String, output: AudioObject) throws -> Bool {
        var composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Call recording",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            // Starting at once, and not at the first sound, keeps both tracks on the same time.
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: tapID,
                kAudioSubTapDriftCompensationKey: true
            ]]
        ]
        let kind = try? output.value(kAudioDevicePropertyTransportType, initial: UInt32(0))
        // A multi-output device is an aggregate itself and can't go inside another one.
        if kind != kAudioDeviceTransportTypeAggregate, kind != kAudioDeviceTransportTypeAutoAggregate,
           let outputID = try? output.string(kAudioDevicePropertyDeviceUID) {
            var full = composition
            full[kAudioAggregateDeviceMainSubDeviceKey] = outputID
            full[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: outputID]]
            if AudioHardwareCreateAggregateDevice(full as CFDictionary, &aggregate) == noErr { return true }
            aggregate = AudioObjectID(kAudioObjectUnknown)
        }
        composition[kAudioAggregateDeviceUIDKey] = UUID().uuidString
        try check(
            AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate),
            "Setting up the call recording"
        )
        return false
    }

    /// The device's input streams, the tap's last. A new aggregate device can need a moment before
    /// they are all there, and reading too early would take a headset's microphone for the call.
    private func inputStreams(atLeast count: Int) throws -> [AudioObject] {
        let device = AudioObject(id: aggregate)
        for attempt in 0..<20 {
            if attempt > 0 { usleep(50_000) }
            let streams = try? device.objects(kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput)
            if let streams, streams.count >= count { return streams }
        }
        throw CaptureError("macOS gave no sound stream for the call.")
    }

    /// A tap that was made before the user allowed it stays silent for good. So when they come back
    /// from System Settings and nothing was heard yet, a new one is made.
    private func watchSettings() {
        let changed = onDeviceChange, heard = heard
        settingsObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didDeactivateApplicationNotification, object: nil, queue: nil
        ) { notification in
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == "com.apple.systempreferences", !heard.isSet { changed?() }
        }
    }

    private func startDraining(
        _ ring: OpaquePointer,
        rate: Double,
        _ onAudio: @escaping @Sendable (AudioChunk) -> Void
    ) {
        var block = [Float](repeating: 0, count: Int(MKRingCapacity(ring)))
        let heard = heard
        let timer = DispatchSource.makeTimerSource(queue: drainQueue)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05, leeway: .milliseconds(5))
        timer.setEventHandler {
            let count = Int(MKRingRead(ring, &block, UInt32(block.count)))
            guard count > 0 else { return }
            let chunk = AudioChunk(samples: Array(block[0..<count]), sampleRate: rate)
            if !heard.isSet, chunk.hasSound { heard.set() }
            onAudio(chunk)
        }
        timer.resume()
        drainTimer = timer
    }

    func close() {
        listeners = []
        if let settingsObserver { NSWorkspace.shared.notificationCenter.removeObserver(settingsObserver) }
        settingsObserver = nil
        if let drainTimer {
            drainTimer.cancel()
            // The handler may be running now, and it reads the ring freed below.
            drainQueue.sync {}
        }
        drainTimer = nil
        if aggregate != kAudioObjectUnknown {
            if let procedure {
                if isStarted { AudioDeviceStop(aggregate, procedure) }
                AudioDeviceDestroyIOProcID(aggregate, procedure)
            }
            AudioHardwareDestroyAggregateDevice(aggregate)
        }
        procedure = nil
        isStarted = false
        aggregate = AudioObjectID(kAudioObjectUnknown)
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        tap = AudioObjectID(kAudioObjectUnknown)
        if let reader { MKTapReaderDestroy(reader) }
        reader = nil
    }
}
