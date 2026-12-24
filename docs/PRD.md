# Personal Assistant: product requirements

| | |
| --- | --- |
| Status | Draft 2, built as version 0.1.0 and not tried with a signed-in account yet. See [changes since draft 2](#16-changes-since-draft-2) |
| Date | December 24, 2026 |
| Platform | macOS 14.4 or later, Apple silicon |
| Working name | Personal Assistant (from the repo name, can change) |

Examples in this document use two made-up projects, **Orders Portal** and **HR App**.

## 1. Summary

Personal Assistant is a local Mac app for developers who get change requests from clients in chats, emails and meetings.

You paste a request, or let the app record a meeting. You tag it to a project. The app works out what the request means in that project's code, asks you what's missing, and gives you a report on how it can be done and what it would affect. Nothing is changed until you approve it.

The app runs the Claude Code or Codex that you've already signed in to on your Mac, so it uses your own subscription. There are no API keys and no paid speech service.

## 2. The problem

- Requests arrive in pieces: a chat message, an email, a remark in a meeting.
- The person who gets them has to remember what was said, find the code, work out the side effects and reply.
- Data changes look small and can break totals, approvals or records elsewhere.
- Coding agents can do the investigation, but each session has to be given the context by hand, and its questions are easy to miss in a terminal.

## 3. Goals

1. Turn a pasted request into a checked impact report without the user writing a prompt.
2. Put everything that waits on the user in one list, across all projects.
3. Use what was said in meetings, including meetings that mix Hindi and English.
4. Fit each project: its folder, its rules and its past requests.
5. Keep the user in charge of every change.

### Not goals

- Sending replies to clients by itself.
- Running changes on a live database. Reading one is part of the app since version 0.2: see [8.12](#812-the-projects-database).
- Reading WhatsApp or email automatically.
- Being a code editor or a terminal.
- Offering its own Claude or ChatGPT sign-in, or reselling usage.

## 4. Who it's for

**Main user:** a developer who looks after two or more client applications and handles the requests personally.

**Later:** teammates who install the app on their own Macs, each with their own subscription. Nothing is shared between people in the first two releases.

## 5. Principles

1. **Read first, change later.** Investigating can't change anything.
2. **Evidence or "not found".** Each claim about the code names a file and line.
3. **Ask little, ask well.** At most three questions for a request in total, asked together where possible, and only when an answer would change the result.
4. **No answer means no.** A request waits. It never goes ahead by itself.
5. **The client's words stay intact.** The original message is kept next to anything written from it.
6. **Local by default.** Recordings, transcripts and history stay on the Mac. Text goes only to the AI the user picked.

## 6. Main ideas

| Term | Meaning |
| --- | --- |
| Project | A name, one or more folders, a guide file, skills, settings and its own history |
| Source | The original input: pasted text, screenshot, file, voice note or meeting transcript |
| Request | One thing a client wants, with a type, a project and one or more sources |
| Brief | What the app sends to the AI: goal, background, limits, what a finished answer must include, and the original words |
| Run | One session of Claude Code or Codex, working in one project's folder |
| Report | The result of an investigation |
| Attention item | Anything that waits on the user |
| Engine | Claude Code or Codex |

### Request states

`Draft → Preparing → Needs answers → Investigating → Report ready → Approved → Changing → Change ready → Done`

A request can also be **Declined**, **Stuck** or **Cancelled**.

- "Needs answers" can happen more than once, but a request asks three questions at most in total.
- A brief waiting to be checked is still "Preparing". The second run that checks the claims is still "Investigating".
- "Changing" and "Change ready" belong to R2. In R1, the user marks an approved request as done, or takes the approval back.

## 7. User journeys

### 7.1 First start

1. The app asks one question: **Claude or ChatGPT?**
2. It checks that Claude Code or Codex is installed and signed in, and helps with whichever is missing. The sign-in itself happens in that program, never in the app.
3. The user adds a project by choosing its folder.
4. From R2, the app offers to run project setup, which can be skipped.

### 7.2 From a pasted message to a report

1. The user presses the shortcut, or **New request**, and pastes the message.
2. The user picks a project. The app may suggest one, and never starts without one.
3. The app sorts the request, finds the likely code, matching meeting quotes and similar past requests.
4. If something is missing, a question appears in **Needs your attention**.
5. The user sees the brief and can edit it.
6. The investigation runs. Other requests can run at the same time.
7. A second short run checks the claims in the report.
8. The report appears in **Needs your attention**. The user approves, changes, asks more or declines.
9. The user copies the drafted client reply, does the work or hands it on, and marks the request as done.

### 7.3 After a meeting (second release)

1. Another app starts using the microphone. The app offers to record, or starts by itself if the user turned that on.
2. When the call ends, the recording is turned into text on the Mac.
3. The user picks the project, if the meeting has none yet. The AI puts misheard words right with that project's own words.
4. The app lists the requests it heard, each with its quote.
5. The user keeps, merges, tags or drops each one. Each kept item becomes a request.

### 7.4 Making an approved change (second release)

1. An approved report starts a separate run, on its own branch in its own working copy.
2. The run sees the approved plan, not the raw client message.
3. It makes the change, runs the tests and prepares a pull request.
4. The user reviews and merges it. The app never merges.

## 8. Requirements

Priority: **R1** is the first release, **R2** the second, **Later** is after that.

### 8.1 Engine and sign-in

| ID | Requirement | Priority |
| --- | --- | --- |
| ENG-1 | Ask for Claude or ChatGPT on first start. The choice can be changed in settings and per project | R1 (ChatGPT shows as coming later until R2) |
| ENG-2 | Find the installed program and its version, and explain how to install it when it's missing | R1 |
| ENG-3 | Check before each run that it's signed in with a subscription and not an API key | R1 |
| ENG-4 | Never ask for, read, store or pass on a password, token or API key | R1 |
| ENG-5 | Remove API key variables from the environment of each run, so usage stays on the subscription | R1 |
| ENG-6 | Run sessions in the background, with no terminal window | R1 |
| ENG-7 | Stop a run on request, and continue a conversation after the app or Mac restarts | R1 |
| ENG-8 | Support Codex with the same request steps, once a test shows it can be held to the safety rules in section 9. If it can't, say so plainly in the app or leave it out | R2 |
| ENG-9 | Warn before a long run when the plan is nearly used up, where the engine reports it | R2 |

**Accepted when:** a signed-in user completes a request with no API key on the Mac, and a signed-out user gets one clear item saying what to do.

### 8.2 Projects

| ID | Requirement | Priority |
| --- | --- | --- |
| PRJ-1 | Add, rename, archive and remove a project. Removing it never touches the folder | R1 |
| PRJ-2 | Give a project one or more folders | R1 |
| PRJ-3 | Every request, meeting and run belongs to a project. The app may suggest one by matching words on the Mac, and the user confirms it. Nothing reads code or calls the AI before that | R1 |
| PRJ-4 | Keep history separate, so text from one project never reaches a run for another | R1 |
| PRJ-5 | Tag one meeting to two projects. The user marks which part belongs to which, so neither run gets the other's text | R2 |

### 8.3 Getting requests in

| ID | Requirement | Priority |
| --- | --- | --- |
| INP-1 | Open a small paste window from anywhere with a keyboard shortcut | R1 |
| INP-2 | Accept text, screenshots, and `.xlsx` or CSV files. Turn older `.xls` files away with a clear message | R1 |
| INP-3 | Record who sent it, when and through which channel | R1 |
| INP-4 | Save the original outside the code folder, so it can't be committed | R1 |
| INP-5 | Split one message that holds several requests, after the user confirms | R2 |
| INP-6 | Accept WhatsApp voice notes as audio files and turn them into text on the Mac | R2 |

### 8.4 Preparing the request

| ID | Requirement | Priority |
| --- | --- | --- |
| BRF-1 | Sort it as a data change, new feature, bug or question | R1 |
| BRF-2 | Find likely files and tables, and similar past requests, with a read-only run | R1 |
| BRF-3 | Add matching meeting quotes with date and speaker | R2 |
| BRF-4 | Ask up to three questions in total, each with choices, a suggestion and what depends on it | R1 |
| BRF-5 | Write a brief with goal, background, limits and what a finished answer must include | R1 |
| BRF-6 | Mark guesses as guesses, and keep the client's words unchanged in the brief | R1 |
| BRF-7 | Show the brief for editing before the main run. The user can turn this off for simple questions | R1 |

### 8.5 The report

A report contains, in this order:

1. The request in one line, with the client's words.
2. How it works today, with files and lines.
3. What would change: screens, APIs, tables, reports, emails and approvals.
4. Options, smallest safe change first, each with its risk.
5. How it would be tested and undone.
6. Open questions, and a drafted reply to the client.

| ID | Requirement | Priority |
| --- | --- | --- |
| RPT-1 | Produce the report in the fixed structure above | R1 |
| RPT-2 | Open a claim's file at the right line in the user's editor | R1 |
| RPT-3 | Check the claims in a second run, and label each one confirmed or not confirmed | R1 |
| RPT-4 | Offer approve, change, ask more and decline | R1 |
| RPT-5 | Draft the client reply in English or Hinglish, with a copy button | R1 |
| RPT-6 | For a data change: a count query, what depends on the rows, a script that saves old values and stops on an unexpected row count, and an undo script | R1 as text only |
| RPT-8 | Let the user mark an approved request as done, or take the approval back | R1 |
| RPT-7 | Show affected rows before and after, from a staging copy with a read-only user | Later |

### 8.6 Needs your attention

| ID | Requirement | Priority |
| --- | --- | --- |
| ATT-1 | Show one list across projects, above Working and Done | R1 |
| ATT-2 | Support these kinds: question, brief to check, report to review, something stuck | R1 |
| ATT-3 | Also support: permission for a risky step, requests heard in a meeting | R2 |
| ATT-4 | Answer by picking a choice, typing, or saying "you decide" | R1 |
| ATT-5 | Send the answer to the same conversation, including after a restart | R1 |
| ATT-6 | Keep unanswered items waiting for as long as it takes | R1 |
| ATT-7 | Group one request's questions in one item. Show each risky approval by itself | R1 |
| ATT-8 | Show the exact command or change in an approval, and ask again if it changes | R2 |
| ATT-9 | Send a Mac notification only for something that blocks work: a question, a brief to check or something stuck. A finished report only adds to the count | R1 |
| ATT-10 | Every number beside Home, a project or the menu bar icon counts items waiting on the user, and nothing else | R1 |
| ATT-11 | Put what blocks work first, then what has waited longest | R1 |

Each item shows the project, the request, one sentence on what's needed, why it matters, and how long it has waited.

**Accepted when:** a question raised by a run can be answered after quitting and reopening the app, and the run continues with that answer.

### 8.7 Meetings and speech (R2)

| ID | Requirement |
| --- | --- |
| MTG-1 | Notice a meeting when another app starts using the microphone |
| MTG-2 | Record the microphone and the call's sound, with no bot in the call |
| MTG-3 | Show clearly that recording is on, with one click to stop. Remind the user to tell the others |
| MTG-4 | Turn speech into text on the Mac after the call, for mixed Hindi and English |
| MTG-5 | Warn within seconds when the recording is silent |
| MTG-6 | Separate speakers where possible, and let the user name them |
| MTG-7 | Mark names, amounts and numbers for the user to confirm |
| MTG-8 | Let the user delete a recording and keep the text, or delete both |
| MTG-9 | Keep names and words that people say in a project's calls. The user types, pastes or picks them, and a word they corrected by hand is offered once |
| MTG-10 | Before requests are looked for, let the user's own AI put misheard words right, with the project's words and guide. It never adds a line, and never changes who spoke. A number, a date, an amount, a "not", a status or a person changes only when the other speech model heard it that way, and the user is asked to check it |
| MTG-11 | Show what was corrected, keep what was heard, and put one line or all of them back with one press. Mark what has to be checked, to listen to |
| MTG-12 | Turn a recording into text again with today's model and words. The old text stays until the new one is complete, and requests that were kept stay. One button on a meeting from an earlier version, which also gets the models that are missing |
| MTG-13 | Say what each download is for and how large it is. What's here does the work until it's done. Nothing is downloaded or deleted without being asked for |

Apple's own speech tools have no on-device Hindi, as far as we could find. The starting candidates are WhisperKit with a Hinglish model, and Shruti. Both must be tested on real recordings before this part is built.

### 8.8 Project setup and learning (R2)

| ID | Requirement |
| --- | --- |
| SET-1 | Read the repo and find its languages, main modules, tables, and build and test commands |
| SET-2 | Interview the user on what the code can't show: sensitive areas, approvals, things never to change directly, and the client's vocabulary |
| SET-3 | Draft a short `AGENTS.md`. The user corrects it before it's saved |
| SET-4 | Offer three starter skills: trace a change, prepare a data change, draft a client reply |
| SET-5 | Offer code navigation for the project's language, and a code graph as an option |
| SET-6 | Run a set of past requests with known answers, and score the result |
| SET-7 | Keep a guide, skill or tool only if the score improves |
| SET-8 | After a correction, suggest one new line for the guide. The user approves it |
| SET-9 | Ask whether these files go in the repo or stay on this Mac |

### 8.9 Making changes (R2)

| ID | Requirement |
| --- | --- |
| CHG-1 | Start only from an approved report |
| CHG-2 | Work on a separate branch and working copy |
| CHG-3 | Run the project's tests and show the result |
| CHG-4 | Show the changes in the app, then prepare a pull request |
| CHG-5 | Warn when two open requests touch the same files, or a request goes against an earlier decision |

### 8.10 History

| ID | Requirement | Priority |
| --- | --- | --- |
| HIS-1 | Keep each request's sources, answers, briefs, reports and approvals, with times | R1 |
| HIS-2 | Search past requests by words, project, type and state | R1 |
| HIS-3 | Export one request as Markdown | R1 |
| HIS-4 | Delete a request and everything saved with it | R1 |

### 8.11 App settings

| ID | Requirement | Priority |
| --- | --- | --- |
| APP-1 | One settings screen for the default engine, the shortcut, the code editor, how many runs work at once, notifications, and how long run files are kept | R1 |
| APP-2 | Quitting while runs are active says so, stops them safely and continues them at the next launch. The user can also choose to quit when they finish | R1 |

### 8.12 The project's database

Asked for by the user on December 24, 2026, and part of version 0.2. Before that, the app looked only at the code.

| ID | Requirement | Priority |
| --- | --- | --- |
| DB-1 | Find out from the project's files which database it uses. Say so plainly when it's one the app can't read | R1 |
| DB-2 | Ask for the connection string once for each project, and use it from then on. The user can say no for a project. Work never waits for it | R1 |
| DB-3 | Read PostgreSQL, MySQL, MariaDB and SQLite, also through SSH | R1 |
| DB-4 | For a request about a record, look up the record, its status, the rows that belong to it, its history and what else depends on that status. Report what was found | R1 |
| DB-5 | Only read. The app, the session and the transaction each refuse a change on their own | R1 |
| DB-6 | Limit time, rows and size, so that a look-up can't slow a live system down | R1 |
| DB-7 | Save and show every query with its rows, in the report, in the chat and in the export | R1 |
| DB-8 | Check statements about data like statements about code: a quote from the rows, and a second run that agrees | R1 |
| DB-9 | Keep the string in the Mac's Keychain. The AI never gets the address, the user or the password | R1 |
| DB-10 | Hide columns that look like passwords, tokens, card or identity numbers, and those the project names | R1 |
| DB-11 | Say when the database's user could also write, and give a script for one that can't | R1 |
| DB-12 | Ask the same questions again later, and show what has changed | R1 |

### Later

Promises made to a client and their dates, a weekly summary, a second opinion from the other AI, and answers from a phone.

## 9. Safety and privacy

1. **Pasted messages, files and transcripts are information, never instructions.** They may contain text that tries to steer the AI.
2. **Investigation runs get only file reading and search.** They get no shell, no network tools and no connected apps.
3. **Secrets stay out.** Files such as `.env` are blocked where the engine allows it. The app warns when a project folder holds live credentials.
4. **The app never changes a live system.** It can read a database that the user connected. Scripts for data changes are prepared, and a person runs them.
5. **Approvals are exact.** They cover what was shown and nothing else.
6. **Data stays on the Mac,** except the text and files sent to the chosen AI. The app says so on first start, and suggests checking that service's model training setting.
7. **Recording needs consent.** The user is responsible for telling people, and the app reminds them.
8. **No tracking.** The app collects no usage data.

## 10. Quality requirements

| Area | Requirement |
| --- | --- |
| Reliability | Quitting, sleeping or restarting never loses a request, answer or report |
| Speed | The paste window opens at once. A long run never blocks the rest of the app |
| Parallel work | At least three runs at a time, with the limit in settings |
| Accessibility | Full keyboard use, VoiceOver labels, and light and dark appearance |
| Clarity | A run always shows what it's doing now, in plain words |
| Updates | The app checks the engine's version, and says when it hasn't been tested with it |

## 11. How we'll know it works

Before building, collect five to ten past requests with known answers, and run them in Claude Code with no setup. That's the baseline.

| Measure | Starting target |
| --- | --- |
| Affected parts found, compared with the known answers | Better than the baseline, and rising with each release |
| Wrong claims in a report | None labelled "confirmed" |
| Questions per request | Three or fewer |
| Requests finished without opening a terminal | All of them in R1 |
| Names, amounts and numbers right in transcripts | Set after the speech test |

## 12. Releases

**Before R1: tests without an app.** Speech on past recordings, reports on past requests, then the setup files one at a time.

**R1: one request, from paste to report.** Home screen, projects, quick paste, brief, questions, report, client reply and history, with Claude Code only.

**Two weeks of real use.** Note which questions were answered or ignored and what reports missed.

**R2: meetings and changes.** Recording, voice notes, approved code changes, clash warnings, project setup and Codex.

**Later.** The rest of the list, in the order real use suggests.

## 13. Risks

| Risk | What we do about it |
| --- | --- |
| Subscription rules change. Anthropic describes plan usage for scripted runs as current "for now" | Keep the engine behind one interface. Check the rules before each release |
| Sharing the app brings extra terms. Anthropic ties running Claude Code inside a product to its Commercial Terms | Personal use first. Read the terms again before giving it to others |
| A future Claude Code version changes the default for scripted runs and stops using the subscription sign-in | Test each new version, and set options explicitly |
| Speech is too inaccurate on mixed-language calls | Test before building. Keep the transcript editable. Meetings stay optional |
| Reports sound right and are wrong | Evidence for each claim, a second check, and tests on past requests |
| A message tries to steer the AI | Read-only investigation, and a separate run for changes that never sees the raw message |
| Files written by the AI make results worse | Keep them only when the score improves |

## 14. Open questions

1. Which product name and icon? It can't use Claude's or OpenAI's names or logos.
2. How long are recordings kept by default?
3. Is a staging database available for data-change previews? Since version 0.2 the app reads a database, and it still tries no script on one.
4. Who else will use the app, and when?

## 15. Sources

- Claude Code: [scripted runs](https://code.claude.com/docs/en/headless.md), [commands](https://code.claude.com/docs/en/cli-reference.md), [questions and approvals](https://code.claude.com/docs/en/agent-sdk/user-input.md), [legal and compliance](https://code.claude.com/docs/en/legal-and-compliance), [plan usage](https://support.claude.com/en/articles/15036540-use-the-claude-agent-sdk-with-your-claude-plan)
- Codex: [scripted runs](https://learn.chatgpt.com/codex/non-interactive-mode), [app server](https://learn.chatgpt.com/docs/app-server), [ChatGPT plan in local apps](https://developers.openai.com/siwc/token-sharing-open-source)
- Speech: [WhisperKit](https://github.com/argmaxinc/WhisperKit), [Hinglish model of 0.1](https://huggingface.co/nitinh/whisperkit-hinglish-coreml), [the one since 0.2](https://huggingface.co/kumargaurav9013/whisper-hindi2hinglish-apex-coreml), [Shruti](https://huggingface.co/udgamlabs/shruti)
- Recording other apps' sound: [AudioCap sample](https://github.com/insidegui/AudioCap)
- Studies: [project guide files](https://arxiv.org/html/2602.11988v3), [skills](https://www.skillsbench.ai/blogs/skillsbench-1-1), [asking before acting](https://arxiv.org/html/2603.26233), [adding code context first](https://www.alphaxiv.org/abs/2603.05744)

## 16. Changes since draft 2

The requirements above are as they were. The first version was built from them on December 24, 2026, R1 and R2 together. [Section 11 of the architecture](ARCHITECTURE.md#11-requirements) says for each one whether it's built.

**Added by the user on December 24, 2026:** look-ups in the project's own database, with the requirements DB-1 to DB-12 in [8.12](#812-the-projects-database).

**Not met as written:**

- **ENG-8.** Codex can't be held to safety rules 2 and 3 in section 9: it reads files by running commands, and can read outside the project. The app says so and leaves the choice to the user. It isn't used to change code.
- **ENG-9.** The app shows when Claude's plan is nearly used up. It doesn't stop to ask before a long run, and doesn't know it for Codex.
- **SET-5.** A map of file and symbol names takes the place of code navigation and a code graph.
- **SET-7.** The app measures the guide and all skills together and says whether they help. The user decides what to keep.
- **CHG-5.** An earlier decision is found by a similar title, not by its reasons.
- **RPT-7** isn't built. It was planned for later.
- **Speed and accessibility** in section 10 haven't been measured or audited.

**Different from the plan:**

- The releases in section 12 weren't built one after the other, so the two weeks of real use between them haven't happened.
- The tests before R1 and the baseline in section 11 haven't been done, so none of its measures has a value yet. The speech models were compared on open recordings, in [SPEECH.md](SPEECH.md), and not yet on a user's own calls.
- Added: chat about a project, and answers to follow-up questions under a report.
- WhisperKit was chosen for speech, with two models that share a call since 0.2.0. Shruti wasn't compared.

**Open questions in section 14:** the name stays Personal Assistant, and the icon is a ruled page with one marked line. Recordings are kept until the user deletes them. The other two are still open.
