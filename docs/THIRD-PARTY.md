# Software and models from others

## In the app

Pinned in `Package.resolved`. Their licence files are copied into the app when it's built, in `Contents/Resources/Licences`.

| What | Version | Used for | Licence |
| --- | --- | --- | --- |
| [Argmax OSS](https://github.com/argmaxinc/WhisperKit): WhisperKit, SpeakerKit and their shared ArgmaxCore | 1.2.0 | Speech to text, and telling speakers apart | [MIT](https://github.com/argmaxinc/WhisperKit/blob/v1.2.0/LICENSE), copyright 2024 argmax, inc. |
| Parts of [swift-transformers](https://github.com/huggingface/swift-transformers), changed by Argmax and inside ArgmaxCore | With the above | Reading the models' word lists | [Apache 2.0](https://github.com/argmaxinc/WhisperKit/blob/v1.2.0/NOTICES), copyright 2022 Hugging Face SAS |

[swift-argument-parser](https://github.com/apple/swift-argument-parser) 1.8.2 (Apache 2.0 with the Runtime Library Exception) is downloaded with them, because Argmax's own command line tool uses it. It isn't in the app.

The rest is this repository's own code and what comes with macOS, SQLite included.

## Speech models

None of these come with the app. It downloads the ones the user picks from huggingface.co, at the fixed revisions in [`SpeechModel.swift`](../Sources/MeetingKit/Models/SpeechModel.swift), and checks each file against the hash given there by the server. Settings shows these credits next to the models.

| Name in the app | Made from | Converted by | Licence |
| --- | --- | --- | --- |
| Hindi and English mixed | [Whisper-Hindi2Hinglish-Prime](https://huggingface.co/Oriserve/Whisper-Hindi2Hinglish-Prime) by Oriserve | [nitinh](https://huggingface.co/nitinh/whisperkit-hinglish-coreml) | Apache 2.0 |
| Many languages | Whisper large-v3 turbo by [OpenAI](https://github.com/openai/whisper) | [Argmax](https://huggingface.co/argmaxinc/whisperkit-coreml) | MIT, copyright 2022 OpenAI |
| Small, for a quick try | Whisper small by OpenAI | Argmax | MIT, copyright 2022 OpenAI |
| Tell speakers apart | [Speaker diarization community-1](https://huggingface.co/pyannote/speaker-diarization-community-1) by pyannote | [Argmax](https://huggingface.co/argmaxinc/speakerkit-coreml) | CC BY 4.0. It asks for credit, which this table and Settings give |

The word lists come from OpenAI's own [whisper-large-v3](https://huggingface.co/openai/whisper-large-v3) and [whisper-small](https://huggingface.co/openai/whisper-small). The tests also use Whisper tiny, by OpenAI and converted by Argmax.

The licences of Argmax's code, swift-argument-parser and OpenAI's Whisper were read in their own files on December 24, 2026. Those of the converted models and of the speaker model are as this app's list gives them, from the models' pages. Read those pages again before giving the app to others.

## Programs the app runs

Not included, and installed by the user under their makers' own terms: Claude Code, Codex, Git, the GitHub command line tool, and the project's own tools.
