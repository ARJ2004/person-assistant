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
let out = val(sys, kAudioHardwarePropertyDefaultOutputDevice, AudioObjectID(0))
let uid = str(out, kAudioDevicePropertyDeviceUID)
if #available(macOS 14.4, *) {
    for withDevice in [true, false] {
        let d = CATapDescription(monoGlobalTapButExcludeProcesses: [])
        d.isPrivate = true
        var tap = AudioObjectID(0), agg = AudioObjectID(0)
        print("tap", AudioHardwareCreateProcessTap(d, &tap), tap, "uid", str(tap, kAudioTapPropertyUID), d.uuid.uuidString)
        print("tap format", val(tap, kAudioTapPropertyFormat, AudioStreamBasicDescription()))
        var c: [String: Any] = [kAudioAggregateDeviceNameKey: "x", kAudioAggregateDeviceUIDKey: UUID().uuidString, kAudioAggregateDeviceIsPrivateKey: true, kAudioAggregateDeviceTapAutoStartKey: false,
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: d.uuid.uuidString, kAudioSubTapDriftCompensationKey: true]]]
        if withDevice { c[kAudioAggregateDeviceMainSubDeviceKey] = uid; c[kAudioAggregateDeviceSubDeviceListKey] = [[kAudioSubDeviceUIDKey: uid]] }
        let start = Date()
        print("aggregate", AudioHardwareCreateAggregateDevice(c as CFDictionary, &agg), agg)
        for _ in 0..<6 {
            print(String(format: " %.3f", Date().timeIntervalSince(start)), "alive", val(agg, kAudioDevicePropertyDeviceIsAlive, UInt32(9)), "rate", val(agg, kAudioDevicePropertyNominalSampleRate, 0.0), "streams", ids(agg, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeInput).map { ($0, val($0, kAudioStreamPropertyVirtualFormat, AudioStreamBasicDescription()).mChannelsPerFrame, val($0, kAudioStreamPropertyStartingChannel, UInt32(0)), str($0, kAudioObjectPropertyName)) },
                "out", ids(agg, kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput), "sub", ids(agg, kAudioAggregateDevicePropertyActiveSubDeviceList), "taps", ids(agg, kAudioAggregateDevicePropertyTapList))
            usleep(100_000)
        }
        var proc: AudioDeviceIOProcID?
        var n = 0
        let q = DispatchQueue(label: "q")
        print("proc", AudioDeviceCreateIOProcIDWithBlock(&proc, agg, q) { _, i, _, _, _ in n += 1; if n < 3 { print(" buffers", UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: i)).map { ($0.mNumberChannels, $0.mDataByteSize) }) } })
        let s = Date(); print("start", AudioDeviceStart(agg, proc), Date().timeIntervalSince(s)); sleep(2); print("calls", n)
        AudioDeviceStop(agg, proc); if let proc { AudioDeviceDestroyIOProcID(agg, proc) }
        AudioHardwareDestroyAggregateDevice(agg); AudioHardwareDestroyProcessTap(tap)
    }
}

