import AudioToolbox
import Foundation
@testable import MeetingKit

enum AudioFixture {
    /// Writes mono samples, copied to every channel.
    static func write(
        _ samples: [Float], to url: URL, type: AudioFileTypeID, format: AudioFormatID, rate: Double, channels: Int
    ) throws {
        var stored = AudioStreamBasicDescription()
        stored.mSampleRate = rate
        stored.mFormatID = format
        stored.mChannelsPerFrame = UInt32(channels)
        if format == kAudioFormatLinearPCM {
            stored.mFormatFlags = kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked
            stored.mBitsPerChannel = 16
            stored.mBytesPerFrame = UInt32(2 * channels)
            stored.mBytesPerPacket = stored.mBytesPerFrame
            stored.mFramesPerPacket = 1
        }
        var made: ExtAudioFileRef?
        try check(ExtAudioFileCreateWithURL(
            url as CFURL, type, &stored, nil, AudioFileFlags.eraseFile.rawValue, &made
        ), "Creating a fixture")
        guard let file = made else { throw AudioReadError.damaged }
        defer { ExtAudioFileDispose(file) }
        var given = AudioStreamBasicDescription.floatSamples(rate: rate, channels: channels)
        try check(ExtAudioFileSetProperty(
            file, kExtAudioFileProperty_ClientDataFormat,
            UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &given
        ), "Setting up a fixture")
        var spread = samples.flatMap { [Float](repeating: $0, count: channels) }
        try spread.withUnsafeMutableBytes { bytes in
            var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                mNumberChannels: UInt32(channels), mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress
            ))
            try check(ExtAudioFileWrite(file, UInt32(samples.count), &list), "Writing a fixture")
        }
    }

    /// Noise that gets loud and quiet like syllables do. The same seed gives the same "speech".
    static func babble(seconds: Double, seed: UInt64) -> [Float] {
        var state = seed &* 0x9E37_79B9_7F4A_7C15 | 1
        func random() -> Double {
            state ^= state << 13; state ^= state >> 7; state ^= state << 17
            return Double(state % 1_000_000) / 1_000_000
        }
        var result: [Float] = []
        let wanted = Int(seconds * 16_000)
        while result.count < wanted {
            let length = Int((0.08 + 0.2 * random()) * 16_000), level = 0.15 + 0.5 * random()
            for index in 0..<length {
                let shape = sin(Double.pi * Double(index) / Double(length))
                result.append(Float((random() * 2 - 1) * level * shape * shape))
            }
            result += [Float](repeating: 0, count: Int(random() * 0.2 * 16_000))
        }
        return Array(result.prefix(wanted))
    }

    // MARK: Ogg Opus

    struct OpusPackets {
        var packets: [Data] = []
        var framesPerPacket = 960
        var channels = 1
        var preSkip = 312
        var totalFrames = 0
    }

    /// Encodes 48 kHz mono samples with the encoder in macOS.
    static func opus(_ samples: [Float], channels: Int = 1, framesPerPacket: Int = 960) throws -> OpusPackets {
        var source = AudioStreamBasicDescription.floatSamples(rate: 48_000, channels: channels)
        var target = AudioStreamBasicDescription()
        target.mSampleRate = 48_000
        target.mFormatID = kAudioFormatOpus
        target.mFramesPerPacket = UInt32(framesPerPacket)
        target.mChannelsPerFrame = UInt32(channels)
        var made: AudioConverterRef?
        try check(AudioConverterNew(&source, &target, &made), "Making an Opus encoder")
        guard let converter = made else { throw AudioReadError.damaged }
        defer { AudioConverterDispose(converter) }

        final class Feed {
            var samples: [Float]
            var offset = 0
            let channels: Int
            let block: UnsafeMutablePointer<Float>
            init(_ samples: [Float], _ channels: Int) {
                self.samples = samples
                self.channels = channels
                block = .allocate(capacity: 48_000 * channels)
            }
            deinit { block.deallocate() }
        }
        let feed = Feed(samples.flatMap { [Float](repeating: $0, count: channels) }, channels)
        var result = OpusPackets(framesPerPacket: framesPerPacket, channels: channels, totalFrames: samples.count)
        var buffer = [UInt8](repeating: 0, count: 8_192)
        while true {
            var count: UInt32 = 1
            var description = AudioStreamPacketDescription()
            var size = 0
            let status = buffer.withUnsafeMutableBytes { bytes -> OSStatus in
                var list = AudioBufferList(mNumberBuffers: 1, mBuffers: AudioBuffer(
                    mNumberChannels: UInt32(channels), mDataByteSize: UInt32(bytes.count), mData: bytes.baseAddress
                ))
                let status = AudioConverterFillComplexBuffer(converter, { _, count, list, _, context in
                    let feed = Unmanaged<Feed>.fromOpaque(context!).takeUnretainedValue()
                    let left = (feed.samples.count - feed.offset) / feed.channels
                    let frames = min(Int(count.pointee), left, 48_000)
                    for index in 0..<(frames * feed.channels) { feed.block[index] = feed.samples[feed.offset + index] }
                    feed.offset += frames * feed.channels
                    list.pointee.mBuffers.mData = UnsafeMutableRawPointer(feed.block)
                    list.pointee.mBuffers.mDataByteSize = UInt32(frames * feed.channels * 4)
                    count.pointee = UInt32(frames)
                    return noErr
                }, Unmanaged.passUnretained(feed).toOpaque(), &count, &list, &description)
                size = Int(list.mBuffers.mDataByteSize)
                return status
            }
            try check(status, "Encoding Opus")
            if count == 0 { break }
            result.packets.append(Data(buffer[0..<size]))
        }
        withExtendedLifetime(feed) {}
        return result
    }

    static func head(channels: Int, preSkip: Int) -> Data {
        var head = Data("OpusHead".utf8)
        head.append(contentsOf: [1, UInt8(channels), UInt8(preSkip & 0xFF), UInt8(preSkip >> 8)])
        head.append(contentsOf: [0x80, 0x3E, 0, 0, 0, 0, 0])
        return head
    }

    static func ogg(_ opus: OpusPackets, packetsPerPage: Int = 50) -> Data {
        var file = page([head(channels: opus.channels, preSkip: opus.preSkip)], flags: 2, position: 0, sequence: 0)
        let tags = Data("OpusTags\u{4}\0\0\0test\0\0\0\0".utf8)
        file += page([tags], flags: 0, position: 0, sequence: 1)
        var sequence: UInt32 = 2
        var index = 0
        while index < opus.packets.count {
            let end = min(index + packetsPerPage, opus.packets.count)
            let isLast = end == opus.packets.count
            let position = isLast ? opus.totalFrames + opus.preSkip : end * opus.framesPerPacket
            file += page(
                Array(opus.packets[index..<end]), flags: isLast ? 4 : 0, position: Int64(position), sequence: sequence
            )
            sequence += 1
            index = end
        }
        return file
    }

    static func page(_ packets: [Data], flags: UInt8, position: Int64, sequence: UInt32, serial: UInt32 = 77) -> Data {
        var segments: [UInt8] = []
        for packet in packets {
            segments += [UInt8](repeating: 255, count: packet.count / 255) + [UInt8(packet.count % 255)]
        }
        return page(segments: segments, body: packets.reduce(Data(), +), flags: flags, position: position,
                    sequence: sequence, serial: serial)
    }

    static func page(
        segments: [UInt8], body: Data, flags: UInt8, position: Int64, sequence: UInt32, serial: UInt32 = 77
    ) -> Data {
        precondition(segments.count <= 255)
        func bytes<Number: FixedWidthInteger>(_ number: Number) -> [UInt8] {
            withUnsafeBytes(of: number.littleEndian) { Array($0) }
        }
        var page = Data("OggS".utf8)
        page.append(contentsOf: [0, flags])
        page.append(contentsOf: bytes(position))
        page.append(contentsOf: bytes(serial))
        page.append(contentsOf: bytes(sequence))
        page.append(contentsOf: [0, 0, 0, 0, UInt8(segments.count)])
        page.append(contentsOf: segments)
        page.append(body)
        page.replaceSubrange(22..<26, with: bytes(OggPageReader.checksum(of: page)))
        return page
    }
}
