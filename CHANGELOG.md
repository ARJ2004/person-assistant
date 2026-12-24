# Changelog

## 0.2.0, not released yet

- Connect a project to its database: PostgreSQL, MySQL, MariaDB or an SQLite file. The app sees in the project's files which one it uses, and asks for the connection string once for each project.
- From then on, a request like "move this invoice back to in progress" is looked up in the database too: the record, its status, the rows that belong to it and its history. The report shows each query and what came back, and statements about data are checked like statements about code. Chat can look things up as well.
- It only reads. Queries that could change something are refused by the app and by the database, results are limited, and columns that look like passwords, tokens or card numbers stay hidden. Only the server's own functions that just read are run. In a table of settings, the value stays hidden when its name is a secret's.
- The sheet warns when the database user it was given can also write, because a user that can't is the only real wall, and has a script that makes one. It also says whether the connection is encrypted, and refuses a wish for encryption that it doesn't know instead of going on without.
- Look again runs a report's queries once more and shows what has changed since. A report from before the database was connected can be taken up again with it. Each look-up shows when it was read, and rows of another database than the one that's connected now are marked.
- The connection string is kept in the Mac's Keychain. The AI never sees it.
- `pa database` connects, tests and asks from a terminal.
- After a call is turned into text, Claude or ChatGPT puts misheard words right with the project's own names, words and guide, before requests are looked for. The app checks each change: a number, date, amount, "not", status such as approved or paid, or person changes only when the other speech model heard it that way, and then you're asked to check the line. No line is added or moved. Corrected words have a dotted line, what was heard is one press away, and one line or all of them can be put back. Switch it off in Settings.
- Lines to check are marked, with a button that plays them.
- Names and words people say in calls, for each project, typed, pasted or picked from what the app found. When you correct a line by hand, the app offers once to remember the word. Voice notes use them too.
- Calls are turned into text by two models, one after the other: one for English, one for Hindi and mixed sentences. In a test on open recordings, 20 of 100 words were wrong where it was 29 before. The app says which one is listening and how far it is.
- Lines that said only "nan" are gone.
- Turn a recording into text again with today's models and words. The old text stays until the new one is complete. Names of speakers carry over, and requests you kept aren't listed twice. Meetings from an earlier version have one button for it, which downloads what's missing first.
- Settings move from the old speech model to the new pair. The Meetings page says what's left to download, 1.47 GB, and what each part is for. The old model does the work until then, and it's only deleted when you say so. If you had picked another model, it stays.
- A download that was cut off by quitting goes on at the next launch. With a full disk or no internet it says so, and what has arrived is kept.
- On a Mac with less than 12 GB of memory, only one model is in memory at any time.

## 0.1.1, not released yet

- Fixed: the app could close in the middle of a recording on a Mac with a Retina screen. The small recording window kept resizing itself without end. The recording up to then was saved.
- The app is now called Personal Assistant. What was saved under the old name, Person Assistant, moves over by itself the first time it opens.

## 0.1.0, not released yet

The first version.

- Paste a client's message, screenshot, Excel or CSV file, or voice note, and get a report on how to do it and what it would affect. Each statement about the code names a file and line and is checked a second time.
- One list of everything that waits on you, across projects: questions, briefs, reports, changes, permissions and problems.
- Chat with Claude or ChatGPT about a project, with conversations that carry on after a restart.
- Record a call on this Mac, turn it into text on this Mac, and pick the requests heard in it.
- Make an approved change on a branch in a separate copy, run the project's checks and open a pull request. The app never merges.
- Project setup: a guide drafted from the code and your answers, three starter skills, and tests from past requests that show whether the guide helps.
- Runs through the Claude Code or Codex you're signed in to. No API keys.
