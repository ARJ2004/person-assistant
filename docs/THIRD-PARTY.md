# Software and models from others

## In the app

Pinned in `Package.resolved`. Their licence files are copied into the app when it's built, in `Contents/Resources/Licences`.

| What | Version | Used for | Licence |
| --- | --- | --- | --- |
| [Argmax OSS](https://github.com/argmaxinc/WhisperKit): WhisperKit, SpeakerKit and their shared ArgmaxCore | 1.2.0 | Speech to text, and telling speakers apart | [MIT](https://github.com/argmaxinc/WhisperKit/blob/v1.2.0/LICENSE), copyright 2024 argmax, inc. |
| Parts of [swift-transformers](https://github.com/huggingface/swift-transformers), changed by Argmax and inside ArgmaxCore | With the above | Reading the models' word lists | [Apache 2.0](https://github.com/argmaxinc/WhisperKit/blob/v1.2.0/NOTICES), copyright 2022 Hugging Face SAS |

| [PostgresNIO](https://github.com/vapor/postgres-nio) and [MySQLNIO](https://github.com/vapor/mysql-nio) | 1.33.3, 1.10.0 | Talking to a project's database | MIT, copyright Vapor |
| [SwiftNIO](https://github.com/apple/swift-nio), [NIO SSL](https://github.com/apple/swift-nio-ssl), [NIO Transport Services](https://github.com/apple/swift-nio-transport-services) | 2.106.1, 2.37.8, 1.28.1 | Network and TLS for those two | Apache 2.0 |
| [Swift Crypto](https://github.com/apple/swift-crypto), [Swift ASN.1](https://github.com/apple/swift-asn1) | 4.5.2, 1.7.6 | Signing in to a database | Apache 2.0 |
| [Atomics](https://github.com/apple/swift-atomics), [Collections](https://github.com/apple/swift-collections), [Algorithms](https://github.com/apple/swift-algorithms), [Async Algorithms](https://github.com/apple/swift-async-algorithms), [Numerics](https://github.com/apple/swift-numerics), [System](https://github.com/apple/swift-system), [Log](https://github.com/apple/swift-log), [Metrics](https://github.com/apple/swift-metrics), [Service Lifecycle](https://github.com/swift-server/swift-service-lifecycle) | As in `Package.resolved` | Used by the packages above | Apache 2.0 |
| [BoringSSL](https://boringssl.googlesource.com/boringssl/), inside NIO SSL and Swift Crypto | With the above | TLS | Its own mix of the OpenSSL, ISC and similar licences, named in the notices of those two packages |

The packages for databases send nothing anywhere by themselves. The app gives them a log that keeps nothing.

[swift-argument-parser](https://github.com/apple/swift-argument-parser) 1.8.2 (Apache 2.0 with the Runtime Library Exception) is downloaded with them, because Argmax's own command line tool uses it. It isn't in the app.

The rest is this repository's own code and what comes with macOS, SQLite included.

## Speech models

None of these come with the app. It downloads the ones the user picks from huggingface.co, at the fixed revisions in [`SpeechModel.swift`](../Sources/MeetingKit/Models/SpeechModel.swift), and checks each file against the hash given there by the server. Settings shows these credits next to the models.

| Name in the app | Made from | Converted by | Licence |
| --- | --- | --- | --- |
| Best for calls in English and Hindi, the Hindi half | [Whisper-Hindi2Hinglish-Apex](https://huggingface.co/Oriserve/Whisper-Hindi2Hinglish-Apex) by Oriserve, made from Whisper large-v3 turbo by OpenAI | [kumargaurav9013](https://huggingface.co/kumargaurav9013/whisper-hindi2hinglish-apex-coreml) | Apache 2.0 |
| Many languages, also the English half of Best | Whisper large-v3 turbo by [OpenAI](https://github.com/openai/whisper) | [Argmax](https://huggingface.co/argmaxinc/whisperkit-coreml) | MIT, copyright 2022 OpenAI |
| Hindi and English mixed, older | [Whisper-Hindi2Hinglish-Prime](https://huggingface.co/Oriserve/Whisper-Hindi2Hinglish-Prime) by Oriserve | [nitinh](https://huggingface.co/nitinh/whisperkit-hinglish-coreml) | Apache 2.0 |
| Small, for a quick try | Whisper small by OpenAI | Argmax | MIT, copyright 2022 OpenAI |
| Tell speakers apart | [Speaker diarization community-1](https://huggingface.co/pyannote/speaker-diarization-community-1) by pyannote | [Argmax](https://huggingface.co/argmaxinc/speakerkit-coreml) | CC BY 4.0. It asks for credit, which this table and Settings give |

The word lists come from OpenAI's own [whisper-large-v3](https://huggingface.co/openai/whisper-large-v3) and [whisper-small](https://huggingface.co/openai/whisper-small). The tests also use Whisper tiny, by OpenAI and converted by Argmax.

The licences of PostgresNIO, MySQLNIO, SwiftNIO and NIO SSL, Argmax's code, swift-argument-parser and OpenAI's Whisper were read in their own files on December 24, 2026. Those of the converted models and of the speaker model are as this app's list gives them, from the models' pages. Read those pages again before giving the app to others.

## Recordings used to compare the models

Only short parts, fetched when somebody runs the comparison in [SPEECH.md](SPEECH.md). None are in this repository or in the app.

| What | Licence |
| --- | --- |
| [EdAcc](https://huggingface.co/datasets/edinburghcstr/edacc), the Edinburgh International Accents of English Corpus | CC BY-SA 4.0 |
| Common Voice by Mozilla, English with an Indian accent, from [a copy with only those](https://huggingface.co/datasets/WillHeld/india_accent_cv) | CC0 |
| The Hindi-English test set of MUCS 2021, [OpenSLR 104](https://www.openslr.org/104/), from [a copy](https://huggingface.co/datasets/dianavdavidson/MUCS-Hinglish) | CC BY-SA 4.0 |
| [FLEURS](https://huggingface.co/datasets/google/fleurs) by Google, the Hindi test set | CC BY 4.0 |

## Programs the app runs

Not included, and installed by the user under their makers' own terms: Claude Code, Codex, Git, the GitHub command line tool, and the project's own tools.
