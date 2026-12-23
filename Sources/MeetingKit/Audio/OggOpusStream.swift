import Foundation

/// The Opus packets of an Ogg file, such as a WhatsApp voice note. macOS doesn't open Ogg files.
///
/// The file comes from outside, so nothing in it is trusted: every read is checked against the end
/// of the data, a page with a wrong checksum is skipped, and a file that was cut short gives what
/// came before the cut.
struct OggOpusStream {
    /// Opus always decodes to 48 kHz, whatever the recording was made at.
    static let sampleRate = 48_000.0
    /// The most that one packet may hold: 120 ms.
    static let mostFramesPerPacket = 5_760
    private static let largestPacket = 256 * 1_024
    private static let mostPackets = 8 * 3_600 * 400

    struct Packet: Equatable {
        let data: Data
        /// Length in samples at 48 kHz.
        let frames: Int
    }

    let channels: Int
    /// Samples at the start that only warm up the decoder.
    let preSkip: Int
    let gain: Float
    let packets: [Packet]
    /// Samples to keep after the warm-up, when the file says so.
    let playableFrames: Int

    var duration: TimeInterval { Double(playableFrames) / Self.sampleRate }

    init(data: Data) throws {
        var pages = OggPageReader(data)
        guard let head = try Self.findHead(&pages) else {
            throw AudioReadError.unsupported("This Ogg file doesn't hold Opus audio, so the app can't read it.")
        }
        channels = head.channels
        preSkip = head.preSkip
        gain = head.gain

        var packets: [Packet] = []
        var partial = Data()
        var skippingPartial = false
        var sawTags = false
        var lastPosition: Int64?
        var totalFrames = 0
        var expectedSequence: UInt32?

        while let page = pages.next() {
            guard page.serial == head.serial else { continue }
            let hasGap = expectedSequence.map { $0 != page.sequence } ?? false
            expectedSequence = page.sequence &+ 1
            if hasGap || !page.continuesPacket { partial = Data() }
            // The end of a packet whose start was lost can't be decoded.
            skippingPartial = page.continuesPacket && partial.isEmpty

            var offset = page.body.startIndex
            for length in page.segments {
                let end = offset + Int(length)
                if !skippingPartial { partial.append(page.body[offset..<end]) }
                offset = end
                if partial.count > Self.largestPacket {
                    // No audio packet is this big. It may be a picture in the tags.
                    partial = Data()
                    skippingPartial = true
                }
                // A segment of 255 bytes means the packet goes on in the next one.
                guard length < 255 else { continue }
                defer { partial = Data(); skippingPartial = false }
                if skippingPartial { continue }
                if !sawTags, partial.starts(with: Data("OpusTags".utf8)) {
                    sawTags = true
                    continue
                }
                guard let frames = Self.frames(in: partial) else { continue }
                packets.append(Packet(data: partial, frames: frames))
                totalFrames += frames
                guard packets.count <= Self.mostPackets else { throw AudioReadError.tooLong }
            }
            if page.position >= 0 { lastPosition = page.position }
            if page.isLast { break }
        }

        guard !packets.isEmpty else { throw AudioReadError.damaged }
        self.packets = packets
        let available = max(0, totalFrames - head.preSkip)
        if let lastPosition, lastPosition > Int64(head.preSkip) {
            playableFrames = min(available, Int(clamping: lastPosition - Int64(head.preSkip)))
        } else {
            playableFrames = available
        }
        guard playableFrames > 0 else { throw AudioReadError.damaged }
    }

    // MARK: Header

    private struct Head {
        let serial: UInt32
        let channels: Int
        let preSkip: Int
        let gain: Float
    }

    private static func findHead(_ pages: inout OggPageReader) throws -> Head? {
        while let page = pages.next() {
            let body = page.body
            guard page.isFirst, body.count >= 19, body.starts(with: Data("OpusHead".utf8)) else { continue }
            func byte(_ offset: Int) -> UInt8 { body[body.startIndex + offset] }
            // The top half of the version is the only part that breaks older readers.
            guard byte(8) & 0xF0 == 0 else { return nil }
            let channels = Int(byte(9))
            guard byte(18) == 0, (1...2).contains(channels) else {
                throw AudioReadError.unsupported("The app reads Opus audio with one or two channels only.")
            }
            let preSkip = Int(byte(10)) | Int(byte(11)) << 8
            let gain = Int16(bitPattern: UInt16(byte(16)) | UInt16(byte(17)) << 8)
            return Head(
                serial: page.serial,
                channels: channels,
                preSkip: preSkip,
                gain: pow(10, Float(gain) / 256 / 20)
            )
        }
        return nil
    }

