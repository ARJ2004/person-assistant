import AVFoundation
import CoreAudio
import MeetingKitRealtime

struct CaptureError: LocalizedError, Equatable {
    let errorDescription: String?
    init(_ description: String) { errorDescription = description }
}

/// The default microphone through AVAudioEngine.
///
/// A new engine is made each time: an old one can stay tied to a microphone that is gone.
final class MicrophoneCapture: AudioCapture {
    var onDeviceChange: (@Sendable () -> Void)?

    private var engine: AVAudioEngine?
    private var configurationObserver: NSObjectProtocol?
    private var defaultInputListener: AudioPropertyListener?
    private let listenerQueue = DispatchQueue(label: "MeetingKit.microphone.changes")

    deinit { close() }

    func open(_ onAudio: @escaping @Sendable (AudioChunk) -> Void) throws {
        close()
        // Listening comes first, so that plugging in a microphone later is noticed.
        let changed = onDeviceChange
        let device = try? AudioObject.defaultInputDevice()
        defaultInputListener = try? AudioPropertyListener(
            .system, kAudioHardwarePropertyDefaultInputDevice, queue: listenerQueue
        ) {
            if (try? AudioObject.defaultInputDevice()) != device { changed?() }
        }

        let engine = AVAudioEngine()
        self.engine = engine
        var problem: Error?
        let reason = MKReasonOfException {
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                problem = CaptureError("No microphone was found. Connect one, or choose one in System Settings, under Sound.")
                return
            }
            // No format means the device's own, which can't clash with what it is right now.
            input.installTap(onBus: 0, bufferSize: 4_096, format: nil) { buffer, _ in
                let samples = Mixdown.mono(buffer)
                if !samples.isEmpty {
                    onAudio(AudioChunk(samples: samples, sampleRate: buffer.format.sampleRate))
                }
            }
            engine.prepare()
            do { try engine.start() } catch { problem = error }
        }
        if let reason { throw CaptureError("The microphone couldn't be used. \(reason)") }
        if let problem { throw problem }

        configurationObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak engine] _ in
            // The engine stops itself when the device really changed.
            if engine?.isRunning != true { changed?() }
        }
    }

    func close() {
        if let configurationObserver { NotificationCenter.default.removeObserver(configurationObserver) }
        configurationObserver = nil
        defaultInputListener = nil
        guard let engine else { return }
        self.engine = nil
        _ = MKReasonOfException {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
    }
}

/// Asking for the microphone, without the crash macOS causes when the app has no usage text.
public enum MicrophonePermission {
    public enum State: Sendable { case allowed, refused, notAsked }

    public static let usageKey = "NSMicrophoneUsageDescription"

    public static var current: State {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: .allowed
        case .notDetermined: .notAsked
        default: .refused
        }
    }

    /// Asks when it hasn't been asked before, and returns whether the microphone may be used.
    public static func request() async throws -> Bool {
        switch current {
        case .allowed: return true
        case .refused: return false
        case .notAsked:
            guard Bundle.main.object(forInfoDictionaryKey: usageKey) != nil else {
                throw RecorderError.missingUsageText(usageKey)
            }
            return await AVCaptureDevice.requestAccess(for: .audio)
        }
    }
}
