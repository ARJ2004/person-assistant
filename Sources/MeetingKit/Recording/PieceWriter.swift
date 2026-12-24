import AudioToolbox
import Foundation

/// Writes one track as a row of short AAC files.
///
/// The files are ADTS: each small block stands on its own, so a file that was never closed still
/// plays up to its last block. An .m4a would be lost whole, because its index is written at the end.
/// Not thread-safe: its track's queue is the only one that uses it.
final class PieceWriter {
    static let bitRate: UInt32 = 64_000

    private let folder: URL
    private let track: RecordingTrack
    private let pieceFrames: Int
    private let bitRate: UInt32
    /// A hole this long starts a new piece, so later speech keeps its place in time.
    private let longestGap: TimeInterval = 0.5
    private let longestDrift: TimeInterval = 0.1
    /// More sound than time has passed: a device was faster than it said. What follows starts a new
    /// piece in the right place, or the rest of the recording would be late against the other track.
    private let longestLead: TimeInterval = 1.5
    private let longestLeadBetweenPieces: TimeInterval = 0.3

    private(set) var pieces: [RecordingPiece] = []
    private var open: OpenPiece?
    private var lastNumber = 0

    private struct OpenPiece {
        let url: URL
        let file: ExtAudioFileRef
        let start: TimeInterval
        var frames = 0
        var end: TimeInterval { start + Double(frames) / SpeechAudio.sampleRate }
    }

    init(folder: URL, track: RecordingTrack, pieceLength: TimeInterval = 60, bitRate: UInt32 = PieceWriter.bitRate) {
        self.folder = folder
        self.track = track
        self.bitRate = bitRate
        pieceFrames = max(1, Int(pieceLength * SpeechAudio.sampleRate))
    }

    deinit { closePiece() }

    /// Adds 16 kHz samples whose last one was heard at `end`, in seconds of recording time.
    func append(_ samples: [Float], endingAt end: TimeInterval) throws {
        guard !samples.isEmpty else { return }
        let heardFrom = end - Double(samples.count) / SpeechAudio.sampleRate
        if let current = open {
            let gap = heardFrom - current.end
            if gap > longestGap || gap < -longestLead { closePiece() }
        }

        var rest = samples[...]
        while !rest.isEmpty {
            if open == nil {
                let written = samples.count - rest.count
                try startPiece(at: heardFrom + Double(written) / SpeechAudio.sampleRate)
            }
            guard var current = open else { return }
            let count = min(rest.count, pieceFrames - current.frames)
            do {
                try write(rest.prefix(count), to: current.file)
            } catch {
                closePiece()
                throw error
            }
            current.frames += count
            open = current
            rest = rest.dropFirst(count)
            if current.frames >= pieceFrames { closePiece() }
        }
    }

    func closePiece() {
        guard let current = open else { return }
        open = nil
        ExtAudioFileDispose(current.file)
        if current.frames > 0 {
            pieces.append(RecordingPiece(
                url: current.url,
                startOffset: current.start,
                duration: Double(current.frames) / SpeechAudio.sampleRate
            ))
        } else {
            try? FileManager.default.removeItem(at: current.url)
        }
    }

    private func startPiece(at heardFrom: TimeInterval) throws {
        // Two pieces that follow each other should meet exactly, unless the clocks have moved apart.
        let start = pieces.last.map { last in
            (-longestLeadBetweenPieces...longestDrift).contains(heardFrom - last.end) ? last.end : heardFrom
        } ?? heardFrom
        lastNumber += 1
        let name = PieceName(track: track, number: lastNumber, startOffset: start)
        let url = folder.appendingPathComponent(name.fileName)

        var stored = AudioStreamBasicDescription()
        stored.mSampleRate = SpeechAudio.sampleRate
        stored.mFormatID = kAudioFormatMPEG4AAC
        stored.mChannelsPerFrame = 1
        var made: ExtAudioFileRef?
        try check(
            ExtAudioFileCreateWithURL(
                url as CFURL, kAudioFileAAC_ADTSType, &stored, nil,
                AudioFileFlags.eraseFile.rawValue, &made
            ),
            "Creating an audio file"
        )
        guard let file = made else { throw AudioReadError.damaged }
        do {
            var given = AudioStreamBasicDescription.floatSamples(rate: SpeechAudio.sampleRate, channels: 1)
            try check(
                ExtAudioFileSetProperty(
                    file, kExtAudioFileProperty_ClientDataFormat,
                    UInt32(MemoryLayout<AudioStreamBasicDescription>.size), &given
                ),
                "Setting up the audio file"
            )
            setBitRate(of: file)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        } catch {
            ExtAudioFileDispose(file)
            try? FileManager.default.removeItem(at: url)
            throw error
        }
        open = OpenPiece(url: url, file: file, start: name.startOffset)
    }

    /// The encoder's own choice is fine too, so a refusal isn't an error.
    private func setBitRate(of file: ExtAudioFileRef) {
        var converter: AudioConverterRef?
        var size = UInt32(MemoryLayout<AudioConverterRef?>.size)
        guard ExtAudioFileGetProperty(file, kExtAudioFileProperty_AudioConverter, &size, &converter) == noErr,
              let converter
        else { return }
        // Not every version of the encoder goes this high at 16 kHz, so the next lower one is tried too.
        let isSet = [bitRate, bitRate * 3 / 4].contains { rate in
            var rate = rate
            return AudioConverterSetProperty(
                converter, kAudioConverterEncodeBitRate, UInt32(MemoryLayout<UInt32>.size), &rate
            ) == noErr
        }
        guard isSet else { return }
        // Tells the file that its converter has changed.
        var noConfiguration: UnsafeRawPointer?
        ExtAudioFileSetProperty(
            file, kExtAudioFileProperty_ConverterConfig,
            UInt32(MemoryLayout<UnsafeRawPointer?>.size), &noConfiguration
        )
    }

    private func write(_ samples: ArraySlice<Float>, to file: ExtAudioFileRef) throws {
        try samples.withUnsafeBufferPointer { source in
            var list = AudioBufferList(
                mNumberBuffers: 1,
                mBuffers: AudioBuffer(
                    mNumberChannels: 1,
                    mDataByteSize: UInt32(source.count * MemoryLayout<Float>.size),
                    mData: UnsafeMutableRawPointer(mutating: source.baseAddress)
                )
            )
            try check(ExtAudioFileWrite(file, UInt32(source.count), &list), "Saving audio")
        }
    }
}