    // MARK: Packet length

    /// How many 48 kHz samples a packet holds, from its first bytes (RFC 6716, section 3).
    static func frames(in packet: Data) -> Int? {
        guard let toc = packet.first else { return nil }
        let configuration = Int(toc >> 3)
        let frameSize: Int
        switch configuration {
        case 0..<12: frameSize = [480, 960, 1_920, 2_880][configuration % 4]
        case 12..<16: frameSize = [480, 960][configuration % 2]
        default: frameSize = [120, 240, 480, 960][configuration % 4]
        }
        let count: Int
        switch toc & 3 {
        case 0: count = 1
        case 1, 2: count = 2
        default:
            guard packet.count >= 2 else { return nil }
            count = Int(packet[packet.startIndex + 1] & 0x3F)
        }
        let total = frameSize * count
        return total > 0 && total <= mostFramesPerPacket ? total : nil
    }
}

struct OggPage {
    let continuesPacket: Bool
    let isFirst: Bool
    let isLast: Bool
    /// Samples decoded by the end of this page, or -1 when no packet ends on it.
    let position: Int64
    let serial: UInt32
    let sequence: UInt32
    let segments: Data
    let body: Data
}

/// Walks the pages of an Ogg file, looking for the next good one after any damage.
struct OggPageReader {
    private static let mostBadPages = 10_000
    private let data: Data
    private var offset: Int
    private var badPages = 0

    init(_ data: Data) {
        self.data = data
        offset = data.startIndex
    }

    mutating func next() -> OggPage? {
        let pattern = Data("OggS".utf8)
        while offset < data.endIndex, let found = data.range(of: pattern, in: offset..<data.endIndex) {
            if let (page, end) = page(at: found.lowerBound) {
                offset = end
                return page
            }
            badPages += 1
            guard badPages < Self.mostBadPages else { break }
            offset = found.lowerBound + 1
        }
        offset = data.endIndex
        return nil
    }

    private func page(at start: Int) -> (OggPage, Int)? {
        let headerSize = 27
        guard data.endIndex - start >= headerSize else { return nil }
        guard data[start + 4] == 0 else { return nil }
        let flags = data[start + 5]
        let segmentCount = Int(data[start + 26])
        let tableStart = start + headerSize
        guard data.endIndex - tableStart >= segmentCount else { return nil }
        let segments = data[tableStart..<(tableStart + segmentCount)]
        let bodyStart = tableStart + segmentCount
        let bodySize = segments.reduce(0) { $0 + Int($1) }
        guard data.endIndex - bodyStart >= bodySize else { return nil }
        let end = bodyStart + bodySize
        guard Self.checksum(of: data[start..<end]) == UInt32(truncatingIfNeeded: number(at: start + 22, bytes: 4)) else {
            return nil
        }
        let page = OggPage(
            continuesPacket: flags & 1 != 0,
            isFirst: flags & 2 != 0,
            isLast: flags & 4 != 0,
            position: Int64(bitPattern: number(at: start + 6, bytes: 8)),
            serial: UInt32(truncatingIfNeeded: number(at: start + 14, bytes: 4)),
            sequence: UInt32(truncatingIfNeeded: number(at: start + 18, bytes: 4)),
            segments: segments,
            body: data[bodyStart..<end]
        )
        return (page, end)
    }

    /// Little-endian, and already known to be inside the data.
    private func number(at start: Int, bytes: Int) -> UInt64 {
        (0..<bytes).reduce(0) { $0 | UInt64(data[start + $1]) << (8 * UInt64($1)) }
    }

    private static let table: [UInt32] = (0..<256).map { index in
        (0..<8).reduce(UInt32(index) << 24) { value, _ in
            value & 0x8000_0000 != 0 ? (value << 1) ^ 0x04C1_1DB7 : value << 1
        }
    }

    /// The checksum of a page, counting its own four checksum bytes as zero.
    static func checksum(of page: Data) -> UInt32 {
        var value: UInt32 = 0
        let field = 22..<26
        page.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            for (index, byte) in bytes.enumerated() {
                let input = field.contains(index) ? 0 : byte
                value = (value << 8) ^ table[Int((value >> 24) ^ UInt32(input))]
            }
        }
        return value
    }
}
