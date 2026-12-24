import Foundation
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
            var other: String?
            let noSpeech, confidence, compression, loudness: Float
        }
        let model, pass, call: String
        let start, end: Double
        let language: String
        let sureness: Double
        let lines: [Line]
        let seconds: Double
        /// Which part of the call this and the rows before it are about.
        let from, until: Double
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
        let others = [
            argmax("openai_whisper-large-v3-v20240930", size: 1_620_000_000),
            argmax("openai_whisper-large-v3_947MB", size: 948_000_000),
            argmax("openai_whisper-large-v3", size: 3_090_000_000),
            SpeechModel.apex
        ]
        return Dictionary(uniqueKeysWithValues: (SpeechModel.all + others).map { ($0.id, $0) })
    }()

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
        FileManager.default.createFile(atPath: results.path, contents: nil)
        let file = try FileHandle(forWritingTo: results)
        guard model.parts.count == 1 else {
            return try await likeTheApp(model, store: store, samples: samples, calls: calls, passes: passes, file: file)
        }
        let loading = Date()
        let engine = try await WhisperEngine(model: model, folder: store.location(of: model))
        print("SCORE \(model.id) loaded in \(Int(Date().timeIntervalSince(loading))) s")

        for pass in passes {
            for call in calls where pass.wants(call.name) {
                let started = Date()
                var audio = try AudioReader.samples(of: samples.appendingPathComponent(call.file))
                if let until = pass.number("until") { audio = Array(audio.prefix(Int(until * 16_000))) }
                if let rate = pass.number("rate") { audio = try recorded(audio, bitRate: UInt32(rate)).flatMap(AudioReader.samples(of:)) }
                var settings = SpeechChunker.Settings()
                if let pause = pass.number("pause") { settings.pause = pause }
                if let padding = pass.number("pad") { settings.padding = padding }
                if let longest = pass.number("longest") { settings.longestChunk = longest }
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
                        seconds: Date().timeIntervalSince(began), from: 0, until: stretch.end
                    )
                    try file.write(contentsOf: try JSONEncoder().encode(row) + Data("\n".utf8))
                }
                print("SCORE \(model.id) \(pass.name) \(call.name): \(stretches.count) stretches, \(audio.count / 16_000) s in \(Int(Date().timeIntervalSince(started))) s")
            }
        }
    }

    /// The whole way of a recording: written down as the app does, then turned into text by both models.
    private func likeTheApp(
        _ model: SpeechModel, store: SpeechModelStore, samples: URL, calls: [Samples.Call], passes: [Pass], file: FileHandle
    ) async throws {
        let transcriber = Transcriber(store: store)
        for pass in passes {
            for call in calls where pass.wants(call.name) {
                var audio = try AudioReader.samples(of: samples.appendingPathComponent(call.file))
                let from = pass.number("from") ?? 0, until = min(pass.number("until") ?? .infinity, Double(audio.count) / 16_000)
                audio = Array(audio[Int(from * 16_000)..<Int(until * 16_000)])
                let pieces = try recorded(audio, bitRate: pass.number("rate").map(UInt32.init) ?? PieceWriter.bitRate)
                let words = pass.has("words") ? (call.words.said + call.words.never).sorted() : []
                let started = Date()
                let heard = try await transcriber.transcribe(
                    RecordingResult(micPieces: [], callPieces: pieces, duration: Double(audio.count) / 16_000), model: model,
                    options: TranscriptionOptions(separatesSpeakers: false, words: words)
                ) { progress in
                    if progress.stage == .preparingModel { print("SCORE loading at \(progress.fraction) after \(Int(Date().timeIntervalSince(started))) s") }
                }
                let seconds = Date().timeIntervalSince(started)
                for (index, line) in heard.enumerated() {
                    let row = Row(
                        model: model.id, pass: pass.name, call: call.name, start: line.start + from, end: line.end + from, language: "", sureness: 0,
                        lines: [.init(start: line.start + from, end: line.end + from, text: line.text, other: line.otherText,
                                      noSpeech: 0, confidence: 0, compression: 0, loudness: 0)],
                        seconds: index == 0 ? seconds : 0, from: from, until: until
                    )
                    try file.write(contentsOf: try JSONEncoder().encode(row) + Data("\n".utf8))
                }
                print("SCORE \(model.id) \(pass.name) \(call.name): \(audio.count / 16_000) s in \(Int(seconds)) s")
            }
        }
    }

    /// Through the same encoder as a recording.
    private func recorded(_ audio: [Float], bitRate: UInt32) throws -> [RecordingPiece] {
        let place = folder.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
        let writer = PieceWriter(folder: place, track: .call, bitRate: bitRate)
        for offset in stride(from: 0, to: audio.count, by: 1_600) {
            let end = min(offset + 1_600, audio.count)
            try writer.append(Array(audio[offset..<end]), endingAt: Double(end) / 16_000)
        }
        writer.closePiece()
        return writer.pieces
    }

    private static func evened(_ samples: [Float]) -> [Float] {
        let loud = samples.map(abs).sorted()[Int(Double(samples.count) * 0.98)]
        let gain = min(12, 0.3 / max(loud, 1e-5))
        return samples.map { max(-1, min(1, $0 * gain)) }
    }
}
