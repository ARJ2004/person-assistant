import Foundation
import SpeakerKit
import WhisperKit

/// Tells speakers apart with Pyannote's models through SpeakerKit.
final class PyannoteSeparator: SpeakerSeparator, @unchecked Sendable {
    private let kit: SpeakerKit

    init(folder: URL) async throws {
        let configuration = PyannoteConfig(
            modelFolder: folder.path, download: false, load: false, verbose: false, logLevel: .error
        )
        // Named here so that they are the ones in the catalogue on every version of macOS.
        configuration.diarizer = SpeakerKitDiarizer.pyannote(
            config: configuration,
            segmenterModelInfo: .segmenter(variant: "W32A32"),
            embedderModelInfo: .embedder(variant: "W8A16"),
            pldaModelInfo: .plda()
        )
        kit = try await SpeakerKit(configuration)
    }

    func turns(in samples: [Float]) async throws -> [SpeakerTurn] {
        let result = try await kit.diarize(audioArray: samples)
        await kit.unloadModels()
        return result.segments.compactMap { segment in
            guard let speaker = segment.speaker.speakerId else { return nil }
            return SpeakerTurn(start: Double(segment.startTime), end: Double(segment.endTime), speaker: speaker)
        }
    }
}
