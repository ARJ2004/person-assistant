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

        // The app's own sounds stay out of the recording.
        let own = try AudioObject.process(pid: ProcessInfo.processInfo.processIdentifier)
        let description = CATapDescription(monoGlobalTapButExcludeProcesses: own.map { [$0.id] } ?? [])
        description.name = "Call recording"
        description.isPrivate = true
        description.muteBehavior = .unmuted
        try check(AudioHardwareCreateProcessTap(description, &tap), "Listening to the call")

        let outputID = try output.string(kAudioDevicePropertyDeviceUID)
        let composition: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Call recording",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outputID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            // Starting at once, and not at the first sound, keeps both tracks on the same time.
            kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outputID]],
            kAudioAggregateDeviceTapListKey: [[
                kAudioSubTapUIDKey: description.uuid.uuidString,
                kAudioSubTapDriftCompensationKey: true
            ]]
        ]
        try check(
            AudioHardwareCreateAggregateDevice(composition as CFDictionary, &aggregate),
            "Setting up the call recording"
        )

        let format = try streamFormat()
        guard format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags & kAudioFormatFlagIsFloat != 0,
              format.mBitsPerChannel == 32, format.mSampleRate > 0
        else { throw CaptureError("The call's sound is in a format the app can't record.") }

        // Four seconds of room, far more than the timer below ever needs.
        guard let reader = MKTapReaderCreate(UInt32(format.mSampleRate * 4)) else {
            throw AudioReadError.outOfMemory
        }
        self.reader = reader
        try check(
            AudioDeviceCreateIOProcID(aggregate, MKTapReaderIOProc, UnsafeMutableRawPointer(reader), &procedure),
            "Connecting to the call's sound"
        )
        let device = AudioObject(id: aggregate)
        let rate = try device.value(kAudioDevicePropertyNominalSampleRate, initial: Float64(0))
        for selector in [kAudioDevicePropertyNominalSampleRate, kAudioDevicePropertyDeviceIsAlive] {
            listeners.append(try AudioPropertyListener(device, selector, queue: listenerQueue) {
                let isAlive = (try? device.value(kAudioDevicePropertyDeviceIsAlive, initial: UInt32(0))) == 1
                let rateNow = try? device.value(kAudioDevicePropertyNominalSampleRate, initial: Float64(0))
                if !isAlive || rateNow != rate { changed?() }
            })
        }
        try check(AudioDeviceStart(aggregate, procedure), "Starting the call recording")
        isStarted = true
        startDraining(MKTapReaderRing(reader), rate: format.mSampleRate, onAudio)
    }

    /// The format of the tap's stream as the audio thread will see it. The tap's stream is the last
    /// one: the output device's own inputs, if it has any, come before it.
    private func streamFormat() throws -> AudioStreamBasicDescription {
        let streams = try AudioObject(id: aggregate).objects(
            kAudioDevicePropertyStreams, scope: kAudioObjectPropertyScopeInput
        )
        guard let stream = streams.last else {
            throw CaptureError("macOS gave no sound stream for the call.")
        }
        return try stream.value(kAudioStreamPropertyVirtualFormat, initial: AudioStreamBasicDescription())
    }

    private func startDraining(
        _ ring: OpaquePointer,
        rate: Double,
        _ onAudio: @escaping @Sendable (AudioChunk) -> Void
    ) {
        var block = [Float](repeating: 0, count: Int(MKRingCapacity(ring)))
        let timer = DispatchSource.makeTimerSource(queue: drainQueue)
        timer.schedule(deadline: .now() + 0.05, repeating: 0.05, leeway: .milliseconds(5))
        timer.setEventHandler {
            let count = Int(MKRingRead(ring, &block, UInt32(block.count)))
            if count > 0 { onAudio(AudioChunk(samples: Array(block[0..<count]), sampleRate: rate)) }
        }
        timer.resume()
        drainTimer = timer
    }

    func close() {
        listeners = []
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
