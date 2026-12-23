import CoreAudio
import Foundation

/// Typed reads of Core Audio object properties.
struct AudioObject: Equatable, Hashable {
    let id: AudioObjectID

    static let system = AudioObject(id: AudioObjectID(kAudioObjectSystemObject))

    var isKnown: Bool { id != kAudioObjectUnknown }

    static func address(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: scope,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    /// Reads a plain value. Only for types with no references in them.
    func value<Value: BitwiseCopyable>(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal,
        initial: Value
    ) throws -> Value {
        var address = Self.address(selector, scope: scope)
        var value = initial
        var size = UInt32(MemoryLayout<Value>.size)
        try check(
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value),
            "Reading '\(AudioStatusError.describe(OSStatus(bitPattern: selector)))'"
        )
        return value
    }

    func string(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) throws -> String {
        var address = Self.address(selector, scope: scope)
        // The caller owns the string that comes back.
        var text: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        try check(
            withUnsafeMutablePointer(to: &text) {
                AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
            },
            "Reading '\(AudioStatusError.describe(OSStatus(bitPattern: selector)))'"
        )
        return (text?.takeRetainedValue() as String?) ?? ""
    }

    func objects(
        _ selector: AudioObjectPropertySelector,
        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal
    ) throws -> [AudioObject] {
        var address = Self.address(selector, scope: scope)
        let operation = "Reading '\(AudioStatusError.describe(OSStatus(bitPattern: selector)))'"
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size), operation)
        let stride = MemoryLayout<AudioObjectID>.stride
        guard size >= stride else { return [] }
        var ids = [AudioObjectID](repeating: kAudioObjectUnknown, count: Int(size) / stride)
        try check(AudioObjectGetPropertyData(id, &address, 0, nil, &size, &ids), operation)
        // The list can shrink between the two calls.
        return ids.prefix(Int(size) / stride).filter { $0 != kAudioObjectUnknown }.map(AudioObject.init)
    }

    // MARK: Shortcuts

    static func defaultInputDevice() throws -> AudioObject {
        AudioObject(id: try system.value(
            kAudioHardwarePropertyDefaultInputDevice, initial: AudioObjectID(kAudioObjectUnknown)
        ))
    }

    static func defaultOutputDevice() throws -> AudioObject {
        AudioObject(id: try system.value(
            kAudioHardwarePropertyDefaultOutputDevice, initial: AudioObjectID(kAudioObjectUnknown)
        ))
    }

    /// The audio system's object for a process, or nil when that process hasn't used audio yet.
    static func process(pid: pid_t) throws -> AudioObject? {
        var address = address(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var pid = pid
        var object = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        try check(
            AudioObjectGetPropertyData(
                system.id, &address, UInt32(MemoryLayout<pid_t>.size), &pid, &size, &object
            ),
            "Finding this app in the audio system"
        )
        return object == kAudioObjectUnknown ? nil : AudioObject(id: object)
    }
}

/// Calls back when a property changes, until it is released.
final class AudioPropertyListener {
    private let object: AudioObject
    private var address: AudioObjectPropertyAddress
    private let queue: DispatchQueue
    // The same block object has to be given back to stop listening.
    private let block: AudioObjectPropertyListenerBlock

    init(
        _ object: AudioObject,
        _ selector: AudioObjectPropertySelector,
        queue: DispatchQueue,
        onChange: @escaping () -> Void
    ) throws {
        self.object = object
        self.address = AudioObject.address(selector)
        self.queue = queue
        self.block = { _, _ in onChange() }
        try check(
            AudioObjectAddPropertyListenerBlock(object.id, &address, queue, block),
            "Listening for audio changes"
        )
    }

    deinit {
        // Fails harmlessly when the object is already gone.
        AudioObjectRemovePropertyListenerBlock(object.id, &address, queue, block)
    }
}
