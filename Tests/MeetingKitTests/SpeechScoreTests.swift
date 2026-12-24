import Foundation
import WhisperKit
import XCTest
@testable import MeetingKit

/// Runs one model over open samples of real speech and writes down what it heard, for Scripts/speech-score.py.
/// Only when SPEECH_SAMPLES is set, because it downloads models and takes many minutes. See docs/SPEECH.md.
final class SpeechScoreTests: FolderTestCase {
    private struct Samples: Decodable {
        struct Words: Decodable { let said: [String]; let never: [String] }
        struct Call: Decodable { let name: String; let file: String; let words: Words }
        let calls: [Call]
    }

    private struct Row: Encodable {
        struct Line: Encodable {
            let start, end: Double
            let text: String
            let noSpeech, confidence, compression, loudness: Float
        }
        let model, pass, call: String
        let start, end: Double
        let language: String
        let sureness: Double
        let lines: [Line]
        let seconds: Double
    }

    /// One way of asking, written as "en+pause=0.6+words".
    private struct Pass {
        let name: String
        private var parts: [String: String] = [:]
        init(_ name: String) {
            self.name = name
            for part in name.split(separator: "+") {
                let pair = part.split(separator: "=", maxSplits: 1).map(String.init)
                parts[pair[0]] = pair.count > 1 ? pair[1] : ""
            }
        }
        func has(_ key: String) -> Bool { parts[key] != nil }
        func number(_ key: String) -> Double? { parts[key].flatMap(Double.init) }
        func wants(_ call: String) -> Bool { parts["calls"].map { $0.split(separator: ",").contains(Substring(call)) } ?? true }
        var languages: [String] { has("en") ? ["en"] : has("hi") ? ["hi"] : ["en", "hi"] }
    }

    private static let models: [String: SpeechModel] = {
        let turbo = SpeechModel.multilingual
        func argmax(_ folder: String, size: Int64) -> SpeechModel {
            SpeechModel(
                id: folder, name: folder, summary: "", downloadSize: size, credit: "", language: .detected,
                sources: [ModelSource(repository: "argmaxinc/whisperkit-coreml", revision: turbo.sources[0].revision, folder: folder)]
                    + turbo.sources.dropFirst()
            )
        }
        func apex(_ folder: String?, _ files: [String]? = nil) -> ModelSource {
            ModelSource(
                repository: "kumargaurav9013/whisper-hindi2hinglish-apex-coreml",
                revision: "668ef2d23517d6f3da41622aff6b46089e466104", folder: folder, keepsPath: true, files: files
            )
        }
        let others = [
            argmax("openai_whisper-large-v3-v20240930", size: 1_620_000_000),
            argmax("openai_whisper-large-v3_947MB", size: 948_000_000),
            argmax("openai_whisper-large-v3", size: 3_090_000_000),
            SpeechModel(
                id: "apex", name: "apex", summary: "", downloadSize: 838_000_000, credit: "", language: .fixed("en"),
                sources: ["AudioEncoder", "TextDecoder", "MelSpectrogram"].map { apex($0 + ".mlmodelc") }
                    + [apex(nil, ["config.json", "generation_config.json", "tokenizer.json", "tokenizer_config.json"])]
            )
        ]
        return Dictionary(uniqueKeysWithValues: (SpeechModel.all + others).map { ($0.id, $0) })
    }()

    /// The Macs of GitHub have no Neural Engine, and their processors alone are slower than speech.
    private static func compute(_ name: String?) -> ModelComputeOptions? {
        switch name {
        case "gpu": ModelComputeOptions(melCompute: .cpuAndGPU, audioEncoderCompute: .cpuAndGPU, textDecoderCompute: .cpuAndGPU)
        case "encoder": ModelComputeOptions(melCompute: .cpuAndGPU, audioEncoderCompute: .cpuAndGPU, textDecoderCompute: .cpuOnly)
        case "cpu": ModelComputeOptions(melCompute: .cpuOnly, audioEncoderCompute: .cpuOnly, textDecoderCompute: .cpuOnly)
        default: nil
        }
    }

