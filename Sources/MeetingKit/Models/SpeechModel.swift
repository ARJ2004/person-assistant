import Foundation

/// A model that runs on this Mac, and where its files come from.
public struct SpeechModel: Identifiable, Hashable, Sendable {
    public let id: String
    public let name: String
    /// What it's good for, in a sentence for the user.
    public let summary: String
    /// Bytes to download, give or take a little.
    public let downloadSize: Int64
    /// Who made it and under which licence. Show this wherever the app lists its credits.
    public let credit: String

    let language: Language
    let sources: [ModelSource]
    /// What it hears best, when it's one of two that work together. Nil for the rest.
    public internal(set) var share: String?
    /// The models this one is made of, when it's more than one.
    var madeOf: [SpeechModel] = []
    /// Models that did this one's work before it. They go on doing it until this one is downloaded.
    var older: [SpeechModel] = []

    /// What to download for this model: itself, or the models that work together under its name.
    public var parts: [SpeechModel] { madeOf.isEmpty ? [self] : madeOf }

    enum Language: Hashable, Sendable {
        /// The model wants this language code whatever is spoken.
        case fixed(String)
        /// The model works out the language of each stretch of speech.
        case detected
    }

    public static func == (left: SpeechModel, right: SpeechModel) -> Bool { left.id == right.id }
    public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Files to take from one Hugging Face repository, at a fixed revision so they can't change.
struct ModelSource: Hashable, Sendable {
    let repository: String
    let revision: String
    /// The folder to take. Its own name is left out of the path on this Mac when `keepsPath` is false.
    var folder: String?
    var keepsPath = false
    /// Only these files of the folder, or everything when nil.
    var files: [String]?
}

extension SpeechModel {
    /// The models to offer, best first for mixed Hindi and English.
    public static let all: [SpeechModel] = [best, multilingual, small, hinglish]

    /// Two models that share the work: one for English, one for Hindi and for both in one breath.
    public static let best = SpeechModel(
        id: "best",
        name: "Best for calls in English and Hindi",
        summary: "Uses two models, one after the other, and keeps the better text for each stretch. Writes Hindi words in English letters.",
        downloadSize: multilingual.downloadSize + apex.downloadSize,
        credit: "\(multilingual.credit) \(apex.credit)",
        language: .detected,
        sources: [],
        madeOf: [hears("English", multilingual), hears("Hindi and mixed sentences", apex)]
    )

    private static func hears(_ share: String, _ model: SpeechModel) -> SpeechModel {
        var model = model
        model.share = share
        return model
    }

    /// The half of `best` that hears Hindi, and Hindi and English in one sentence.
    static let apex = SpeechModel(
        id: "hinglish-apex",
        name: "Hindi and English mixed",
        summary: "Writes Hindi words in English letters.",
        downloadSize: 837_000_000,
        credit: "Whisper-Hindi2Hinglish-Apex by Oriserve, converted by kumargaurav9013. Apache 2.0.",
        // Its card says to ask for English: that is how it was trained to write Hinglish.
        language: .fixed("en"),
        sources: ["AudioEncoder.mlmodelc", "TextDecoder.mlmodelc", "MelSpectrogram.mlmodelc"].map {
            ModelSource(repository: apexRepository, revision: apexRevision, folder: $0, keepsPath: true)
        } + [
            ModelSource(
                repository: apexRepository, revision: apexRevision,
                files: ["config.json", "generation_config.json"] + tokenizerFiles
            )
        ],
        older: [hinglish]
    )

    private static let apexRepository = "kumargaurav9013/whisper-hindi2hinglish-apex-coreml"
    private static let apexRevision = "668ef2d23517d6f3da41622aff6b46089e466104"

    public static let hinglish = SpeechModel(
        id: "hinglish",
        name: "Hindi and English mixed, older",
        summary: "What the app used before. It misses much of what is said in English.",
        downloadSize: 893_000_000,
        credit: "Whisper-Hindi2Hinglish-Prime by Oriserve, converted by nitinh. Apache 2.0.",
        language: .fixed("en"),
        sources: [
            ModelSource(
                repository: "nitinh/whisperkit-hinglish-coreml",
                revision: "0c46cb1a6ac6ff85781bcf4306904f6810f2337f",
                folder: "Oriserve_Whisper-Hindi2Hinglish-Prime_889MB"
            ),
            ModelSource(
                repository: "openai/whisper-large-v3",
                revision: "06f233fe06e710322aca913c1bc4249a0d71fce1",
                files: ["config.json", "generation_config.json"] + tokenizerFiles
            )
        ]
    )

    public static let multilingual = SpeechModel(
        id: "multilingual",
        name: "Many languages",
        summary: "Good for calls in one language, and faster. Writes Hindi in Devanagari.",
        downloadSize: 630_000_000,
        credit: "Whisper large-v3 turbo by OpenAI, converted by Argmax. MIT.",
        language: .detected,
        sources: [
            whisperKitFolder("openai_whisper-large-v3-v20240930_626MB"),
            ModelSource(
                repository: "openai/whisper-large-v3",
                revision: "06f233fe06e710322aca913c1bc4249a0d71fce1",
                files: tokenizerFiles
            )
        ]
    )

    public static let small = SpeechModel(
        id: "small",
        name: "Small, for a quick try",
        summary: "A small download to see how it works. It gets more words wrong, most of all in Hindi.",
        downloadSize: 220_000_000,
        credit: "Whisper small by OpenAI, converted by Argmax. MIT.",
        language: .detected,
        sources: [
            whisperKitFolder("openai_whisper-small_216MB"),
            ModelSource(
                repository: "openai/whisper-small",
                revision: "973afd24965f72e36ca33b3055d56a652f456b4d",
                files: tokenizerFiles
            )
        ]
    )

    /// Too weak for real use. The tests use it because it's quick to download.
    static let tiny = SpeechModel(
        id: "tiny",
        name: "Tiny",
        summary: "For tests.",
        downloadSize: 80_000_000,
        credit: "Whisper tiny by OpenAI, converted by Argmax. MIT.",
        language: .detected,
        sources: [
            whisperKitFolder("openai_whisper-tiny"),
            ModelSource(
                repository: "openai/whisper-tiny",
                revision: "169d4a4341b33bc18d8881c4b69c2e104e1cc0af",
                files: tokenizerFiles
            )
        ]
    )

    /// Tells the speakers of a call apart. Optional: without it, everyone on the call is "Caller".
    public static let speakers = SpeechModel(
        id: "speakers",
        name: "Tell speakers apart",
        summary: "Labels the people on a call as Caller 1, Caller 2 and so on.",
        downloadSize: 16_000_000,
        credit: "Pyannote speaker diarization community-1, converted by Argmax. CC BY 4.0.",
        language: .detected,
        sources: ["speaker_segmenter/pyannote-v3/W32A32", "speaker_embedder/pyannote-v3/W8A16", "speaker_clusterer/pyannote-v4/W32A32"].map {
            ModelSource(
                repository: "argmaxinc/speakerkit-coreml",
                revision: "556fc52a13327837688f02289457cded017802e9",
                folder: $0,
                keepsPath: true
            )
        }
    )

    private static let tokenizerFiles = ["tokenizer.json", "tokenizer_config.json"]

    private static func whisperKitFolder(_ folder: String) -> ModelSource {
        ModelSource(
            repository: "argmaxinc/whisperkit-coreml",
            revision: "0f63a7800b00dd0226abd051b906c246e1907482",
            folder: folder
        )
    }
}
