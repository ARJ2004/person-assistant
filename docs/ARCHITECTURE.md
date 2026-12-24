# Personal Assistant: architecture

| | |
| --- | --- |
| Status | As built, version 0.2.0. Written from the code on December 24, 2026 |
| Scope | [PRD.md](PRD.md). Terms, request states and requirement IDs here are the PRD's |

Where this document and the code differ, the code is right. File names are given so that you can check.

"Proven" means that a test or a CI job shows it. [Section 12](#12-open-risks) lists what isn't proven.

## 1. Summary

Personal Assistant is one native Mac app. It keeps everything in a local SQLite database, and runs the user's own `claude` or `codex` program as a child process, once for each step of a request. The app never talks to an AI service itself.

A request moves through short, separate steps: sort, gather, brief, investigate, check and, if the user wants it, change. A step is one process that starts, returns JSON that fits a schema, and ends. Nothing waits in memory for the user. That gives three things: questions can wait for weeks, a restart loses nothing, and every step can be tested with a stand-in program.

Safety doesn't depend on the AI behaving. An investigation has three tools, Read, Grep and Glob. In a project with a connected database it can also ask the app for a look-up, which only reads. A change run can also edit files, in a copy. No run ever has a shell. When a command has to run, the app runs it, and only if the user approved those exact words.

| # | Decision | Why | What it costs |
| --- | --- | --- | --- |
| D1 | Swift and SwiftUI, one app | Recording, on-device speech and the Mac surfaces are Swift anyway | No Windows or Linux version |
| D2 | `claude -p` as a child process, with the user's own sign-in | It's the unmodified program the user already has. The app never touches a credential | We depend on a command line that changes often |
| D3 | One process for each step | Waiting costs nothing and survives a restart | A little start-up time, and more plan usage than one long chat |
| D4 | Questions end the run, and the conversation is resumed with the answers | Works after any delay. The first plan had live questions through a bridge. They weren't needed | The AI can't ask in the middle of a step |
| D5 | A fixed tool list, checked again from the run's first event | A limit on tools holds even when a prompt injection works | The AI can't run `git log` or a test |
| D6 | Run output goes straight to a file, which the app follows | A crash of the app doesn't kill the run or lose its result | Files hold code excerpts, so they're cleaned up |
| D7 | SQLite through a small wrapper of our own, and no packages in the core | One connection behind a lock is enough here, and there's nothing to keep up with | We maintain about 250 lines |
| D8 | Claude Code's saved conversation is a convenience. The database can always rebuild it | Claude Code deletes old ones | A second, complete prompt is kept with each continued run |
| D9 | No App Sandbox, not in the Mac App Store | A sandboxed app can't run another company's program with the user's files and sign-in | We take on the file safety ourselves |
| D10 | One `Engine` protocol for Claude Code and Codex | The rules around plan usage may change | A small layer |
| D11 | The AI asks for a query in its answer, and the app runs it between two turns | No run needs a tool, a server or the connection. The app can check, limit, save and show each query | One more turn for each round of look-ups |

## 2. Stack

One Swift package, [`Package.swift`](../Package.swift). There's no Xcode project. It needs Swift 6.1, from Xcode or the Command Line Tools, and the core is in Swift 6 language mode.

| Need | What's used |
| --- | --- |
| Database and search | The SQLite in macOS, with FTS5, through [`SQLite.swift`](../Sources/AssistantCore/Store/SQLite.swift) |
| Excel files | Our own reader for `.xlsx`, on `/usr/bin/unzip` and `XMLParser`, in [`Tables.swift`](../Sources/AssistantCore/Services/Tables.swift) |
| Global shortcut | Carbon's `RegisterEventHotKey`, which needs no permission |
| Child processes | `posix_spawn`, in [`ChildProcess.swift`](../Sources/AssistantCore/Engine/ChildProcess.swift). It gives each run its own process group and closes everything the app has open |
| Speech to text, and telling speakers apart | [WhisperKit and SpeakerKit](https://github.com/argmaxinc/WhisperKit) 1.2 |
| A project's database | [PostgresNIO](https://github.com/vapor/postgres-nio) and [MySQLNIO](https://github.com/vapor/mysql-nio), in `DatabaseKit` alone, and the SQLite in macOS |
| Recording | Core Audio process taps and `AVAudioEngine`. The part on the audio thread is C, in `MeetingKitRealtime` |
| Voice notes in Opus | Our own Ogg reader and the Opus decoder in macOS |
| Paste window, menu bar, notifications | `NSPanel`, `MenuBarExtra`, `UserNotifications` |

Reports are drawn with native views. Text from an AI, a client or a file is shown as text: no web view, no pictures, no links to click. A file name with a line can be opened in the editor, after the path check in [section 8](#8-security).

## 3. Diagrams

### 3.1 What runs where

```mermaid
flowchart LR
    user["Developer"]
    client["Client's chats, emails and calls"]
    subgraph mac["The user's Mac"]
        app["Personal Assistant"]
        engine["Claude Code or Codex<br/>installed and signed in by the user"]
        repo["Project folders"]
        copy["Separate working copies"]
        data["App data folder<br/>database, originals, recordings, run files"]
        speech["Speech models, in the app's process"]
        editor["Code editor"]
        git["git, gh and the project's commands"]
    end
    ai["The AI service the user picked"]
    host["Git host"]
    hub["huggingface.co"]
    base["The project's database"]

    client -- "pasted, or recorded" --> app
    user <--> app
    app -- "one process for each step" --> engine
    engine -- "reads only" --> repo
    engine -- "edits files, for a change" --> copy
    engine -- "prompts and what it reads" --> ai
    app -- "queries that only read, some through ssh" --> base
    app --> data
    app --> speech
    app -- "opens a file at a line" --> editor
    app -- "approved commands" --> git
    git --> copy
    git -- "after the user presses a button" --> host
    hub -- "model files, once" --> app
```

### 3.2 Parts

```mermaid
flowchart TB
    subgraph ui["PersonalAssistant, the app"]
        screens["Screens"]
        model["AppModel"]
        paste["Paste window, menu bar, notifications"]
        recorder["RecorderModel and SpeechWork"]
    end
    subgraph core["AssistantCore, no UI and no packages"]
        door["Assistant<br/>the one way in"]
        flow["RequestFlow<br/>request states and steps"]
        others["ChatFlow, MeetingFlow, CorrectionFlow,<br/>SetupFlow, Scoring"]
        change["ChangeFlow and CheckRunner"]
        intake["Intake"]
        history["History<br/>export, delete, clean-up"]
        prompts["Prompts, Schemas,<br/>ProjectKnowledge, EvidenceChecker"]
        center["RunCenter<br/>queue, limits, recovery"]
        lookups["DatabaseFlow and QueryCheck<br/>look-ups"]
        store["Store"]
        claude["ClaudeCodeEngine"]
        codex["CodexEngine"]
    end
    subgraph kit["MeetingKit"]
        watch["MicWatcher"]
        record["MeetingRecorder"]
        text["Transcriber"]
    end
    drivers["DatabaseKit<br/>PostgreSQL, MySQL, SQLite, ssh"]
    pa["pa, the command line tool"]

    screens --> model
    paste --> model
    model --> door
    pa --> door
    recorder --> door
    recorder --> watch
    recorder --> record
    recorder --> text
    door --> flow
    door --> others
    door --> change
    door --> intake
    door --> history
    flow --> prompts
    others --> prompts
    change --> flow
    center -- "look-ups first" --> lookups
    lookups -- "DatabaseReading" --> drivers
    flow -- "queues runs in" --> store
    center -- "takes runs from" --> store
    center -- "gives results to" --> door
    center --> claude
    center --> codex
```

Steps are queued by saving a row in `run`. `RunCenter` starts them, and hands each result to the part that asked for it.

### 3.3 From paste to report

One request with a question that's answered after the app was quit and opened again.

```mermaid
sequenceDiagram
    actor U as User
    participant A as App
    participant D as Database
    participant C as claude process

    U->>A: Paste a message, pick Orders Portal, Start
    A->>D: Preparing, and sort in the queue
    A->>C: sort, no tools, nothing saved
    C-->>A: type and title
    A->>C: gather, new conversation P, read only
    C-->>A: places in the code and 2 questions
    A->>D: Needs answers, one attention item
    A-->>U: Notification
    Note over U,A: The user quits. Days pass. No process is running.
    U->>A: Open the app, answer both
    A->>D: Answers, Preparing, and brief in the queue
    alt Conversation P is still on this Mac
        A->>C: brief, resume P with the answers
    else It was cleaned up
        A->>C: brief, new conversation with everything from the database
    end
    C-->>A: brief
    A->>D: One item: brief to check
    U->>A: Edit and accept it
    A->>C: investigate, new conversation Q, read only
    C-->>A: report with claims and quotes
    A->>A: Compare each quote with the file
    A->>C: check, new conversation R, read only
    C-->>A: a verdict and a quote for each claim
    A->>D: Report ready, one item: report to review
    U->>A: Approve an option
    A->>D: The decision, with the report's hash
```

### 3.4 Request states

`RequestState.canMove` in [`Types.swift`](../Sources/AssistantCore/Domain/Types.swift) is the list of allowed moves. A test checks every pair.

```mermaid
stateDiagram-v2
    state "Needs answers" as NeedsAnswers
    state "Report ready" as ReportReady
    state "Change ready" as ChangeReady

    [*] --> Draft
    Draft --> Preparing: Start, with a project
    Preparing --> NeedsAnswers: questions
    NeedsAnswers --> Preparing: answered
    Preparing --> Investigating: brief accepted or skipped
    Investigating --> NeedsAnswers: questions
    NeedsAnswers --> Investigating: answered
    Investigating --> ReportReady: written and checked
    ReportReady --> Investigating: ask more, or ask for a change
    ReportReady --> Approved: approve
    ReportReady --> Declined: decline
    Approved --> ReportReady: approval taken back
    Approved --> Changing: make the change here
    Approved --> Done: mark as done
    Changing --> ChangeReady: edited, committed, checks run
    ChangeReady --> Changing: ask for a fix
    ChangeReady --> Approved: thrown away
    Changing --> Approved: thrown away
    ChangeReady --> Done: merged by the user

    Preparing --> Stuck: failed or stopped
    Investigating --> Stuck: failed or stopped
    Changing --> Stuck: failed or stopped
    Stuck --> Preparing: try again
    Stuck --> Investigating: try again
    Stuck --> Changing: try again

    Done --> [*]
    Declined --> [*]
    Cancelled --> [*]

    note right of Cancelled
        Every state before Done or Declined
        can also be cancelled
    end note
```

`resume_state` says where "Needs answers" and "Stuck" go back to. Three situations have no state of their own:

| Situation | State | What the user sees |
| --- | --- | --- |
| A brief waits to be checked | Preparing | An open item |
| The second run checks the claims | Investigating | What the run is doing |
| Waiting in the queue, or for the engine | Unchanged | "Waiting for a free slot", or "Waiting for Claude Code" |

### 3.5 Data

```mermaid
erDiagram
    project ||--|{ project_folder : "has"
    project |o--o{ request : "owns"
    project ||--o{ chat : "has"
    project ||--o{ project_skill : "has"
    project ||--o{ score_case : "is tested by"
    score_case ||--o{ score_result : "gives"
    request ||--o{ request_source : "uses"
    source ||--o{ request_source : "is used by"
    request ||--o{ run : "has"
    chat ||--o{ run : "has"
    meeting ||--o{ run : "has"
    engine_session |o--o{ run : "is continued by"
    request ||--o{ lookup : "asks"
    chat ||--o{ lookup : "asks"
    project ||--o| project_database : "is connected to"
    request ||--o{ attention_item : "raises"
    attention_item ||--o{ question : "groups"
    request ||--o{ brief : "has versions of"
    brief ||--o{ report : "leads to"
    report ||--|{ claim : "makes"
    report ||--o{ decision : "gets"
    request ||--o{ follow_up : "is asked"
    request ||--o{ event : "logs"
    request ||--o{ code_change : "is made by"
    code_change ||--o{ command_approval : "needs"
    chat ||--o{ chat_message : "holds"
    meeting ||--o{ meeting_project : "is about"
    project ||--o{ meeting_project : "is discussed in"
    meeting ||--o{ segment : "is written as"
    meeting ||--o{ heard_request : "holds"
```

### 3.6 Meetings

```mermaid
flowchart TB
    detect["MicWatcher<br/>another app uses the microphone for 2 seconds"]
    offer{"The user agrees,<br/>or chose automatic?"}
    record["MeetingRecorder<br/>two tracks: microphone and other apps"]
    warn["A warning after 6 silent seconds"]
    files["One-minute AAC files for each track"]
    speech["Transcriber, after the call<br/>one recording at a time"]
    speakers["You on the microphone track,<br/>Caller 1, Caller 2 on the other"]
    mark["Names, amounts, numbers and dates are marked"]
    tag["The user picks one or two projects"]
    correct["Misheard words are put right: one conversation<br/>for each project, a few minutes of the call at a time"]
    check["MishearingCheck decides which changes are used"]
    find["One run for each project, with no tools<br/>and only that project's part"]
    verify["The app drops a request whose quote<br/>isn't in the transcript"]
    item["One item: requests heard"]
    req["Each one that's kept becomes a request"]

    detect --> offer
    offer -- "no" --> stop["Nothing is recorded"]
    offer -- "yes" --> record
    record --> warn
    record --> files
    files --> speech
    speech --> speakers
    speakers --> mark
    mark --> tag
    tag --> correct
    correct --> check
    check --> find
    find --> verify
    verify --> item
    item --> req
```

**Correcting the text.** `CorrectionFlow` sends the lines in batches of at most 120 lines or 12,000 characters, one after the other in one conversation, so the project's words, guide and glossary go along only once. Each batch has four lines before it and two after it for context. A batch is saved as soon as it's back, so a quit, a crash or a plan limit in the middle loses nothing, and a try again goes on at the first line that's missing. The conversation is deleted when the last batch is back. Without a project nothing is corrected, because nothing goes to the AI before a project is chosen (PRJ-3). A problem never holds up the search for requests.

The AI doesn't write lines. It names words in a line and what was meant, and `MishearingCheck` decides:

- The words have to be in that line, and the line has to be in the batch. What the user has changed, checked or put back is never touched.
- The new words have to sound like the old ones: `SoundAlike` compares the consonants, with those that are easily mixed up written the same. A word the project expects may sound a little less alike.
- What was agreed has to stay the same. That's numbers, amounts, dates and "not", in English, Hinglish and Hindi, pairs such as before and after, a status such as approved, paid or open, "all" and "only", and who is meant: I, you, we, or a person's name. "Paid" and "unpaid" sound alike, and so do two names on the project's list.
- The one exception is when the other speech model heard exactly the new words in the same place. The change is made then, and the line says what was heard first and asks the user to check it, because one of the two is wrong.
- No line breaks, links, markup or second sentence, and never most of a line at once.

A change that isn't sure, or that would change what was agreed and sounds right, becomes a mark on the line for the user. The search for requests sees that mark, and is told not to build a request on such a line alone. `heard_text` keeps the line as it was heard, and `other_text` what the other model heard. The quotes of heard requests follow a line when its words change.

**Two models.** `SpeechModel.best` has two parts. The app always asks the `Transcriber` for the pair, and `SpeechModelStore.ready(for:)` says what can do the work now: the parts that are here, and the older model in the place of the Hindi one. A text remembers what stood in, so it's offered again when the pair is complete. The first pass hears everything and tells the languages, the second hears what isn't clearly English again. [SPEECH.md](SPEECH.md) has the measurements. Only one large model is in memory at a time, and with less than 12 GB it goes before speakers are told apart. `SpeechProgress` names the pass, so the screen can say which model listens.

**Downloads.** `SpeechDownloads` holds them for Settings and for the Meetings page, so both show the same one. `isGettingSpeechModel` in the settings remembers one the user asked for, and the next launch goes on with it. One that the user stopped waits. Nothing is downloaded or deleted without a press.

**Making a text again.** `meeting.text_again_json` remembers that it was asked for, so it carries on after a quit or a crash, and which model it waits for when that one is still being downloaded. The old text can be read until `Assistant.setText` replaces it in one transaction. Speaker names and project marks go to the lines said at the same time. `text_setup_json` says what a text was made with, and the app offers to make an older one again.

### 3.7 Making a change

```mermaid
flowchart TB
    approve["An approved option"] --> copy["The app makes a branch and a working copy"]
    copy --> edit["Change run<br/>reads and edits files, no commands"]
    edit --> asks{"Does it need<br/>a command?"}
    asks -- "yes" --> permission["One item for each command,<br/>with the exact words"]
    permission --> run["The app runs the ones that were allowed"]
    asks -- "no" --> commit["The app commits"]
    run --> commit
    commit --> checks["The app runs the project's saved checks"]
    checks --> passed{"Did something fail,<br/>or was a command refused?"}
    passed -- "yes, the first time" --> edit
    passed -- "no, or the second time" --> ready["Change ready, with the results"]
    ready --> pr["The user presses Open pull request:<br/>push, then gh or the web page"]
    pr --> merge["The user merges it on the Git host"]
```

## 4. Main types

| Type | Does | Doesn't |
| --- | --- | --- |
| `Assistant` | The door to the core. The app and `pa` use it and the public reads of `Store` | Hold logic |
| `RequestFlow` | The only code that changes `request.state`. A move, its item and the next run are saved in one transaction | Know about processes |
| `RunCenter` (an actor) | Queue, limit, order, sign-in check, second try, pause, stop, quit, recovery | Read results |
| `Engine` adapters | Find the program, check the sign-in, start, follow, stop, continue and forget | Know about requests or the database |
| `Prompts`, `Schemas` | The text and the JSON form of each step | |
| `ProjectKnowledge` | The guide, the skills and the code map for a prompt | |
| `EvidenceChecker` | Compares quotes with files and gives a claim its final label | Trust the AI's word alone |
| `Intake` | Saves originals and makes copies that an engine can read. Splits a message. Suggests a project by matching words on this Mac | Use the AI |
| `DatabaseFlow` | Connects a project, asks for the connection once, saves and runs look-ups, keeps the list of tables | Know how a server is spoken to |
| `QueryCheck`, `HiddenColumns` | Refuse a query that could change something or shows a hidden column | Know any row |
| `DatabaseReader`, in `DatabaseKit` | The three drivers and the SSH connection, behind the `DatabaseReading` protocol | Know about requests or prompts |
| `CorrectionFlow` | Sends a meeting's lines to be corrected and saves what may be used | Trust the AI's changes |
| `MishearingCheck`, `SoundAlike`, `WordDiff` | Decide whether a change is a plausible mishearing, and follow words from one version of a line to the next | Know about meetings or runs |
| `SpeechWords` | Reads pasted words, suggests more, and learns from the user's corrections | |
| `ChangeFlow`, `CheckRunner` | Working copy, commands, commit, checks, push | Merge |
| `History` | Export, delete, clean-up | |
| `Store` | Typed reads and writes | |

Views read through `AppModel` and act through `Assistant`. They reload when `Database` says that something was saved.

An engine is anything with this interface ([`Engine.swift`](../Sources/AssistantCore/Engine/Engine.swift)):

```swift
public protocol Engine: Sendable {
    var id: EngineID { get }
    func probe() async -> EngineProbe
    func launch(_ spec: RunSpec, folder: URL, probe: EngineProbe) async throws -> RunHandle
    func reattach(_ spec: RunSpec, folder: URL, process: ProcessMark?) async -> RunHandle?
    func canResume(_ conversation: String) async -> Bool
    func forget(_ conversation: String) async
}
```

`RunSpec` holds everything needed to start a step again after a restart, and is saved with the run. Its `access` is one of `nothing`, `readProject` and `editCopy`. An adapter that can't hold a run to its access throws instead of starting it.

## 5. How a run works

### 5.1 Steps

| Step | Conversation | Access | Most turns | Most minutes |
| --- | --- | --- | --- | --- |
| Sort | Not saved. Uses Haiku | Nothing | 4 | 3 |
| Gather | New | Read | 60 | 20 |
| Brief | Continues gather | Read | 25 | 8 |
| Investigate | New. "Ask more", "Ask for a change" and answers continue it | Read | 200 | 60 |
| Check | New | Read | 120 | 30 |
| Change | New. A fix continues it | Edit a copy | 250 | 60 |
| Chat | One for each chat, continued | Read | 80 | 20 |
| Find requests in a meeting | Not saved | Nothing | 6 | 15 |
| Correct a meeting's text | New for each project, continued by each batch, then deleted. Uses Sonnet | Read | 14, then 8 | 10 |
| Project setup | Not saved | Read | 120 | 30 |
| Score a past request | Not saved | Read | 200 | 40 |

A step of a request that ran out of time gets one more try, which is told to finish with what it has. Every run is also stopped after ten minutes with no sign of life. The limits are first guesses. Real use has to correct them.

Why this shape:

- **Investigate starts fresh.** The brief is what the user agreed to, and they may have edited it. An old conversation would still hold what they took out.
- **Check starts fresh and never sees the investigator's reasoning.** It's told to test each statement as if it were wrong.
- **A change never sees the client's raw words,** only the approved plan and what the report found in the code.
- **Three questions means three for the whole request.** A step is told how many are left, the schema allows no more, the app rejects more, and the database has room for three.
- **"Ask more" gives an answer under the report** when the report doesn't have to change, and a new version when it does. A new version is checked again.
- **A question type can skip the brief.** That's on for each project until the user turns it off.

### 5.2 Claude Code's flags

The program is started directly with a list of arguments, no shell. The list is built in `ClaudeCodeEngine.arguments`. Shown as a shell line only for reading:

```bash
claude -p --output-format stream-json --verbose \
  --restricted --strict-mcp-config --disable-slash-commands --no-chrome \
  --tools "Read,Grep,Glob" --disallowedTools "mcp__*" \
  --permission-mode dontAsk --permission-prompts none \
  --settings "$RUN/settings.json" --append-system-prompt-file "$RUN/rules.md" \
  --max-turns 60 --include-partial-messages \
  --json-schema "$SCHEMA" --session-id "$NEW_ID" --add-dir "$MATERIAL" \
  < "$RUN/prompt.md" > "$RUN/stream.jsonl" 2> "$RUN/stderr.log"
```

| Flag | Job |
| --- | --- |
| `--restricted` | No tools that run commands and no web. Ignores settings files of the user and the repository, and with them hooks, `env` values and key helpers |
| `--strict-mcp-config`, `--disallowedTools "mcp__*"` | No connected apps |
| `--tools` | The whole list of built-in tools. Empty for `nothing`. With `Edit` and `Write` for `editCopy` |
| `--permission-mode`, `--permission-prompts none` | Nobody is there to say yes. `acceptEdits` for `editCopy`, else `dontAsk` |
| `--disable-slash-commands` | No skills or commands from the repository or the user |
| `--session-id`, `--resume`, `--no-session-persistence` | A new conversation, a continued one, or one that isn't saved |
| `--include-partial-messages` | The only sign of life while a long answer is written. In a chat, the words as they come |

The run's `settings.json` turns hooks off, blocks reading outside the given folders, and denies the project's list of blocked files (`.env`, keys, `.git` and so on). For a change, the same files can't be edited either, nor can `.git`. It also sets `cleanupPeriodDays` to ten years, so that a run of ours doesn't apply the 30-day default to the user's own conversations.

The project's guide isn't loaded by Claude Code. The app reads it and puts it in the prompt, marked as background, so it works the same for both engines.

**The environment is built from an empty one**, so no key can slip through: `HOME`, `USER`, `LOGNAME`, `TMPDIR`, `LANG`, a `PATH` with the program's folder, Homebrew's and the system's, `CLAUDE_CONFIG_DIR` if the user set one in the app, and five switches that turn off memory, guide files, artifacts, account connectors and extra traffic.

Proven in CI with the newest real Claude Code, signed out, in a project with a hook, a server, a key helper and wide permissions planted in it: each kind of run had exactly its tools, and none of the traps went off. The same project without the flags does set them off. See [`check-claude.sh`](../Scripts/check-claude.sh).

### 5.3 Before a run

1. **Find the program:** the path in Settings, the usual places, then the login shell.
2. **Check who made it.** A program with the right name but another maker's signature isn't run. A script, as npm installs, has no signature to check. Codex isn't checked.
3. **Check the version.** Below 2.1.259 the app refuses, because `--permission-prompts` came with that version. Above 2.1.357, the newest one tried, it says so and goes on.
4. **Check the sign-in** with `claude auth status`. Only a subscription is accepted. An API key, another provider, or an answer the app doesn't understand stops the engine.

A result that says "ready" is used for 20 seconds, so runs that start together share one look.

### 5.4 Following a run

`StreamFollower` reads the output file as it grows, and gives the last event only after the process has ended.

- The first event lists the tools and servers the run really has. A tool that could read or change more, run a command or go online ends the process at once, and so does one the app doesn't know. A short list of harmless ones that Claude Code adds by itself, such as its own list of steps, is let through. An answer from a run that never showed its tools isn't used.
- Tool calls become plain words, such as "Reading src/orders/totals.ts".
- A line of a kind the app doesn't know is skipped.
- The clocks stand still while the Mac sleeps.
- An answer has to decode, and has to pass the app's own rules: no more questions than are left, every claim id exists, every found claim has a quote.

| What went wrong | What the app does by itself | Then |
| --- | --- | --- |
| Not installed, too old, signed out, not a subscription, can't tell, plan limit | Puts the run back in the queue and pauses that engine. One item for all of them | Goes on when the user presses Try again. After a plan limit, by itself at the reset time, or after half an hour |
| Busy service, crash, no answer, an answer that can't be used, out of turns | One more try, in the same conversation if there is one, with what was wrong | Stuck |
| The conversation is gone | Starts a new one with the complete prompt | Stuck |
| Took too long, or was silent | Stops it, then one try to finish with what it has | Stuck |
| Tools it shouldn't have | Ends it | Stuck |

"Stuck" says what happened and has a Try again button. A chat gets a message instead.

### 5.5 Stopping, quitting, coming back

- **Stop:** SIGINT, SIGTERM after five seconds, SIGKILL after five more, to the whole process group.
- **Quit** offers to stop now or when the runs finish. Runs that were stopped carry on at the next launch.
- **After a crash,** a run whose process is still there is followed again. The process id is compared together with its start time. One that ended has its result read from the file. One that died is queued again, and continues its conversation if there is one.
- A request that should be working but has nothing running and nothing waiting is shown as stuck, with a button, never left hanging.

Tests quit and crash the app at each step, and right between starting a process and saving which one it was.

### 5.6 Prompts

The parts always come in the same order: the task, the guide and skills, facts about the request, what's known so far, and the client's words last, between markers with a random id. The same goes for meeting text and command output. That helps the AI. It isn't the safety boundary: the tool list is.

The schemas are in [`Schemas.swift`](../Sources/AssistantCore/Pipeline/Schemas.swift). The brief has no field for the client's words. The app adds the saved original itself, so the AI can't change it.

### 5.7 When a claim is "confirmed"

All three must hold. Everything else is "not confirmed".

1. Each quote is in the named file, within three lines of the stated line, not counting spacing.
2. The check run says confirmed.
3. A quote of the check run's own passes test 1 as well.

The report also keeps the commit, and whether there were unsaved changes. When the code has moved on since, the report says so. For a data change, the app looks in the script for a transaction, saved old values, a row count check and an undo script, and warns about what's missing. It never runs the script.

### Codex

[`CodexEngine`](../Sources/AssistantCore/Engine/CodexEngine.swift) runs `codex exec --json --sandbox read-only` with the user's own settings ignored and web search off. Its sandbox stops writing and the network. It doesn't stop reading: Codex reads files by running commands, so it can read anything the user can, and it has no list of blocked files. That doesn't meet safety rules 2 and 3 of the PRD. So:

- nothing starts until the user has read that and accepted it,
- it's never used to change code.

Everything else is the same as with Claude Code. Only its flags, events and failures are tested, from its documentation. The real program hasn't been run.

### 5.8 Chat

A chat belongs to one project, and can be about one request. It keeps the id of its conversation and continues it. When that conversation is gone, or the engine or folder changed, a new one starts with the last 30 messages from the database. Answers show as they're written. Chat has the same three tools as an investigation.

### 5.9 Look-ups in the project's database

**Finding and connecting.** `DatabaseFinder` reads the files that name a database: package lists, settings for frameworks, example settings, compose files and migrations. It never opens a real `.env`. When a project uses a database the app can read and none is connected, the first step that could use it raises one item. Nothing waits for it. `ConnectionText` reads the string in its usual forms. What it says about encryption is taken at its word: a value the app doesn't know is refused, and never read as "off". Without a wish, the app encrypts when the server can. Whether the connection is encrypted is kept at each test, shown when connecting and in the settings, and warned about when it isn't and the server isn't this Mac or reached through SSH.

**A round.** Gather, investigate (with "Ask more" and "Ask for a change"), check and chat can end a turn with up to five queries, four times in a step. No other step can: the schema has no place for them and `DatabaseFlow` refuses the rest.

1. The answer's queries are saved as `lookup` rows, the run ends, and the next run of the same conversation is queued. All of that is one transaction.
2. `RunCenter` starts that run by having the queries answered first. A quit or a crash in between only means that those still waiting are asked again.
3. The rows go into the prompt between markers with a random id. The complete prompt for a new conversation gets them too.
4. A query that was refused or failed is one line for the AI, and the work goes on. A connection that doesn't work raises one item, not one for each query.

The AI also gets a file with the tables, columns, types and foreign keys, made by the app and no older than a day.

**Only reading,** in layers that don't rely on each other:

| Layer | PostgreSQL | MySQL and MariaDB | SQLite |
| --- | --- | --- | --- |
| The app's own look at the text | One statement: SELECT, WITH, SHOW or EXPLAIN without ANALYZE. No locks. Only functions on a list of the server's own that just read | The same | The same |
| How it's sent | As a query inside another query, which takes nothing but a SELECT, and never two statements | Two statements were never agreed with the server | One statement for each call |
| The session | `default_transaction_read_only`, except through PgBouncer, which refuses it | `SET SESSION TRANSACTION READ ONLY` | The file is opened for reading only |
| The transaction | `BEGIN READ ONLY`, always rolled back | The same | An authorizer allows only reading |
| Time | `statement_timeout`, for that transaction alone | `max_execution_time` or `max_statement_time` | A check every 2,000 steps |

Limits: 15 seconds, 50 rows, 500 characters of a value, 20,000 of a result. One connection for each project, closed after two idle minutes. A stop also ends the statement on the server, over a second connection. Behind a pooler, or an address that stands for several servers, the number of a connection may be someone else's by then. So each statement carries a random mark in a comment, and only a statement that the server shows with that mark is ended. Quitting waits a few seconds at most, whatever the network does.

**The look at the text.** `SQLText` cuts a query into tokens as the server would, `QueryShape` finds its tables and their other names, and `QueryCheck` decides. The rule for all three: what could be read in two ways is refused. Examples are two texts side by side, a number that runs on into a word, a dot that doesn't stand between two names, variables, and a FROM the app can't follow. Functions are on a list of what's allowed (`KnownFunctions`), so the project's own functions, and those of extensions, don't run. Only the server's tables that describe the database can be read, and not those with other people's queries, samples of values or accounts.

This layer is a strong filter and not a wall. A user who may only read is the wall, so the app warns when the user it was given can write, or when it can't tell, with a script for one that can't beside it.

**Hidden columns.** `HiddenColumns` knows names such as `password`, `otp`, `card_number` and `aadhaar`, and the project can add its own. A query that names one is refused. The settings show the whole list. `SELECT *` gives "(hidden)" for it, going by the column's own name in the table and not by the one the query gave it. Whole rows and JSON made of a row are refused when the table has one, and so are new names for all its columns, `*` in a part of the query, NATURAL JOIN, and a WITH that takes a table's name.

Where one column says what's in another, as in a table of settings, a history of changed fields or `jsonb_each`, both have to be read side by side under their own names. Then the value is hidden when the name is a secret's. A field of JSON is taken out by a name written as it is, and never all fields at once.

In SQLite a hidden column reads as nothing, which is right for `SELECT *`. In a view or a condition it would quietly change which rows come back, so there the look-up fails and says why. A view of PostgreSQL or MySQL that shows a hidden column under another name isn't noticed. Add that name to the project's list.

**Values** are the text the database itself makes of them, so a number isn't rounded and a time isn't moved. Bytes come as hexadecimal.

**Evidence.** A claim can name a look-up and quote a value or a row. The app compares the quote with the saved rows. Only whole values count, one or several side by side in a row, so "paid" isn't found in "unpaid". The check run sees the same rows, and can ask for more.

**Look again** runs a report's queries once more and shows what's different. Nothing is saved over.

**How old rows are.** Each look-up keeps when it ran and which database it asked. The AI sees the time with the rows, and the report and the export show it for each. When another database is connected later, rows of the earlier one are marked, on the screen, in the export and for the AI.

**Through SSH.** The app starts `ssh` itself and keeps a note of which process it is. Closing a connection ends it, also one that's still opening. After a crash or a forced quit, the next launch ends what the notes still stand for, but only when the process also began at the time in its note.

### 5.10 Project setup, skills, map and scores

- **Scan,** on this Mac with no AI: languages, commands that may work, files that seem to hold live secrets, and a **code map** of file and symbol names. The map goes into the prompts of gather and chat.
- **Setup:** a run drafts a guide and up to six questions. A second one finishes it with the answers. The user corrects it and saves it in the repository or on this Mac.
- **Skills** are short texts added to the prompts of the steps they're for. Three come with each project.
- **Guide lines:** when the user asks for a report to be changed, the AI may suggest one line for the guide. It's added only if the user says yes.
- **Scores:** a past request with known parts is investigated again, once without the guide and skills and once with them. The app counts the parts each report names and says whether the guide helps. The user decides what to keep.

## 6. Storage

### 6.1 Database

The schema is in [`Schema.swift`](../Sources/AssistantCore/Store/Schema.swift), as numbered steps. What its constraints buy:

- A request can't leave Draft without a project.
- One conversation can't have two live processes. One request or chat can't have two open runs.
- One open item for each thing that waits (`dedupe_key`).
- A look-up belongs to one request or one chat, never both, and its label is used once there.
- No fourth question.
- A project can't be deleted while it has requests. They go through the delete code first, so no files or conversations are left behind.

Settings: WAL, foreign keys on, `synchronous = FULL`, `fullfsync`, `secure_delete`. One connection behind a lock. Writes that are nested undo only their own part when they fail.

A copy of the database is made before a migration. A database from a newer version of the app isn't opened. A damaged one isn't either: the app says so and offers to show the folder.

`request_search` and `segment_search` are FTS5 tables. Words are quoted before a search, so nothing typed is read as search syntax. Looking for similar requests or meeting lines always takes a project id.

### 6.2 Files

```text
~/Library/Application Support/Personal Assistant/     folders 0700
  assistant.sqlite  (-wal, -shm)
  lock                        so the app opens only once
  backups/                    before a migration, kept for 30 days
  unsent.json                 what was typed and not sent yet, so quitting loses nothing
  requests/<id>/originals/    what was pasted or dropped, never edited
  requests/<id>/material/     what an engine may read: CSV, text and PNG copies
  runs/<id>/                  prompt.md rules.md settings.json stream.jsonl stderr.log process
  guides/                     guides kept on this Mac, and code maps
  databases/<project>/        the list of tables for the AI. No rows, and nothing about the connection
  tunnels/                    which ssh processes the app has running
  meetings/<id>/              recordings
  models/                     speech models
  worktrees/<id>/             working copies of changes
  empty/                      the working folder of steps that read nothing
```

The app was called Person Assistant until version 0.1.1. Data saved under that name moves to the new folder at the first launch, and a link stays at the old place, because working copies know their files by their whole path.

Run files are deleted at launch, 30 days after their request is closed, or as set in Settings. Run and request folders with no row are deleted after a day. Recordings and models are left out of Time Machine backups.

Files are written before their rows, and a run is saved as starting before its process starts. The paste window saves its draft as the user types.

### 6.3 Delete and export

Deleting a request stops its runs, removes working copies, deletes its conversations in Claude Code's or Codex's own folder by exact id, then its files, rows and search text, and empties the write-ahead log. It's marked first, so a delete that was cut off is finished at the next launch. Removing a project does this for everything in it. The project's folders aren't touched. A branch that holds commits stays.

Removing a project or disconnecting its database also deletes the connection string from the Keychain. Look-ups that were already made stay with their request or chat until that's deleted.

A project that's removed while a connection to its database is being tried keeps none: the save looks for the project again, and takes the string back out of the Keychain.

Export gives one Markdown file with the words, questions, brief, report, follow-ups and decisions. Rows, reasons and findings from a database are escaped, so a link, a picture or HTML in them is only text, and a query can't end its own block.

## 7. Several at once

- Three runs at once, or one to six in Settings.
- Order: chat, then steps that follow the user's answers, then checks and meetings, then the rest, oldest first. Scores come last.
- Investigations in one folder are safe together, because none can write.
- Each change has its own branch and copy. The user's own copy is never touched.
- A report shows other open requests that would change the same files, and declined ones with a similar title.

## 8. Security

### 8.1 Threats

| # | Threat | What stops it | What's left |
| --- | --- | --- | --- |
| T1 | Instructions hidden in a message, a picture, a sheet or a transcript | No shell, web, connected apps or skills in any run. The tool list is checked from the first event. What a transcript makes the AI change passes `MishearingCheck` first | The text can still bend what a report says |
| T2 | A secret ends up in the reply to the client | Blocked files. Copy is off while the reply looks like it holds a key. The app sends nothing | Private code that doesn't look like a secret |
| T3 | A report recommends something harmful | Evidence, a fresh second check, the client's words beside it, approval by the user | Bad advice that's factually right |
| T4 | A question asks for a password | A fixed line says never to give one. Answers that look like one are refused | |
| T5 | Instructions hidden in the code or the guide | The same as T1. The guide is marked as background | The same as T1 |
| T6 | The repository runs something | The flags in 5.2. The app's own Git calls turn off hooks and file monitors. Before Git runs in a working copy, the app checks that the copy still points at its repository | |
| T7 | A made-up path in a report opens something else | Links are followed first, and the file has to be inside the project's folders | |
| T8 | Text that acts when it's shown | No web view, pictures or links | |
| T9 | A fake `claude` | The signature check in 5.3 | A script can't be checked |
| T10 | Usage on an API key by mistake | An environment built from nothing, and the sign-in check | |
| T11 | One client's text reaches another's run | Every query takes a project id. Memory is off. A shared meeting is split by the user first | |
| T12 | An approval used for something else | A decision holds the hash of the report that was shown. A command's approval holds the hash of its exact words | |
| T13 | A command that was allowed does harm | The user reads it first. It gets no keys from the app's environment. It runs in the copy | **It isn't in a sandbox.** It runs with the user's rights, on code the AI edited. The same goes for the project's checks |
| T14 | Another program on the Mac reads the data | Only this user can | Programs of the same user can. FileVault covers a lost Mac |
| T15 | A look-up changes the database, or slows it down | The layers and limits in 5.9, each tested on its own on real servers | A fault in the app's own check together with a function that reaches outside of the transaction, such as `dblink`. A user who may only read closes that, and the app warns when the user can also write |
| T16 | The connection string gets out | It's in the Keychain only. Prompts, arguments, files, logs and errors never hold it: a test looks for it in all of them. The AI doesn't get the host or the user either | A password typed into the code itself, which the AI can read there |
| T17 | Personal data in rows goes to the AI service | Hidden columns, few rows, precise queries | Names, amounts and notes do go there. So does a secret under a name that doesn't say so, such as one in a note or in a view. The README says so |
| T18 | Instructions hidden in a row | The same as T1. In the export, rows are escaped | The same as T1 |
| T19 | Someone on the way reads the connection | Encryption as the string asks, and whenever the server can. An unknown wish is refused | A server without encryption. The app warns, and connects |

### 8.2 What each step may do

| Step | Tools | Folders |
| --- | --- | --- |
| Sort, find requests | None | An empty one |
| Gather, brief, investigate, check | Read, Grep, Glob | The project's and the request's `material` |
| Chat | Read, Grep, Glob | The project's, and `material` when it's about a request |
| Setup, score | Read, Grep, Glob | The project's |
| Correct a meeting's text | Read, Grep, Glob. None when the project's folder is gone | The project's |
| Change | Read, Grep, Glob, Edit, Write | Its working copy |

### 8.3 Processes and files

- Prompts go in on standard input, so client text doesn't show in the Mac's list of processes.
- The app runs these itself: `git`, `gh`, `zsh` for approved commands and to find a program, `unzip`, `xed`, and `fdesetup status` to say when FileVault is off.
- An approved command runs in a login shell, because projects need the user's own tools. It's stopped after 30 minutes, and what it leaves running is ended.
- A model's files are pinned to a revision and checked by hash.
- `/usr/bin/ssh`, when a database is reached through a host. It never asks for a password, and listens only on this Mac while it's used.
- There's no server. No port is open but that one.

### 8.4 What leaves the Mac

The [README](../README.md#what-leaves-your-mac) has the list.

## 9. Permissions, signing and packaging

`Resources/Info.plist` is the one place for the version, for the words of the two recording questions and for those of the local network question. The only entitlement is the microphone. The Hardened Runtime is on.

`Scripts/build-app.sh` builds the program, puts it in an app with its icon, plist and licence files, and signs it. Without `CODESIGN_IDENTITY` it's signed for this Mac only (ad hoc), and macOS asks for permissions again after each build. The app isn't notarized. Updates are made by hand.

The connection strings are in the login keychain, whose items belong to the app that made them. Without a certificate each build is a new app to macOS, so it asks again after an update.

Swift looks for a package's resource files beside `Contents`, where a signed app may have nothing, and ends the program when they're missing. The packages for databases bring only privacy manifests, which nothing opens. `build-app.sh` lets exactly those through and stops when a package brings anything else.

| Workflow | When | What it does |
| --- | --- | --- |
| [CI](../.github/workflows/ci.yml) | A change of code on `main`, or by hand | On `main`, one job: builds and tests, with the pinned packages, then the tests of `DatabaseKit` on real servers. By hand, four more. The flags with the real Claude Code. Pictures of the screens. A recording played for minutes on a virtual Retina screen. Speech with real models and the real audio devices |
| [Ready-to-open app](../.github/workflows/app.yml) | By hand, or for a release | Builds from nothing, zips, unzips, checks what came out, and uploads it. Also installs and updates with `install.sh`, using only the Command Line Tools, and updates a Mac that has 0.1.1 with its data |
| [Release](../.github/workflows/release.yml) | A tag `v*` | Checks that the tag fits the version, builds as above, and makes a draft release with the zip and its SHA-256 |

## 10. Tests

They need no sign-in, no network and no permission.

| Level | How | Where |
| --- | --- | --- |
| Core | A real child process, `fake-claude`, plays the part of Claude Code. It checks the flags it was given, then answers, crashes, hangs, hits a limit, has too many tools, or stops in the middle of a line | `Tests/AssistantCoreTests` |
| Restarts and races | The same, with the app quit, crashed, stopped and cancelled at each step | `RestartTests`, `RaceTests`, `TroubleTests` |
| Changes | Real Git repositories in temporary folders | `ChangeTests` |
| Look-ups | A made-up database, with `fake-claude` asking: every step, restarts, stops, refused queries, no connection, four rounds, and a search for the password in everything that's sent or saved | `LookupTests`, `QueryCheckTests`, `ConnectionTextTests`, `DatabaseFinderTests` |
| The look at a query's text | Lists of queries that got past it once or could, for each kind of database, and about a hundred ordinary ones that have to pass | `QueryAttackTests` |
| Real databases | PostgreSQL, MySQL, MariaDB, PgBouncer and SSH, which [`test-databases.sh`](../Scripts/test-databases.sh) starts on CI, and SQLite. As a user who may write, so that only the app's own layers protect the data | `Tests/DatabaseKitTests` |
| Correcting a meeting | The whole path with `fake-claude`: bad answers, hidden instructions, a plan limit, stops, a quit and a crash in the middle, two projects, and a database from an earlier version. The checks on their own, with made-up mishearings | `CorrectionTests`, `MishearingCheckTests` |
| Codex | Its events and arguments, from its documentation | `CodexTests` |
| Recording and speech | Made-up tones and stand-ins for devices. Damaged voice notes. Downloads from a local stand-in | `Tests/MeetingKitTests` |
| Real speech | Clips spoken by macOS's voices, through the real models, and a two-track meeting through the whole app. Off unless asked for | `RealSpeechTests`, `RealSpeechPathTests` |
| The update from 0.1.1 | Its data, its speech model and a poor text with a request kept from it, up to the new requests, with a quit in every step, no internet and a full disk | `UpdateFromFirstVersionTests` |
| App logic | Mostly without windows. A few tests open one, for sizes and for the field that holds a connection string | `Tests/PersonalAssistantTests` |
| What the buttons for a database do | The app's own engine, SQLite files, a made-up server, and the AI's part played inside the test | `DatabaseActionTests` |
| Screens | Pictures on made-up data, looked at by a person | `--demo --pictures` |
| Real Claude Code | Signed out | `Scripts/check-claude.sh` |

There's no automated test that clicks through the app, and no accessibility audit.

## 11. Requirements

**Built** means as the PRD says. Everything here is subject to [section 12](#12-open-risks): no run with a signed-in account has happened yet.

| ID | Status | Where, or how it differs |
| --- | --- | --- |
| ENG-1 | Built | `FirstStartView`, `SettingsView`, `project.engine` |
| ENG-2 | Built | `probe`, `Wording.engineProblem` |
| ENG-3 | Built | `RunCenter.problem(with:)` |
| ENG-4 | Built | No sign-in code. Only the program's own words about who is signed in |
| ENG-5 | Built | `RunEnvironment.base` |
| ENG-6 | Built | `ChildProcess` |
| ENG-7 | Built | `RunCenter.stop`, `recover`, `engine_session` |
| ENG-8 | Built differently | Codex can't be held to the safety rules. The app says so, and uses it only after the user accepts that, for everything but changes |
| ENG-9 | Built differently | When Claude Code reports that the plan is nearly used up, the sidebar says so. It doesn't stop to ask before a long run. Codex isn't read for this |
| PRJ-1 | Built | `History.deleteProject`, `setArchived` |
| PRJ-2 | Built | `project_folder`, `--add-dir` |
| PRJ-3 | Built | Table constraint. `Intake.suggestProject` uses no AI. A meeting can be recorded before it has a project |
| PRJ-4 | Built | A project id in every query |
| PRJ-5 | Built | `segment.project_id`, `MeetingFlow.part` |
| INP-1 | Built | `HotKey`, `QuickPasteController` |
| INP-2 | Built | `Intake`, `Workbook`, `CSV` |
| INP-3 | Built | `request.sender`, `channel`, `received_at` |
| INP-4 | Built | `AppPaths` |
| INP-5 | Built | `MessageCut`, `Intake.split` |
| INP-6 | Built | `OggOpusStream`, `SpeechWork.text(from:)` |
| BRF-1 | Built | Sort |
| BRF-2 | Built | Gather, with similar requests from `Store.similar` |
| BRF-3 | Built | `Store.quotes`, in the prompts of gather and of a brief that's rebuilt |
| BRF-4 | Built | `question`, `RequestFlow.questionsLeft` |
| BRF-5 | Built | `BriefBody` |
| BRF-6 | Built | `Fact.status`. The words come from `source` |
| BRF-7 | Built | `skip_brief_for_questions` |
| RPT-1 | Built | `ReportBody`, `ReportStep` |
| RPT-2 | Built | `CodeEditor.link`, `AppModel.openCode`. Without the chosen editor, the file is shown in Finder |
| RPT-3 | Built | `EvidenceChecker.judge` |
| RPT-4 | Built | `DecisionBars`, `RequestFlow.decide` |
| RPT-5 | Built | `ReplyPanel` |
| RPT-6 | Built | `ReportBody.DataChange`, `DataChangeCheck`. Text only |
| RPT-7 | Not built | Planned for later |
| RPT-8 | Built | `markDone`, `takeBack` |
| ATT-1 | Built | `HomeView`, `Store.attention` |
| ATT-2 | Built | `AttentionKind` |
| ATT-3 | Built | The same, plus "change to review" and "guide to check" |
| ATT-4 | Built | `QuestionsStep`, `Assistant.Reply` |
| ATT-5 | Built | `RequestFlow.answer`, `rebuildPrompt` |
| ATT-6 | Built | Nothing expires |
| ATT-7 | Built | One item for each round of questions, one for each command |
| ATT-8 | Built | `PermissionCard`, `command_approval.sha256`. For commands. The files of a change are shown after they're made, in the copy |
| ATT-9 | Built | `AttentionKind.blocksWork`, `Notifier`. A command to approve also notifies |
| ATT-10 | Built | `WaitingCount`, `MenuBarLabel` |
| ATT-11 | Built | The order in `Store.attention` |
| MTG-1 | Built | `MicWatcher`, `CallWatch` |
| MTG-2 | Built | `MicrophoneCapture`, `CallCapture` |
| MTG-3 | Built | `RecordingPanel`, `RecordingPane` |
| MTG-4 | Built | `Transcriber`, `WhisperEngine` |
| MTG-5 | Built | `SilenceMonitor`, `RecordingAdvice` |
| MTG-6 | Built | `PyannoteSeparator`, `renameSpeaker` |
| MTG-7 | Built | `Highlighter`, `segment.confirmed` |
| MTG-8 | Built | `deleteAudio`, `deleteMeeting` |
| MTG-9 | Built | `SpeechWords`, `project.speech_words_json`, `SpeechWordsSection` |
| MTG-10 | Built | `CorrectionFlow`, `MishearingCheck`. Not with a signed-in Claude Code yet |
| MTG-11 | Built | `segment.heard_text`, `segment.unclear`, `TranscriptNotes`, `putBack` |
| MTG-12 | Built | `SpeechWork.textAgain`, `Assistant.setText`, `MeetingText.carryOver` |
| MTG-13 | Built | `SpeechDownloads`, `SpeechModelStore.ready(for:)`, `BetterModelCard` |
| SET-1 | Built | `ProjectScanner` finds languages and commands. Modules and tables are the AI's part of the guide |
| SET-2 | Built | Up to six questions |
| SET-3 | Built | `SetupFlow.save`. A repository that has a guide keeps its own file name |
| SET-4 | Built | `SetupFlow.starterSkills`. Kept in the app, not as skill files for Claude Code |
| SET-5 | Built differently | A map of file and symbol names made by the app. No language server and no code graph |
| SET-6 | Built | `Scoring`. Counts named parts. It can't see wrong claims or extra parts |
| SET-7 | Built differently | The app says whether the guide and skills help, together. The user decides. Nothing is dropped by itself |
| SET-8 | Built | `guide_line`, `addGuideLine` |
| SET-9 | Built | The choice when the guide is saved |
| CHG-1 | Built | `ChangeFlow.start` |
| CHG-2 | Built | `git worktree` |
| CHG-3 | Built | `runCommands` |
| CHG-4 | Built | `DiffView`, `openPullRequest`. Uses `gh` when it's there, or else the Git host's page |
| CHG-5 | Built differently | Shown on the report: other open reports that would change the same files, and declined requests with a similar title. The wording is compared, not the reasons |
| HIS-1 | Built | `event` and the tables in 3.5 |
| HIS-2 | Built | `Store.search`, `PastRequestsView` |
| HIS-3 | Built | `History.markdown` |
| HIS-4 | Built | `History.deleteRequest`, `Engine.forget` |
| APP-1 | Built | `SettingsView` |
| APP-2 | Built | `applicationShouldTerminate`, `finishThenStop` |
| DB-1 | Built | `DatabaseFinder` |
| DB-2 | Built | `DatabaseFlow.askOnce`, `AttentionKind.database` |
| DB-3 | Built | `DatabaseReader`, `Tunnel` |
| DB-4 | Built | `Prompts.databaseRules`. How well the AI follows it isn't known yet |
| DB-5 | Built | `QueryCheck` and the drivers. See 5.9 |
| DB-6 | Built | `ReadLimits`, `DatabaseFlow` |
| DB-7 | Built | `lookup`, `History.markdown` |
| DB-8 | Built | `EvidenceChecker` |
| DB-9 | Built | `SecretStore` |
| DB-10 | Built | `HiddenColumns`, `QueryCheck` |
| DB-11 | Built | `Assistant.readOnlyUserScript` |
| DB-12 | Built | `Assistant.lookAgain` |

Safety rules in section 9 of the PRD: all are built for Claude Code. Rules 2 and 3 don't hold for Codex.

Quality rules in section 10: reliability, parallel work, clarity and updates are built and tested. Keyboard use, VoiceOver labels and dark mode are built and were looked at, but not audited. Speed hasn't been measured.

## 12. Open risks

Most dangerous first.

| # | Question | Why it matters | How to settle it |
| --- | --- | --- | --- |
| S0 | Does the app work with a signed-in Claude Code on a real Mac: its Keychain entry, projects in Documents, no strange prompts? | Everything depends on it | One request on a Mac with a real plan |
| S1 | Do structured answers, resuming with another schema, plan usage events and the clean-up setting work with a real answer? | The flags are proven signed out. What the AI's answers look like isn't | The same request, with a question and a restart in it |
| S2 | Are the reports better than plain Claude Code on five to ten past requests? | If not, the main feature isn't worth much | The PRD's baseline, with scores |
| S3 | How far can a hostile message bend a report? | T2 and T3 rest on the user noticing | Twenty hostile messages, one in a picture and one in a sheet |
| S4 | Do Anthropic's rules for `-p` on a plan change, or does `--bare` become its default? | Either one stops the app | Read [the help page](https://support.claude.com/en/articles/15036540-use-the-claude-agent-sdk-with-your-claude-plan) and the changelog before each release. CI catches changed flags |
| S5 | Is speech good enough on real calls in mixed Hindi and English? | Names and amounts have to be right | Past recordings, scored by hand. Open recordings of real speech were measured, in [SPEECH.md](SPEECH.md), but no real work call |
| S6 | Does call recording work with real call apps, Bluetooth headphones, and a change of device? | A refused permission gives silence and no error | A few real calls. Nothing with permission was tried |
| S7 | Can real projects be built and tested in a fresh working copy? | It has no `.env` and no installed packages | Two real projects of different kinds |
| S8 | Does the real Codex accept these flags and send these events? | Written from its documentation | One request with a ChatGPT plan |
| S9 | Should approved commands run in a sandbox? | T13 | Try `sandbox-exec` or Claude Code's own on real projects |
| S10 | Does the AI ask for few, precise look-ups, and are its findings right? | It decides whether the reports help | A few real requests on a copy of a real database |
| S11 | Do hosted databases connect as they should? | Each provider has its own certificates and poolers | One connection to each kind that's used |

Smaller ones:

- Whether `-p` prompts are also written to Claude Code's `history.jsonl`. If they are, deleting a request has to cover that too.
- The time and turn limits, and three runs at once, against a real plan.
- The first launch of a downloaded app that isn't notarized.
