# Security

## Reporting a problem

Please don't open a public issue. On this repository's page, go to the Security tab and choose **Report a vulnerability**. Only the maintainers can see it. If that button isn't there, open an issue that says only that you'd like to report something in private, with no details.

Say which version or commit, what you did and what happened. Use made-up data. This is a small project with no promised reply time.

Only the newest version gets fixes.

## What the app may do

- **Run Claude Code or Codex** with the user's own sign-in, and nothing of theirs in the environment except names such as `HOME` and `PATH`. The app never reads or stores the sign-in of Claude, ChatGPT or a Git host.
- **Let Claude Code read and search** the project's folders and the files of one request. No commands, no web, no connected apps, no hooks or servers from the repository. The app checks the list of tools each run reports, and stops a run that has more.
- **Let Claude Code edit files** only in a separate working copy, for a change the user approved.
- **Run commands itself**, as the user and with the user's rights: Git and `gh`, the project's saved check commands, and commands the user allowed word for word. These aren't in a sandbox. They run in the separate copy, on code that the AI has edited. When a database is reached through SSH, also `ssh`, with the user's own set-up and never with a password.
- **Record** the microphone and the sound of other apps, when the user starts it or has chosen automatic recording. A recording stays on the Mac.
- **Read a project's database,** when the user has connected one. The AI asks for a query, the app checks it, runs it and gives back the rows. Only the server's own functions that do nothing but read are run. The AI never gets the address, the user name or the password. The connection string is in the Mac's Keychain, on this Mac only. The connection is encrypted when the server can, or as the string asks, and the app says when it isn't.
- **Reach the network** only for that database, and to download a speech model from huggingface.co and check it against its published hash. Claude Code, Codex, Git and commands use the network themselves.

It never merges, never sends anything to a client, and never changes a database.

## Known limits

- Text from a client, a repository or a meeting may try to steer the AI. It can't give a run more tools, but it can bend what a report says. Read a report before you act on it.
- Blocked files, such as `.env`, are blocked by Claude Code's own rules. That's a strong filter, not a wall.
- **Codex has weaker limits.** It can read any file the user can, and doesn't skip secret files. The app says so and uses it only after the user accepts that. It's never used to change code.
- **Rows from a connected database go to the AI service you picked,** and are saved with the request. Columns with names like `password`, `token` or `card_number` are held back by their name. In a table of settings, a value is held back when the name beside it is a secret's. A secret in a column called `notes` isn't, and neither is one that a view shows under another name.
- Reading is held to by the app's own check of each query, a read-only session and a read-only transaction. The check is a strong filter, not a wall: a query that finds a fault in it could show a hidden column, or run a function that reaches outside of the transaction, for example to another server. **Use a database user that may only read, and only what it needs to.** That's the only real wall. The app warns when yours can also write, and has a script for one that can't.
- **A server without encryption** lets others on the way read the password and the rows. The app connects all the same, and warns you.
- Data on the Mac isn't encrypted by the app. Other programs running as the same user can read it.
- The app isn't in Apple's sandbox and isn't notarized.

More in [the architecture](docs/ARCHITECTURE.md#8-security).
