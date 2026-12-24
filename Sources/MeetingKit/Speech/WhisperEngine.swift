import CoreML
import Foundation
import WhisperKit

/// How the model is asked. The defaults are the ones that did best in docs/SPEECH.md.
struct WhisperChoices: Equatable, Sendable {
    /// Tries again with more chance in it when the text repeats itself or the model is unsure.
    var retries = 3
    var logProbThreshold: Float? = -1
    var windowClipTime: Float = 1
}

/// Which language a stretch is in.
struct LanguageGuess: Equatable, Sendable {
    let code: String
    /// How sure the model is, from 0 to 1, among the languages it could choose from.
    let probability: Double
}

/// Whisper through WhisperKit, reading only files that are already on this Mac.
final class WhisperEngine: SpeechEngine, @unchecked Sendable {
    // The transcriber gives it one stretch at a time.
    private let kit: WhisperKit
    private let language: SpeechModel.Language
    private let tokenizer: WhisperTokenizer
    var choices = WhisperChoices()

    init(model: SpeechModel, folder: URL, compute: ModelComputeOptions? = nil) async throws {
        let configuration = WhisperKitConfig(
            modelFolder: folder.path,
            tokenizerFolder: folder,
            computeOptions: compute,
            verbose: false,
            logLevel: .error,
            // Loads the parts of a large model one at a time, which keeps the peak of memory down.
            prewarm: model.downloadSize > 400_000_000,
            load: true,
            download: false
        )
        kit = try await WhisperKit(configuration)
        guard let tokenizer = kit.tokenizer else { throw TranscriptionError.modelBroken(model.name) }
        self.tokenizer = tokenizer
        language = model.language
    }

    func language(of samples: [Float], among languages: [String]) async throws -> LanguageGuess {
        kit.tokenizer = LimitedLanguageTokenizer(tokenizer, languages: languages)
        let found = try await kit.detectLangauge(audioArray: samples)
        return LanguageGuess(code: found.language, probability: Double(exp(found.langProbs[found.language] ?? 0)))
    }

    func transcribe(_ samples: [Float], languages: [String]) async throws -> [RawSegment] {
        try await transcribe(samples, languages: languages, words: [])
    }

    func transcribe(_ samples: [Float], languages: [String], words: [String]) async throws -> [RawSegment] {
        let code: String?
        switch language {
        case .fixed(let fixed): code = fixed
        case .detected: code = languages.count == 1 ? languages.first : nil
        }
        if code == nil { kit.tokenizer = LimitedLanguageTokenizer(tokenizer, languages: languages) }
        let options = DecodingOptions(
            task: .transcribe,
            language: code,
            temperature: 0,
            temperatureFallbackCount: choices.retries,
            usePrefillPrompt: true,
            detectLanguage: code == nil,
            skipSpecialTokens: true,
            withoutTimestamps: false,
            windowClipTime: choices.windowClipTime,
            promptTokens: words.isEmpty ? nil : tokenizer.encode(text: " " + words.joined(separator: ", ") + "."),
            suppressBlank: true,
            logProbThreshold: choices.logProbThreshold
        )
        let results = try await kit.transcribe(audioArray: samples, decodeOptions: options)
        let length = Double(samples.count) / SpeechAudio.sampleRate
        return results.flatMap(\.segments).compactMap { segment in
            let start = min(max(0, Double(segment.start)), length)
            let end = min(max(start, Double(segment.end)), length)
            guard end > start || !segment.text.isEmpty else { return nil }
            let from = Int(start * SpeechAudio.sampleRate)
            let to = max(from, min(samples.count, Int(end * SpeechAudio.sampleRate)))
            return RawSegment(
                start: start,
                end: end,
                text: segment.text.trimmingCharacters(in: .whitespacesAndNewlines),
                noSpeech: segment.noSpeechProb,
                confidence: segment.avgLogprob,
                compression: segment.compressionRatio,
                loudness: Loudness.decibels(Loudness.rms(samples[from..<to]))
            )
        }
    }

    func unload() async { await kit.unloadModels() }
}

/// Lets Whisper choose between a few languages only. Left alone, it often takes Hindi for Urdu and
/// writes it in Arabic script.
private struct LimitedLanguageTokenizer: WhisperTokenizer {
    private let base: WhisperTokenizer
    let allLanguageTokens: Set<Int>

    init(_ base: WhisperTokenizer, languages: [String]) {
        self.base = base
        let wanted = Set(languages.compactMap { base.convertTokenToId("<|\($0)|>") })
            .intersection(base.allLanguageTokens)
        allLanguageTokens = wanted.isEmpty ? base.allLanguageTokens : wanted
    }

    var specialTokens: SpecialTokens { base.specialTokens }
    func encode(text: String) -> [Int] { base.encode(text: text) }
    func decode(tokens: [Int]) -> String { base.decode(tokens: tokens) }
    func convertTokenToId(_ token: String) -> Int? { base.convertTokenToId(token) }
    func convertIdToToken(_ id: Int) -> String? { base.convertIdToToken(id) }
    func splitToWordTokens(tokenIds: [Int]) -> (words: [String], wordTokens: [[Int]]) {
        base.splitToWordTokens(tokenIds: tokenIds)
    }
}
