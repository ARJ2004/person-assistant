import AVFoundation

/// The one format everything is kept in: what the speech models expect, and small on disk.
enum SpeechAudio {
    static let sampleRate = 16_000.0
}

/// Turns a stream of mono samples at any rate into 16 kHz mono, keeping its state between calls so
/// there are no clicks where two blocks meet.
final class Resampler {
    let inputRate: Double
    private let converter: AVAudioConverter?
    private let inputFormat: AVAudioFormat
    private let outputFormat: AVAudioFormat

    init(inputRate: Double) throws {
        guard inputRate.isFinite, inputRate >= 1_000, inputRate <= 1_000_000,
              let input = AVAudioFormat(standardFormatWithSampleRate: inputRate, channels: 1),
              let output = AVAudioFormat(standardFormatWithSampleRate: SpeechAudio.sampleRate, channels: 1)
        else { throw AudioReadError.unsupported("This audio has a sample rate the app can't use.") }
        self.inputRate = inputRate
        inputFormat = input
        outputFormat = output
        if inputRate == SpeechAudio.sampleRate {
            converter = nil
        } else {
            guard let made = AVAudioConverter(from: input, to: output) else {
                throw AudioReadError.unsupported("macOS can't convert audio at \(Int(inputRate)) Hz.")
            }
            converter = made
        }
    }

    func process(_ samples: [Float]) throws -> [Float] {
        guard let converter else { return samples }
        guard !samples.isEmpty else { return [] }
        guard let input = AVAudioPCMBuffer(
            pcmFormat: inputFormat, frameCapacity: AVAudioFrameCount(samples.count)
        ), let channel = input.floatChannelData?[0] else { throw AudioReadError.outOfMemory }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { source in
            if let base = source.baseAddress { channel.update(from: base, count: source.count) }
        }
        return try run(converter, input: input, ended: false)
    }

    /// The last few samples still inside the converter. It can't be used after this.
    func finish() throws -> [Float] {
        guard let converter else { return [] }
        return try run(converter, input: nil, ended: true)
    }

    private func run(_ converter: AVAudioConverter, input: AVAudioPCMBuffer?, ended: Bool) throws -> [Float] {
        var pending = input
        let ratio = SpeechAudio.sampleRate / inputRate
        let capacity = AVAudioFrameCount(Double(input?.frameLength ?? 0) * ratio) + 1_024
        var result: [Float] = []
        while true {
            guard let output = AVAudioPCMBuffer(pcmFormat: outputFormat, frameCapacity: capacity) else {
                throw AudioReadError.outOfMemory
            }
            var failure: NSError?
            let status = converter.convert(to: output, error: &failure) { _, state in
                if let buffer = pending {
                    pending = nil
                    state.pointee = .haveData
                    return buffer
                }
                state.pointee = ended ? .endOfStream : .noDataNow
                return nil
            }
            if let failure { throw failure }
            if status == .error { throw AudioReadError.damaged }
            if let channel = output.floatChannelData?[0], output.frameLength > 0 {
                result.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
            }
            // Anything other than a full buffer means it has nothing more to give for now.
            if status != .haveData || output.frameLength == 0 { return result }
        }
    }
}

enum Mixdown {
    /// Averages the channels that carry sound. A microphone on input 1 of an 8-channel interface
    /// would otherwise come out eight times too quiet.
    static func mono(_ channels: [UnsafeBufferPointer<Float>]) -> [Float] {
        guard let first = channels.first else { return [] }
        if channels.count == 1 { return Array(first) }
        let live = channels.filter { channel in channel.contains { abs($0) > 1e-6 } }
        guard let lead = live.first else { return [Float](repeating: 0, count: first.count) }
        if live.count == 1 { return Array(lead) }
        let scale = 1 / Float(live.count)
        return (0..<first.count).map { frame in
            var sum: Float = 0
            for channel in live { sum += channel[frame] }
            return sum * scale
        }
    }

    static func mono(_ buffer: AVAudioPCMBuffer) -> [Float] {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return [] }
        let frames = Int(buffer.frameLength)
        let count = Int(buffer.format.channelCount)
        if buffer.format.isInterleaved, count > 1 {
            let all = UnsafeBufferPointer(start: data[0], count: frames * count)
            return deinterleavedMono(all, channels: count)
        }
        return mono((0..<count).map { UnsafeBufferPointer(start: data[$0], count: frames) })
    }

    static func deinterleavedMono(_ samples: UnsafeBufferPointer<Float>, channels: Int) -> [Float] {
        guard channels > 0 else { return [] }
        if channels == 1 { return Array(samples) }
        let frames = samples.count / channels
        let separated = (0..<channels).map { channel in
            (0..<frames).map { samples[$0 * channels + channel] }
        }
        return withPointers(to: separated) { mono($0) }
    }

    private static func withPointers<Result>(
        to arrays: [[Float]],
        _ body: ([UnsafeBufferPointer<Float>]) -> Result
    ) -> Result {
        func next(_ index: Int, _ found: [UnsafeBufferPointer<Float>]) -> Result {
            guard index < arrays.count else { return body(found) }
            return arrays[index].withUnsafeBufferPointer { next(index + 1, found + [$0]) }
        }
        return next(0, [])
    }
}

enum Loudness {
    static func rms(_ samples: ArraySlice<Float>) -> Float {
        guard !samples.isEmpty else { return 0 }
        var sum: Float = 0
        for sample in samples { sum += sample * sample }
        return (sum / Float(samples.count)).squareRoot()
    }

    static func peak(_ samples: [Float]) -> Float {
        samples.reduce(0) { max($0, abs($1)) }
    }

    /// Decibels below full scale, never less than -120.
    static func decibels(_ level: Float) -> Float {
        level > 1e-6 ? 20 * log10(level) : -120
    }
}
