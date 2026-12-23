import AVFoundation
import AudioToolbox

/// Why an audio file couldn't be read, in words for the user.
public enum AudioReadError: LocalizedError, Equatable {
    case missing(String)
    case damaged
    case unsupported(String)
    case tooLong
    case outOfMemory

    public var errorDescription: String? {
        switch self {
        case .missing(let name): "The audio file \(name) isn't there any more."
        case .damaged: "This audio file is damaged and has no sound the app can read."
        case .unsupported(let reason): reason
        case .tooLong: "This audio file is too long. The limit is 8 hours."
        case .outOfMemory: "There isn't enough free memory to read this audio file."
        }
    }
}

/// Reads any supported audio file as 16 kHz mono samples.
enum AudioReader {
    static let longestAudio: TimeInterval = 8 * 3_600
    static let largestOggFile = 512 * 1_024 * 1_024
    private static let blockFrames = 65_536

    static func samples(of url: URL) throws -> [Float] {
        var result: [Float] = []
        try read(url) { result.append(contentsOf: $0) }
        return result
    }

    static func duration(of url: URL) throws -> TimeInterval {
        var frames = 0
        try read(url) { frames += $0.count }
        return Double(frames) / SpeechAudio.sampleRate
    }

    // MARK: Pieces of a recording

    /// Samples the AAC encoder puts before the sound. A plain AAC file has nowhere to note them, so
    /// they come back when it's read.
    static let pieceDelay = 2_112

    static func samples(of piece: RecordingPiece) throws -> [Float] {
        var result: [Float] = []
        try read(piece) { result.append(contentsOf: $0) }
        return result
    }

    /// Reads a piece without the encoder's extra samples at either end, so pieces that follow each
    /// other join up again.
    static func read(_ piece: RecordingPiece, _ handle: ([Float]) throws -> Void) throws {
        guard PieceName(fileName: piece.url.lastPathComponent) != nil else { return try read(piece.url, handle) }
        var toSkip = pieceDelay
        var left = Int((piece.duration * SpeechAudio.sampleRate).rounded())
        try read(piece.url) { samples in
            let skipped = min(toSkip, samples.count)
            toSkip -= skipped
            let kept = samples.dropFirst(skipped).prefix(left)
            left -= kept.count
            if !kept.isEmpty { try handle(Array(kept)) }
        }
    }

    /// The length of a piece whose recording was never finished.
    static func pieceDuration(of url: URL) throws -> TimeInterval {
        max(0, try duration(of: url) - Double(pieceDelay) / SpeechAudio.sampleRate)
    }

    // MARK: Any file

    /// Hands over the file in blocks, so an hour of audio never has to be in memory at once.
    static func read(_ url: URL, _ handle: ([Float]) throws -> Void) throws {
        guard FileManager.default.fileExists(atPath: url.path) else {
            throw AudioReadError.missing(url.lastPathComponent)
        }
        // The first bytes decide, since a voice note's name can be wrong.
        if try startsWithOgg(url) {
            try readOgg(url, handle)
        } else {
            try readWithCoreAudio(url, handle)
        }
    }

    private static func startsWithOgg(_ url: URL) throws -> Bool {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try file.read(upToCount: 4) == Data("OggS".utf8)
    }

    private static func readOgg(_ url: URL, _ handle: ([Float]) throws -> Void) throws {
        let size = try url.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
        guard size <= largestOggFile else { throw AudioReadError.tooLong }
        let stream = try OggOpusStream(data: try Data(contentsOf: url, options: .mappedIfSafe))
        guard stream.duration <= longestAudio else { throw AudioReadError.tooLong }
        let resampler = try Resampler(inputRate: OggOpusStream.sampleRate)
        try OpusDecoder.decode(stream) { try handle(resampler.process($0)) }
        try handle(resampler.finish())
    }

    private static func readWithCoreAudio(_ url: URL, _ handle: ([Float]) throws -> Void) throws {
        var opened: ExtAudioFileRef?
        let status = ExtAudioFileOpenURL(url as CFURL, &opened)
        guard status == noErr, let file = opened else {
            if status == kAudioFileUnsupportedFileTypeError || status == kAudioFileUnsupportedDataFormatError {
                throw AudioReadError.unsupported(
                    "The app can't read this kind of audio file. Use m4a, mp3, wav, aac or opus."
                )
            }
            throw AudioReadError.damaged
        }
        defer { ExtAudioFileDispose(file) }

        var stored = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        try check(
            ExtAudioFileGetProperty(file, kExtAudioFileProperty_FileDataFormat, &size, &stored),
            "Reading the audio format"
        )
        let channels = Int(stored.mChannelsPerFrame)
        guard (1...32).contains(channels), stored.mSampleRate > 0 else { throw AudioReadError.damaged }

        var wanted = AudioStreamBasicDescription.floatSamples(rate: SpeechAudio.sampleRate, channels: channels)
        try check(
            ExtAudioFileSetProperty(
                file, kExtAudioFileProperty_ClientDataFormat,
                UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &wanted
            ),
            "Setting up the audio conversion"
        )

        var block = [Float](repeating: 0, count: blockFrames * channels)
        var total = 0
        while true {
            var frames = UInt32(blockFrames)
            let status = block.withUnsafeMutableBytes { bytes -> OSStatus in
                var list = AudioBufferList(
                    mNumberBuffers: 1,
                    mBuffers: AudioBuffer(
                        mNumberChannels: UInt32(channels),
                        mDataByteSize: UInt32(bytes.count),
                        mData: bytes.baseAddress
                    )
                )
                return ExtAudioFileRead(file, &frames, &list)
            }
            if status != noErr {
                // A file that was cut short still has everything before the cut.
                if total > 0 { return }
                throw AudioReadError.damaged
            }
            if frames == 0 { break }
            total += Int(frames)
            guard Double(total) / SpeechAudio.sampleRate <= longestAudio else { throw AudioReadError.tooLong }
            let mono = block.withUnsafeBufferPointer { all in
                Mixdown.deinterleavedMono(
                    UnsafeBufferPointer(rebasing: all[0..<(Int(frames) * channels)]), channels: channels
                )
            }
            try handle(mono)
        }
        if total == 0 { throw AudioReadError.damaged }
    }
}

extension AudioStreamBasicDescription {
    /// Interleaved 32-bit float samples.
    static func floatSamples(rate: Double, channels: Int) -> AudioStreamBasicDescription {
        let bytes = UInt32(MemoryLayout<Float>.size * channels)
        return AudioStreamBasicDescription(
            mSampleRate: rate,
            mFormatID: kAudioFormatLinearPCM,
            mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagsNativeEndian,
            mBytesPerPacket: bytes,
            mFramesPerPacket: 1,
            mBytesPerFrame: bytes,
            mChannelsPerFrame: UInt32(channels),
            mBitsPerChannel: 32,
            mReserved: 0
        )
    }
}
