# Contributing

## Rules

- **Made-up data only.** This repository is public. No real client text, names, companies, screenshots or code from other projects, in tests, pictures, issues or commit messages. The example projects are Orders Portal and HR App.
- **No secrets,** and nothing in the app that asks for, reads or stores a password, token or API key.
- **The AI gets no commands.** A run may read, search and, for a change, edit files in a separate copy. The app itself runs commands, and only ones the user has approved word for word or saved as the project's checks.
- **No new packages** without agreeing on it in an issue first. The core has none.
- Words on screen are plain English in sentence case. No em or en dashes in code, docs or the app.
- Yellow means "this waits on you" and is used for nothing else.

## Making a change

1. Branch from `main`. GitHub builds nothing on other branches, so run the tests on your Mac.
2. Keep it small. Say what changes for the user, and why.
3. Add a test that fails without your change. Tests use `fake-claude`, a real process that stands in for Claude Code, and temporary folders. Never skip or weaken a test to get green.
4. Run `swift test`. If you changed a screen, look at it in light and dark with the [demo mode](README.md#development).
5. If you change what the app does, change [docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) and [CHANGELOG.md](CHANGELOG.md) in the same pull request.

To save GitHub's minutes, CI runs one job when the code on `main` changes: it builds and tests with Xcode 16.4. The checks of the real Claude Code's flags, the pictures of every screen, the long recording and the real speech models run only when someone starts CI by hand.

## Things to know

- **The database.** A step in `Schema.steps` is never edited once it's been released. Add a new one.
- **Claude Code's flags** live only in `ClaudeCodeEngine.swift` and `ClaudeStream.swift`. After changing them, run `Scripts/check-claude.sh`. It needs no sign-in and reaches no AI.
- **Packages.** After changing `Package.swift`, run `swift package resolve` and commit `Package.resolved`. CI fails when they don't fit.
- **Speech tests** download about 2.5 GB: `RUN_SPEECH_TESTS=1 RUN_HINGLISH_TEST=1 swift test --filter RealSpeech`. Set `SPEECH_MODELS_FOLDER` to keep the models. CI runs them when it's started by hand.

## Making a release

1. Change `CFBundleShortVersionString` in `Resources/Info.plist`. It's the only place the version is written. Raise `CFBundleVersion` too.
2. Write what's new in `CHANGELOG.md`, under a heading with the same version.
3. After that's on `main` and green, push a tag such as `v0.1.0`. GitHub builds and checks the app and makes a draft release. Read it, try the download, then publish it by hand.