    func testWritesDownWhatAModelHears() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let place = environment["SPEECH_SAMPLES"] else { throw XCTSkip("Set SPEECH_SAMPLES to run this") }
        let samples = URL(fileURLWithPath: place)
        let calls = try JSONDecoder().decode(Samples.self, from: Data(contentsOf: samples.appendingPathComponent("samples.json"))).calls
        let model = try XCTUnwrap(Self.models[environment["SPEECH_MODEL"] ?? ""])
        let passes = (environment["SPEECH_PASSES"] ?? "auto").split(separator: " ").map { Pass(String($0)) }
        let results = URL(fileURLWithPath: try XCTUnwrap(environment["SPEECH_RESULTS"]))
        let end = Date().addingTimeInterval((Double(environment["SPEECH_MINUTES"] ?? "") ?? 22) * 60)

        let store = SpeechModelStore(folder: folder.appendingPathComponent("models"))
        try await store.download(model)
        let loading = Date()
        let engine = try await WhisperEngine(model: model, folder: store.location(of: model), compute: Self.compute(environment["SPEECH_COMPUTE"]))
        print("SCORE \(model.id) loaded in \(Int(Date().timeIntervalSince(loading))) s")
        FileManager.default.createFile(atPath: results.path, contents: nil)
        let file = try FileHandle(forWritingTo: results)

        for pass in passes {
            for call in calls where pass.wants(call.name) {
                let started = Date()
                var audio = try AudioReader.samples(of: samples.appendingPathComponent(call.file))
                if let until = pass.number("until") { audio = Array(audio.prefix(Int(until * 16_000))) }
                if let rate = pass.number("rate") { audio = try saved(audio, bitRate: UInt32(rate)) }
                var settings = SpeechChunker.Settings()
                if let pause = pass.number("pause") { settings.pause = pause }
                if let padding = pass.number("pad") { settings.padding = padding }
                if let longest = pass.number("longest") { settings.longestChunk = longest }
                // As it was before: at the quietest moment.
                if pass.has("quietest") { settings.shortestSentenceBreak = 1_000 }
                engine.choices = WhisperChoices()
                if let retries = pass.number("retries") { engine.choices.retries = Int(retries) }
                if pass.has("nologprob") { engine.choices.logProbThreshold = nil }
                var chunker = SpeechChunker(settings: settings)
                let stretches = chunker.add(audio, at: 0) + chunker.finish()
                for stretch in stretches {
                    guard Date() < end else { return print("SCORE out of time in \(pass.name) \(call.name)") }
                    let began = Date()
                    let sound = pass.has("level") ? Self.evened(stretch.samples) : stretch.samples
                    var guess = LanguageGuess(code: "", probability: 0)
                    if pass.has("detect") { guess = try await engine.language(of: sound, among: ["en", "hi"]) }
                    let words = pass.has("words") ? call.words.said + call.words.never : pass.has("never") ? call.words.never : []
                    let heard = pass.has("only") ? [] : try await engine.transcribe(sound, languages: pass.languages, words: words.sorted())
                    let row = Row(
                        model: model.id, pass: pass.name, call: call.name, start: stretch.start,
                        end: stretch.start + Double(stretch.samples.count) / 16_000,
                        language: guess.code, sureness: guess.probability,
                        lines: heard.map {
                            .init(start: $0.start + stretch.start, end: $0.end + stretch.start, text: $0.text, noSpeech: $0.noSpeech,
                                  confidence: $0.confidence, compression: $0.compression, loudness: $0.loudness)
                        },
                        seconds: Date().timeIntervalSince(began)
                    )
                    try file.write(contentsOf: try JSONEncoder().encode(row) + Data("\n".utf8))
                }
                print("SCORE \(model.id) \(pass.name) \(call.name): \(stretches.count) stretches, \(audio.count / 16_000) s in \(Int(Date().timeIntervalSince(started))) s")
            }
        }
    }

    /// Through the same encoder as a recording.
    private func saved(_ audio: [Float], bitRate: UInt32) throws -> [Float] {
        let place = folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let writer = PieceWriter(folder: place, track: .call, bitRate: bitRate)
        for offset in stride(from: 0, to: audio.count, by: 1_600) {
            let end = min(offset + 1_600, audio.count)
            try writer.append(Array(audio[offset..<end]), endingAt: Double(end) / 16_000)
        }
        writer.closePiece()
        var result: [Float] = []
        for piece in writer.pieces { try AudioReader.read(piece) { result += $0 } }
        return result
    }

    private static func evened(_ samples: [Float]) -> [Float] {
        let loud = samples.map(abs).sorted()[Int(Double(samples.count) * 0.98)]
        let gain = min(12, 0.3 / max(loud, 1e-5))
        return samples.map { max(-1, min(1, $0 * gain)) }
    }
}
