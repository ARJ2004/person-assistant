import AudioToolbox
import Foundation

/// Decodes Opus packets with the decoder in macOS, giving mono samples at 48 kHz.
enum OpusDecoder {
    static func decode(_ stream: OggOpusStream, _ handle: ([Float]) throws -> Void) throws {
        let feed = PacketFeed(packets: stream.packets)
        var source = AudioStreamBasicDescription(
            mSampleRate: OggOpusStream.sampleRate,
            mFormatID: kAudioFormatOpus,
            mFormatFlags: 0,
            mBytesPerPacket: 0,
            // Zero says the length is given with each packet.
            mFramesPerPacket: feed.commonLength ?? 0,
            mBytesPerFrame: 0,
            mChannelsPerFrame: UInt32(stream.channels),
            mBitsPerChannel: 0,
            mReserved: 0
        )
        var target = AudioStreamBasicDescription.floatSamples(
            rate: OggOpusStream.sampleRate, channels: stream.channels
        )
        var made: AudioConverterRef?
        try check(AudioConverterNew(&source, &target, &made), "Starting the voice note decoder")
        guard let converter = made else { throw AudioReadError.damaged }
        defer {
            AudioConverterDispose(converter)
            // The converter holds a plain pointer to it.
            withExtendedLifetime(feed) {}
        }

        var toSkip = stream.preSkip
        var left = stream.playableFrames
        let blockFrames = 16_384
        var block = [Float](repeating: 0, count: blockFrames * stream.channels)
        while left > 0 {
            var frames = UInt32(blockFrames)
            let status = block.withUnsafeMutableBytes { bytes -> OSStatus in
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(stream.channels),
                        mDataByteSize: UInt32(bytes.count),
                        mData: bytes.baseAddress
                    )
                )
                return AudioConverterFillComplexBuffer(
                    converter, feedPackets, Unmanaged.passUnretained(feed).toOpaque(), &frames, &list, nil
                )
            }
            if frames > 0 {
                let mono = block.withUnsafeBufferPointer { all in
                    Mixdown.deinterleavedMono(
                        UnsafeBufferPointer(rebasing: all[0..<(Int(frames) * stream.channels)]),
                        channels: stream.channels
                    )
                }
                let skipped = min(toSkip, mono.count)
                toSkip -= skipped
                let kept = mono.dropFirst(skipped).prefix(left)
                left -= kept.count
                if !kept.isEmpty { try handle(stream.gain == 1 ? Array(kept) : kept.map { $0 * stream.gain }) }
            }
            if status != noErr {
                // A broken packet stops the decoder. Later packets are still worth trying.
                guard feed.canSkipAhead else { break }
                AudioConverterReset(converter)
                continue
            }
            if frames == 0 { break }
        }
        if left == stream.playableFrames { throw AudioReadError.damaged }
    }
}

/// Hands packets to the converter. It owns the memory that the converter reads until the next call.
private final class PacketFeed {
    private let packets: [OggOpusStream.Packet]
    private var index = 0
    private var indexAtLastError = -1
    private let buffer: UnsafeMutableRawPointer
    private let description = UnsafeMutablePointer<AudioStreamPacketDescription>.allocate(capacity: 1)
    let commonLength: UInt32?

    init(packets: [OggOpusStream.Packet]) {
        self.packets = packets
        let largest = packets.map(\.data.count).max() ?? 0
        buffer = .allocate(byteCount: max(1, largest), alignment: 16)
        description.initialize(to: AudioStreamPacketDescription())
        let lengths = Set(packets.map(\.frames))
        commonLength = lengths.count == 1 ? lengths.first.map(UInt32.init) : nil
    }

    deinit {
        buffer.deallocate()
        description.deallocate()
    }

    /// True once for each new packet that failed, so a decoder that is stuck can't loop for ever.
    var canSkipAhead: Bool {
        guard index < packets.count, index != indexAtLastError else { return false }
        indexAtLastError = index
        return true
    }

    func next(
        _ count: UnsafeMutablePointer<UInt32>,
        _ list: UnsafeMutablePointer<AudioBufferList>,
        _ descriptions: UnsafeMutablePointer<UnsafeMutablePointer<AudioStreamPacketDescription>?>?
    ) -> OSStatus {
        guard index < packets.count else {
            count.pointee = 0
            return noErr
        }
        let packet = packets[index]
        index += 1
        packet.data.copyBytes(to: UnsafeMutableRawBufferPointer(start: buffer, count: packet.data.count))
        list.pointee.mBuffers.mData = buffer
        list.pointee.mBuffers.mDataByteSize = UInt32(packet.data.count)
        description.pointee = AudioStreamPacketDescription(
            mStartOffset: 0,
            mVariableFramesInPacket: commonLength == nil ? UInt32(packet.frames) : 0,
            mDataByteSize: UInt32(packet.data.count)
        )
        descriptions?.pointee = description
        count.pointee = 1
        return noErr
    }
}

private func feedPackets(
    _ converter: AudioConverterRef,
    _ count: UnsafeMutablePointer<UInt32>,
    _ list: UnsafeMutablePointer<AudioBufferList>,
    _ descriptions: UnsafeMutablePointer<UnsafeMutablePointer<AudioStreamPacketDescription>?>?,
    _ context: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let context else { return kAudio_ParamError }
    return Unmanaged<PacketFeed>.fromOpaque(context).takeUnretainedValue().next(count, list, descriptions)
}
