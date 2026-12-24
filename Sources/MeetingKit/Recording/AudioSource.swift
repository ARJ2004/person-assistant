import Foundation

/// A block of mono samples straight from a device.
struct AudioChunk: Sendable, Equatable {
    let samples: [Float]
    let sampleRate: Double

    /// False for plain zeros, which is what macOS gives when recording isn't allowed.
    var hasSound: Bool { samples.contains { $0 != 0 } }
}

enum AudioSourceEvent: Sendable, Equatable {
    case started
    case audio(AudioChunk)
    /// Lost for now, with the reason. The source keeps trying by itself.
    case lost(String)
}

/// One side of the conversation. The recorder only knows this, so tests can stand in for devices.
protocol AudioSource: AnyObject, Sendable {
    /// Events arrive on any thread, one at a time.
    func start(_ handler: @escaping @Sendable (AudioSourceEvent) -> Void)
    /// Nothing arrives after this returns. A source is used once: make a new one to start again.
    func stop()
}

/// Something that captures from the devices that are there right now, and says when they change.
/// Only used from the queue of the source that owns it.
protocol AudioCapture: AnyObject {
    /// Called on any thread when a device changed and the capture has to be opened again.
    var onDeviceChange: (@Sendable () -> Void)? { get set }
    func open(_ onAudio: @escaping @Sendable (AudioChunk) -> Void) throws
    /// Safe to call at any time, also after a failed `open`.
    func close()
}
