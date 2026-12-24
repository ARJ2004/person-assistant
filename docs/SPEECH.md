# How the speech models were chosen

Measured on December 24, 2026, on open recordings of real speech. The app's default, **Best for calls in English and Hindi**, uses two models: Whisper large-v3 turbo for English, and Whisper-Hindi2Hinglish-Apex for Hindi and for both in one sentence.

## What changed

The default before was one model, Whisper-Hindi2Hinglish-Prime. On the first half of the recordings it left out more than half of the English words and wrote "nan" for whole stretches. "Before" and "now" are on the same sound, in the half of the recordings that wasn't used to choose anything.

| Word errors, in percent. Lower is better | Before | Now |
| --- | --- | --- |
| **Meeting of four minutes, all 455 words** | **29.0** | **20.4** |
| English talk in it (173 words) | 30.1 | 20.8 |
| Mixed sentences in it (199 words) | 28.1 | 24.6 |
| Hindi in it (83 words) | 28.9 | 9.6 |
| Words of the meeting that are missing | 13.4 | 5.3 |
| Letters of the meeting that are wrong | 23.6 | 15.3 |
| Mixed sentences alone (157 words) | 31.8 | 28.7 |
| Hindi alone (83 words) | 13.3 | 9.6 |

"Now" is the app's whole way: written to its sound files, cut up, given to both models, filtered and joined. "Before" is the old model with the old way of cutting, without the filter, which drops "nan" since then. The gain on mixed sentences is small, and could partly be chance.

The first run of "now" gave 20.0 for the meeting. A test with made-up voices then showed that a caller's sentence got lost after a pause of two seconds, so the longest pause inside a stretch went from 2 to 1.5 seconds, as it was before. The table is from after that change.

## How it decides

1. The sound is cut at pauses of half a second.
2. The general model says which language each piece is in and how sure it is. Pieces under two seconds go with their neighbour, because a few words are too little to tell, and "click on save" in a Hindi sentence belongs to that sentence.
3. Neighbours in the same language are joined again, up to 28 seconds, so sentences stay whole.
4. What is English with at least 0.99 keeps the general model's text. The Hinglish model hears the rest, and its text is kept. The other version is kept next to it (`otherText`).
5. If the Hinglish model hears nothing, the general model's text stands in, in English letters.

Until both models are downloaded, the app works with what's there: the old model stands in for the Hindi one, and such a text is offered again later.

A call in English never loads the second model. The code is in `LanguageRuns` and `StretchChoice`.

Why 0.99 and by piece: in a meeting of 6.7 minutes with 32 English pieces, every one was at 0.999 or more. Of 39 pieces with Hindi in them, those of two seconds or more were under 0.99, except one that said "recommendation of a strategy". Asked for a whole stretch of 27 seconds whose second half was Hindi, the model said English with 0.996, and the Hindi was lost.

## All models, on the first half

Word errors in percent. Some setups ran out of time, so each row says what it covers. Only rows with the same cover compare exactly.

| Model | English | Mixed | Hindi |
| --- | --- | --- | --- |
| Whisper large-v3 turbo, 626 MB, in the app | **11.1** (356 s) | 21.3 (112 s), in Devanagari | Not finished |
| The same, 1.6 GB | 10.5 (356 s) | | |
| The same, told that all is English | | 81.3 (323 s), it translates | 95.4 (150 s) |
| Whisper large-v3, 947 MB | 24.9 (about 300 s) | | |
| Whisper large-v3, 3.1 GB | Not run: too large for these Macs | | |
| Hindi2Hinglish-Prime, 893 MB, the old default | 68.9 (about 330 s) | 29.0 (112 s) | |
| Hindi2Hinglish-Apex, 837 MB, in the app | 20.8 (about 300 s) | **16.4** (112 s) | 12.3 (150 s) |

Apex also took about a third of Prime's time.

## What made no difference

On three minutes of English talk, with the 1.6 GB model:

| Setting | Errors | Without it |
| --- | --- | --- |
| Words to expect as a prompt, half of them never said | 14.5 | 14.3 |
| Half a second of sound around each stretch instead of a quarter | 14.9 | 14.3 |
| Level evened out | 20.3 | 20.8 |
| Saved at 32 kbit/s | 18.3 | 20.8 |
| Saved at 64 kbit/s | 18.6 | 20.8 |

Differences of a point or two are chance here. So padding, level and 32 kbit/s stay as they were. The last three rows are on other speakers than the first two.

Words to expect are passed on, because the risk that worried us didn't show: none of the words that nobody said was written, neither the twelve on the English call nor three in a made-up sentence by a Mac's voice. A gain isn't shown either. The words said were ones that the model knew already. In the made-up sentence, the list changed "chalan" to "challan". They go to the general model only. At most 60 tokens are used, since WhisperKit counts the prompt and the answer together. Retries and their limits stayed at the values from before and weren't compared.

## What this doesn't show

- **No real work call was used.** The "meeting" is made of clips, one after the other, with other pauses, levels and a little noise. Nobody talks over anyone, and there is no echo or bad line.
- It's little speech: minutes, not hours. The English talk is from four conversations, and two or three speakers weigh a lot.
- The mixed sentences are read out for software lessons. Relaxed Hinglish between colleagues is harder.
- The Hinglish models may know some of it. Apex was trained on "open-source and proprietary" recordings that its makers don't name, and FLEURS, Common Voice and MUCS are open. OpenAI doesn't list Whisper's recordings either.
- The Hindi numbers are rough. Hindi in either script is first written in English letters by a simple scheme, and words that sound nearly alike count as the same. A wrong ending can pass, and "File" written in Hindi letters can fail against "file". Don't compare them with numbers from elsewhere.
- Apex sometimes skips part of a long Hindi stretch.
- The Macs of GitHub have no Neural Engine, so nothing here says how fast it is on a real one. There, both passes together took 8 to 14 times as long as the sound. Time it on a Mac before promising anything.

## Other models

- [FluidAudio](https://github.com/FluidInference/FluidAudio), a Swift package with other models, had none for Hindi.
- [Tara and whisper-hinglish-preview](https://huggingface.co/Trelis/whisper-hinglish-preview) by Trelis keep English in English letters and Hindi in Devanagari. Their makers report good numbers. As Core ML they are 3 GB, and one needs a change inside WhisperKit. Not measured.

## The recordings

Short parts of EdAcc (Indian English speakers over video calls), Common Voice (English read with an Indian accent), MUCS 2021 (Hindi and English mixed) and FLEURS (Hindi read aloud). Their licences are in [THIRD-PARTY.md](THIRD-PARTY.md). They're fetched for each run and never stored in this repository. Svarah would have been a good fit, but it can't be fetched without an account.

## Run it again

Push to a branch that starts with `score/speech`, or start **Score speech to text** by hand on GitHub once it's on `main`. The setups are in the matrix of [speech-score.yml](../.github/workflows/speech-score.yml). Half `a` is for choosing and half `b` for confirming. Each job prints its table and what it heard.

On a Mac:

```sh
python3 -I Scripts/speech-samples.py .speech-samples/b b
SPEECH_SAMPLES="$PWD/.speech-samples/b" SPEECH_MODEL=best SPEECH_PASSES="app+calls=meeting" SPEECH_RESULTS=/tmp/results.jsonl \
  swift test --filter SpeechScoreTests
python3 -I Scripts/speech-score.py .speech-samples/b/samples.json /tmp/results.jsonl
```

`SPEECH_MODEL` is an id from `SpeechModel.swift`. For a single model, a pass such as `en+pause=1.5+words` says how to ask it.
