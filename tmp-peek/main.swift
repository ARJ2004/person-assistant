import AppKit
import AVFoundation
import CoreAudio
import AudioToolbox
import SwiftUI

func addr(_ s: AudioObjectPropertySelector, _ sc: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress { .init(mSelector: s, mScope: sc, mElement: 0) }
func ids(_ o: AudioObjectID, _ s: AudioObjectPropertySelector, _ sc: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> [AudioObjectID] {
    var a = addr(s, sc), n: UInt32 = 0
    guard AudioObjectGetPropertyDataSize(o, &a, 0, nil, &n) == 0, n > 0 else { return [] }
    var r = [AudioObjectID](repeating: 0, count: Int(n) / 4)
    AudioObjectGetPropertyData(o, &a, 0, nil, &n, &r); return r
}
func str(_ o: AudioObjectID, _ s: AudioObjectPropertySelector) -> String {
    var a = addr(s); var t: Unmanaged<CFString>?; var n = UInt32(8)
    let e = withUnsafeMutablePointer(to: &t) { AudioObjectGetPropertyData(o, &a, 0, nil, &n, $0) }
    return e == 0 ? (t?.takeRetainedValue() as String? ?? "") : "err \(e)"
}
func val<T>(_ o: AudioObjectID, _ s: AudioObjectPropertySelector, _ i: T) -> T { var a = addr(s), v = i, n = UInt32(MemoryLayout<T>.size); let e = AudioObjectGetPropertyData(o, &a, 0, nil, &n, &v); if e != 0 { print("  err", e) }; return v }

let sys = AudioObjectID(kAudioObjectSystemObject)
for d in ids(sys, kAudioHardwarePropertyDevices) {
    print("device", d, str(d, kAudioObjectPropertyName), str(d, kAudioDevicePropertyDeviceUID), "in", ids(d, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput), "out", ids(d, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput), val(d, kAudioDevicePropertyNominalSampleRate, 0.0))
}

let uid = "NullAudioDevice_UID"
let d = CATapDescription(monoGlobalTapButExcludeProcesses: [])
d.isPrivate = true
var tap = AudioObjectID(0), agg = AudioObjectID(0)
print("tap", AudioHardwareCreateProcessTap(d, &tap), tap)
let c: [String: Any] = [kAudioAggregateDeviceNameKey: "x", kAudioAggregateDeviceUIDKey: UUID().uuidString, kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceTapAutoStartKey: false,
    kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: d.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]],
    kAudioAggregateDeviceMainSubDeviceKey: uid, kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]]]
print("aggregate", AudioHardwareCreateAggregateDevice(c as CFDictionary, &agg), agg)
for i in 0..<4 {
    print(i, "rate", val(agg, kAudioDevicePropertyNominalSampleRate, 0.0), "streams", ids(agg, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).map { ($0, val($0, kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription()), val($0, kAudioStreamPropertyStartingChannel, UInt32(0))) }, "tap", val(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription()).mSampleRate)
    usleep(100_000)
}
var proc: AudioDeviceIOProcID?
print("proc", AudioDeviceCreateIOProcID(agg, { _, _, _, _, _, _, _ in 0 }, nil, &proc))
var a = addr(kAudioDevicePropertyIOProcStreamUsage, kAudioObjectPropertyScopeInput), n: UInt32 = 0
print("size", AudioObjectGetPropertyDataSize(agg, &a, 0, nil, &n), n, MemoryLayout<AudioHardwareIOProcStreamUsage>.size)
let mem = UnsafeMutableRawPointer.allocate(byteCount: Int(n), alignment: 16); memset(mem, 0, Int(n))
let u = mem.assumingMemoryBound(to: AudioHardwareIOProcStreamUsage.self)
u.pointee.mIOProc = unsafeBitCast(proc!, to: UnsafeMutableRawPointer.self); u.pointee.mNumberStreams = 2
print("get", AudioObjectGetPropertyData(agg, &a, 0, nil, &n, mem), u.pointee.mNumberStreams, (0..<2).map { (mem + 12 + 4 * $0).load(as: UInt32.self) })
(mem + 12).storeBytes(of: 0, as: UInt32.self); (mem + 16).storeBytes(of: 1, as: UInt32.self)
print("set", AudioObjectSetPropertyData(agg, &a, 0, nil, n, mem))
print("get", AudioObjectGetPropertyData(agg, &a, 0, nil, &n, mem), u.pointee.mNumberStreams, (0..<2).map { (mem + 12 + 4 * $0).load(as: UInt32.self) })
