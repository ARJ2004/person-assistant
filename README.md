# Personal Assistant

A native Mac app for developers who get change requests from clients in chats, emails and calls. You paste a request or record a meeting, and it reads the project's code through the Claude Code or Codex you're already signed in to, asks what's missing, and gives you a checked report before anything is changed.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/pictures/home-dark.jpg">
  <img alt="The home screen: eight things that need attention, with the one that has waited longest and blocks work at the top" src="docs/pictures/home-light.jpg">
</picture>

*Everything in the pictures is made up.*

**Status:** version 0.2.0, not released yet. It's tested on GitHub's Macs with a stand-in for Claude Code, and is in its first days of real use. See [what's proven and what isn't](#whats-proven-and-what-isnt).

## What it does

- **Turns a message into a report.** Paste text, a screenshot, an `.xlsx` or CSV file, or a voice note. The app sorts it, finds the code it's about, asks at most three questions, shows you a brief to correct, then investigates. The report says how it works today, what would change, the options with their risks, how to test and undo it, and gives a reply to the client in English and Hinglish.
- **Shows its evidence.** What it found in the code comes with a file, a line and a quote. Everything else is marked as a guess or as not found. A statement is confirmed only when its quote is really in that file and a second run, which never saw the first one's reasoning, agrees with a matching quote of its own.
- **Looks in the project's database,** once you've connected it: PostgreSQL, MySQL, MariaDB or SQLite. Ask to move an invoice back to in progress, and the report says what its status is now, which rows belong to it and what the change would touch, with every query and its rows. [It only reads](#connecting-a-database).
- **Keeps one list of what waits on you**, across projects: questions, briefs, reports, permissions, changes, requests heard in meetings, and anything stuck.
- **Chats about a project**, reading its files as it answers.
- **Records calls** with no bot in the meeting, turns them into text on your Mac, and lists the requests it heard, each with its quote. Your AI first puts misheard names and terms right with the project's own words. What was heard is kept, and you can put it back.
- **Makes the change you approved** on a new branch in a separate copy, runs the project's own checks, and can open a pull request. It never merges, and it never touches the files you're working on.
- **Learns a project:** a guide drafted from the code and your answers, short skills, and tests from past requests that show whether the guide helps.

![A question with three choices, one of them suggested, beside the client's own words](docs/pictures/questions-light.jpg)

![The part of a report that says what's in the database now: three sentences, each with the rows it rests on, and a button to look again](docs/pictures/database-light.jpg)

## What it needs

- A Mac with Apple silicon and macOS 14.4 or later
- [Claude Code](https://code.claude.com/docs/en/setup) 2.1.259 or later, signed in with a Claude plan. Codex, signed in with ChatGPT, works too, with [weaker limits](docs/ARCHITECTURE.md#codex)
- To build it, Apple's Command Line Tools 16.3 or later (`xcode-select --install`) or Xcode 16.3 or later. Running the tests needs Xcode
- For meetings and voice notes, a download of 1.48 GB: 630 MB to hear English, 837 MB to hear Hindi and mixed sentences, and 16 MB to tell speakers apart. Until it's done, keep about 2.2 GB free

No API key is used. If one is set on your Mac, the app leaves it out of every run.

## Install

```bash
git clone https://github.com/ARJ2004/personal-assistant.git
cd personal-assistant
Scripts/install.sh
```

The script builds the app, puts it in Applications and opens it. The first build takes a few minutes. To update, quit the app, then run `git pull` and `Scripts/install.sh` again. Your saved requests and settings stay.

## The first ten minutes

1. **Choose Claude or ChatGPT.** The app looks for Claude Code or Codex and checks that it's signed in. If something is missing, it shows the command to run in Terminal. You sign in there, never in the app.
2. **Add a project** by choosing its folder. The app looks through it on your Mac and warns you about files that seem to hold live passwords.
3. **Set it up, or skip that for now.** Setup reads the code once, asks up to six questions and drafts a short guide. Nothing is saved until you've corrected it.
4. **Paste a request.** Press ⌥⌘V in any app, paste the message, pick the project and press Start. Begin with something you know the answer to, so you can judge the report.
5. **Answer what it asks.** Questions and the brief show up under Needs your attention, and in the menu bar. You can quit in between: they wait as long as it takes.
6. **Read the report.** Click a file name to open it at that line in your editor. Then approve an option, ask for a change, ask more, or decline.
7. **Try the recorder.** In Meetings, press Test recording. It takes ten seconds, uses the real recorder, and says for your microphone and for the call's sound whether it works and what to allow if not.

Use ⌘1 to ⌘5 for the main screens. Press Esc in the paste window to close it and keep a draft.

For [meetings](docs/pictures/meeting-light.jpg), download the speech models on the Meetings screen first. When another app starts using the microphone, the app offers to record. You're the one who has to tell the others.

### Improve the text of your calls

Speech to text mishears names and terms most. These steps help:

1. **Get both speech models.** One hears English, the other Hindi and mixed sentences. If you used version 0.1, the Meetings page says what's left to download. Your old model does the work until then, and meetings you already have keep their text.
2. **Add names and words.** In the project's settings, under Names and words people say in calls, add people, products, codes and short forms. The app suggests some from the guide, a `GLOSSARY.md`, your corrections and the names of speakers.
3. **Turn older meetings into text again.** Open the meeting and press the button at the top. It downloads what's missing first. The text you have stays until the new one is complete, and requests you kept stay.
4. **Check the lines with a yellow mark.** Claude or ChatGPT puts misheard words right, and what was heard is one press away. Where it matters, such as a number, a "not", a status or a name, you're asked to listen.

Turning a call into text runs on your Mac after the call. The app shows which model is listening and how far it is. How long that takes depends on the Mac, and hasn't been measured on one with a Neural Engine yet. Once both models are here, delete the old one in Settings under Meetings: it takes 893 MB and isn't used any more.

### Connecting a database

The app sees in the project's files which database it uses, and asks for the connection string once. You can also add it in the project's settings. These work: `postgresql://user:password@host:5432/name`, `mysql://...`, `jdbc:postgresql://...`, `jdbc:mysql://...`, `host=... dbname=...`, or the path of an SQLite file. If the database is behind a server you reach with SSH, give that host's name too.

It only reads: one query at a time, in a read-only transaction, with at most 50 rows and 15 seconds. Use a database user that may only read all the same. The app has a script for one. The string is kept in your Keychain, and the AI never sees it.

## What macOS asks for, and why

| Permission | When | Why | If you say no |
| --- | --- | --- | --- |
| Notifications | The first time something blocks work | To tell you about a question, a brief, a permission or something stuck | The menu bar still shows how many things wait |
| Files in Documents, Desktop or Downloads | When a project's folder is there | To read the code | Runs can't read that project |
| Microphone | At your first recording | Your side of a call | Only the call's sound is recorded |
| System audio recording | At your first recording | The other side of a call | The call's track is silent, and the app says so within seconds |
| Keychain | After an update, when a database is connected | To read the connection string it saved | That project's look-ups fail, and reports say so |
| Local network, on macOS 15 and later | When a database is on your own network | To reach it | The database can't be reached |

The shortcut needs no permission. The app never asks for Accessibility, Full Disk Access or your screen.

## What leaves your Mac

| What | Where it goes | When |
| --- | --- | --- |
| The client's words, files and screenshots, your answers, the brief, and the parts of the code that a run reads | The AI service you picked, through Claude Code or Codex | During a run or a chat |
| The project's guide, similar past requests from the same project, and matching lines from its meetings | The same | During a run |
| The names of a connected database's tables and columns, and the rows of each look-up. Never the address, user or password | The same | During a run or a chat, if you connected one |
| Queries | Your database | The same |
| The text of a meeting, only the part for that project, with the project's words for calls and its guide | The same | When it corrects misheard words, unless you switch that off in Settings, and when it looks for requests |
| A branch and the text of a pull request | Your Git host | When you press Open pull request |
| Nothing about you: a request for a model's files | huggingface.co | When you download a speech model |

Recordings never leave the Mac. The app collects no usage data. Commands you allow for a change run with your own rights, so they can reach the internet too. Check in your Claude or ChatGPT account whether your chats may be used to train models.

## Where it keeps your data

Everything is in `~/Library/Application Support/Personal Assistant`, outside your code folders and readable only by your user. Settings has a button that shows it. The app doesn't encrypt it, so turn on FileVault. Claude Code and Codex also keep their own copy of each conversation, in `~/.claude` or `~/.codex`.

To remove everything:

1. In the app, turn off "Open Personal Assistant when I log in", if it's on. Then remove each project in its settings, archived ones too. This deletes its requests, chats and meetings, its connection string in the Keychain, the copies made for changes, and the conversations that Claude Code or Codex kept for them. Your code stays, and so do branches that hold work.
2. Quit the app and drag it from Applications to the Trash.
3. Run this in Terminal. It deletes what's left: the data folder with the speech models and meetings that have no project, the link that version 0.1.1 left at the app's old name, connection strings still in the Keychain, the settings of its windows and the permissions:

```bash
rm -rf ~/Library/Application\ Support/Personal\ Assistant
rm -f ~/Library/Application\ Support/Person\ Assistant
while security delete-generic-password -s "Personal Assistant databases" >/dev/null 2>&1; do :; done
defaults delete io.github.arj2004.personalassistant
tccutil reset All io.github.arj2004.personalassistant
```

A guide you chose to save in a repository stays there.

## What's proven and what isn't

The code on `main` is built and tested on GitHub's Macs (macOS 15, Apple silicon). The longer checks below run there when started by hand, a recording's screens on macOS 26 too.

**Tested there:**

- The whole path from paste to report, change and pull request text, with a stand-in for Claude Code. It includes quitting and crashing at each step, being signed out, a plan limit and bad answers.
- Look-ups on real PostgreSQL, MySQL, MariaDB and SQLite, with a pooler, TLS and SSH: writes refused by each layer on its own, time limits, stops, hidden columns, and a password that never leaves the Keychain.
- The flags with the real Claude Code, signed out, in a project made to break the limits: each kind of run got only the tools it should have, and the project's own hooks, servers and settings didn't run. No AI answered.
- Speech to text with the real models, on short clips spoken by macOS's own voices, also as a meeting with two tracks through the whole app. The models were compared on [open recordings of real speech](docs/SPEECH.md).
- The microphone and call recording code start on a real Mac, but with no permission there, so all they gave was silence.
- The app in the zip opens and draws its screens on a Mac without the build files, and `Scripts/install.sh` installs and updates it.
- The update from 0.1.1: the app itself on the data of the old one, and a meeting's way from its old text to the new one with a stand-in for the models, with a quit in every step, no internet and a full disk.
- Correcting a meeting's text, with a stand-in for Claude Code: bad answers, instructions hidden in a transcript, a plan limit, a quit and a crash in the middle, and data from an earlier version.

**Not proven yet:**

- How many misheard words a real Claude Code puts right on real calls. The app's checks on what it changes are tested.
- A run with a signed-in Claude Code, and how good the reports are on real requests.
- Accuracy on real calls, with people talking over each other, and how long turning a call into text takes on a Mac with a Neural Engine. The first real recording showed a crash that's fixed in 0.1.1. A recording on a Retina screen is now played in every test run.
- The real Codex program. Only its flags and events, as documented, are tested.
- A hosted database, such as one at a cloud provider. Only servers on the test Mac were tried.
- Any version of macOS other than 15, apart from the screens of a recording on 26, and use for more than a few minutes.

## Troubleshooting

**"Claude Code isn't installed on this Mac", but it is.** The app looks in the usual places, then asks your login shell. If it's somewhere else, choose the `claude` program by hand in Settings, under Programs.

**"Claude Code is signed out."** Run `claude auth login` in Terminal, then press Try again. Requests that were waiting carry on by themselves. If you keep Claude Code's settings in another folder, choose that folder under Programs too.

**"Claude Code isn't using your subscription."** It's set up with an API key or another provider. Sign in with your plan using the same command.

**A database can't be reached.** The message says what's wrong. Most often a VPN is off. Test again in the project's settings. If the server's certificate can't be checked, add the file your provider gives you to the string, as `sslrootcert=/path/to/file` or `ssl-ca=/path/to/file`.

**macOS asks about the Keychain after an update.** The app is signed for this Mac only, so macOS takes each new build for a new app. Choose Always Allow.

**No sound from the call.** macOS gives silence, and no error, when it isn't allowed. Open System Settings, Privacy & Security, Screen & System Audio Recording, turn on Personal Assistant under System Audio Recording Only, and go back to the app. Test recording on the Meetings screen shows whether it helped.

**It asks for the microphone again after an update.** Without a certificate from Apple, the app is signed for this Mac only, and macOS takes each new build for a new app. So `Scripts/install.sh` clears the old answers for the two sound permissions of this app, and macOS asks again at the next recording. If you have an Apple Development certificate, this keeps the permissions: `CODESIGN_IDENTITY="Apple Development: ..." Scripts/install.sh`.

**macOS won't open an app you downloaded.** It isn't notarized by Apple. Open it once, then go to System Settings, Privacy & Security, and choose Open Anyway. Building it yourself avoids this.

**A request is stuck.** It says what happened and has a Try again button. What was found so far is saved.

**The shortcut does nothing.** Another app may own it. Choose another one in Settings.

## Development

There's no Xcode project: open `Package.swift` in Xcode, or use the command line.

```bash
swift build                             # everything
swift test                              # all tests. The ones that need a speech model, a device or a database server are skipped
Scripts/build-app.sh debug              # dist/Personal Assistant.app
swift run pa doctor                     # is Claude Code or Codex there, and signed in?
swift run pa database "Orders Portal"   # which database a project uses, and whether it's connected
```

Made-up data, and a picture of every screen:

```bash
"dist/Personal Assistant.app/Contents/MacOS/PersonalAssistant" --demo /tmp/pa-demo
"dist/Personal Assistant.app/Contents/MacOS/PersonalAssistant" --demo /tmp/pa-new --pictures /tmp/pa-pictures
```

The folder after `--demo` holds its data, so your own isn't touched. No request runs in demo mode. For pictures, that folder has to be new or empty.

| Folder | What's in it |
| --- | --- |
| `Sources/AssistantCore` | Everything the app knows and does. No screens and no third-party code |
| `Sources/MeetingKit`, `Sources/MeetingKitRealtime` | Noticing calls, recording, speech to text |
| `Sources/DatabaseKit` | Reading PostgreSQL, MySQL, MariaDB and SQLite |
| `Sources/PersonalAssistant` | The app: windows, menu bar, notifications |
| `Sources/pa` | The same core from a terminal |
| `Sources/fake-claude` | The stand-in for Claude Code in tests |
| `Tests` | Tests for the four main targets |
| `Scripts`, `.github` | Building, installing, checking and packaging |

- [Architecture](docs/ARCHITECTURE.md): how it works, and which requirements are met
- [Product requirements](docs/PRD.md)
- [Contributing](CONTRIBUTING.md), [security](SECURITY.md), [changelog](CHANGELOG.md)
- [Software and models from others](docs/THIRD-PARTY.md)

## Licence

No licence has been chosen yet. Until there is one, nobody has permission to copy, change or share this code beyond what GitHub's terms allow.