// Movies
func movie(_ type: AVFileType, _ ending: String) {
    let url = URL(fileURLWithPath: "/tmp/peek.\(ending)"); try? FileManager.default.removeItem(at: url)
    let w = try! AVAssetWriter(outputURL: url, fileType: type)
    let a = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100, AVNumberOfChannelsKey: 2])
    let v = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: 64, AVVideoHeightKey: 64])
    let p = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: v, sourcePixelBufferAttributes: nil)
    w.add(v); w.add(a); w.startWriting(); w.startSession(atSourceTime: .zero)
    var px: CVPixelBuffer?; CVPixelBufferCreate(nil, 64, 64, kCVPixelFormatType_32BGRA, nil, &px)
    while !v.isReadyForMoreMediaData { usleep(1000) }; p.append(px!, withPresentationTime: .zero); v.markAsFinished()
    let f = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 44100, channels: 2, interleaved: true)!
    let b = AVAudioPCMBuffer(pcmFormat: f, frameCapacity: 44100)!; b.frameLength = 44100
    for i in 0..<88200 { b.int16ChannelData![0][i] = Int16(8000 * sin(Double(i / 2) * 0.06)) }
    var s: CMSampleBuffer?; var t = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 44100), presentationTimeStamp: .zero, decodeTimeStamp: .invalid)
    CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: false, makeDataReadyCallback: nil, refcon: nil, formatDescription: f.formatDescription, sampleCount: 44100, sampleTimingEntryCount: 1, sampleTimingArray: &t, sampleSizeEntryCount: 0, sampleSizeArray: nil, sampleBufferOut: &s)
    CMSampleBufferSetDataBufferFromAudioBufferList(s!, blockBufferAllocator: nil, blockBufferMemoryAllocator: nil, flags: 0, bufferList: b.audioBufferList)
    while !a.isReadyForMoreMediaData { usleep(1000) }; print("append", a.append(s!)); a.markAsFinished()
    let g = DispatchSemaphore(value: 0); w.finishWriting { g.signal() }; g.wait()
    var x: ExtAudioFileRef?
    print("movie", ending, w.status.rawValue, "ExtAudioFileOpenURL", ExtAudioFileOpenURL(url as CFURL, &x))
}
movie(.mov, "mov"); movie(.mp4, "mp4")

// First click on a panel that can't become key
struct Box: View { let hit: () -> Void; var body: some View { Button("Record", action: hit).buttonStyle(.plain).frame(width: 200, height: 100).background(.gray).contentShape(Rectangle()) } }
struct Styled: ButtonStyle { func makeBody(configuration: Configuration) -> some View { configuration.label.frame(width: 200, height: 100).background(.gray).contentShape(Rectangle()) } }
struct Box2: View { let hit: () -> Void; var body: some View { Button("Record", action: hit).buttonStyle(Styled()) } }
let app = NSApplication.shared; app.setActivationPolicy(.regular)
func tryPanel(_ name: String, _ v: AnyView, _ hits: @escaping () -> Int) {
    let p = NSPanel(contentRect: NSRect(x: 100, y: 100, width: 200, height: 100), styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
    p.contentViewController = NSHostingController(rootView: v); p.level = .statusBar; p.hidesOnDeactivate = false
    p.orderFrontRegardless(); RunLoop.main.run(until: Date().addingTimeInterval(1))
    print(name, "key", p.isKeyWindow, p.canBecomeKey, "active", app.isActive, "firstMouse", p.contentView!.acceptsFirstMouse(for: nil), "hit", String(describing: p.contentView!.hitTest(NSPoint(x: 100, y: 50))).prefix(120))
    for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        let e = NSEvent.mouseEvent(with: t, location: NSPoint(x: 100, y: 50), modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: p.windowNumber, context: nil, eventNumber: 1, clickCount: 1, pressure: 1)!
        app.postEvent(e, atStart: false)
    }
    let end = Date().addingTimeInterval(1.5)
    while Date() < end { if let e = app.nextEvent(matching: .any, until: Date().addingTimeInterval(0.1), inMode: .default, dequeue: true) { app.sendEvent(e) } }
    print(name, "hits through events:", hits())
    let c = p.convertPoint(toScreen: NSPoint(x: 100, y: 50)); let h = NSScreen.screens[0].frame.height
    for t in [CGEventType.leftMouseDown, .leftMouseUp] { CGEvent(mouseEventSource: nil, mouseType: t, mouseCursorPosition: CGPoint(x: c.x, y: h - c.y), mouseButton: .left)?.post(tap: .cghidEventTap); usleep(80_000) }
    let end2 = Date().addingTimeInterval(1.5)
    while Date() < end2 { if let e = app.nextEvent(matching: .any, until: Date().addingTimeInterval(0.1), inMode: .default, dequeue: true) { app.sendEvent(e) } }
    print(name, "after a real click:", hits(), "active", app.isActive)
    p.orderOut(nil)
}
app.finishLaunching()
var a1 = 0, a2 = 0
tryPanel("plain", AnyView(Box { a1 += 1 }), { a1 })
tryPanel("styled", AnyView(Box2 { a2 += 1 }), { a2 })
