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
        // The odd name is WhisperKit's own.
        let found = try await kit.detectLangauge(audioArray: samples)
        return LanguageGuess(code: found.language, probability: Double(exp(found.langProbs[found.language] ?? 0)))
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
            promptTokens: prompt(of: words),
            suppressBlank: true
        )
        let results = try await kit.transcribe(audioArray: samples, decodeOptions: options)
        let length = Double(samples.count) / SpeechAudio.sampleRate
        let writesEnglishLetters = if case .fixed = language { true } else { false }
        return results.flatMap(\.segments).compactMap { segment in
            let start = min(max(0, Double(segment.start)), length)
            let end = min(max(start, Double(segment.end)), length)
            guard end > start || !segment.text.isEmpty else { return nil }
            let from = Int(start * SpeechAudio.sampleRate)
            let to = max(from, min(samples.count, Int(end * SpeechAudio.sampleRate)))
            return RawSegment(
                start: start,
                end: end,
                text: writesEnglishLetters ? OtherScripts.removed(from: segment.text)
                    : segment.text.trimmingCharacters(in: .whitespacesAndNewlines),
                noSpeech: segment.noSpeechProb,
                confidence: segment.avgLogprob,
                compression: segment.compressionRatio,
                loudness: Loudness.decibels(Loudness.rms(samples[from..<to]))
            )
        }
    }

    func unload() async { await kit.unloadModels() }

    /// WhisperKit counts the prompt and the answer together, up to 224 tokens, and half a minute of fast talk needs
    /// about 150. A long prompt would cut the end off.
    private static let longestPrompt = 60

    /// The words as a list, as many as fit.
    private func prompt(of words: [String]) -> [Int]? {
        var tokens: [Int] = []
        for word in words {
            let next = tokenizer.encode(text: (tokens.isEmpty ? " " : ", ") + word)
                .filter { $0 < tokenizer.specialTokens.specialTokenBegin }
            guard tokens.count + next.count <= Self.longestPrompt else { break }
            tokens += next
        }
        return tokens.isEmpty ? nil : tokens
    }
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
