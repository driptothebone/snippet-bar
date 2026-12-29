# AGENTS.md

This file is for coding agents. **Part 1** helps you set up snippet-bar for a user. **Part 2** is for agents changing this repository's code.

Actionable work lives in GitHub issues. Do not create session logs, flag files or progress notes.

---

# In every session

The person you work with often reads on a phone, between other things, with no context. They need to see at a glance where the work stands.

- A session works on one GitHub issue. Read the issue, its comments and any linked PR or review first, then do the research you need before proposing anything.
- Lead with the answer in plain words: what is wrong, what you found, and the fix you recommend, or the one choice you need from them. Leave out file paths, test names and history unless they ask.
- In an interactive session, make no edits until the person says go.
- Check a doubt before you raise it. For example, if CI runs the full test suite, green CI on the pushed head already proves the suite passed.
- Genuinely separate work you find becomes its own issue, not part of this PR.
- End every reply with exactly one status line, as the very last line:
  - `✅ PR #N ready to review`: pushed and marked ready for review on GitHub. CI and review run after that; you don't wait for them.
  - `✅ Nothing left here: <why, in a few words>`: merged, closed or handed off; the session can be closed.
  - `⏳ Not done: <what is left, in a few words>`
  - `❓ Waiting on you: <the one question>`

# Part 1 — Setting up snippet-bar for a user

snippet-bar is a local macOS menu-bar app for saved text snippets and small macros. It has no network service and needs no account.

1. **Install** the release DMG from GitHub Releases ([RELEASE.md](RELEASE.md), [INSTALL.txt](INSTALL.txt)). Compare its SHA-256 with the release page. The release is Developer ID signed and notarized by Apple: on first open the user clicks **Open** on macOS's downloaded-app question. Source builds are ad-hoc signed. If macOS rejects the signature, stop. Do not disable Gatekeeper or strip quarantine.
2. **Permissions:** pasting into other apps needs **Accessibility**. Only the user can grant it; `snippet-bar doctor` reports it with the exact place (**System Settings › Privacy & Security › Accessibility**, turn on Snippet Bar). Tell them the exact click. Never automate or bypass it.
3. **Command line:** on by default. At launch the app links its offline `snippet-bar` command as `~/.local/bin/snippet-bar` (only where that path is free or already its own link; never over someone else's file). No Settings click is needed; `snippet-bar cli status` shows the link and `PATH`, and **Settings › Agents** can remove or reinstall it. Everything the app does is a command ([docs/CLI.md](docs/CLI.md)): snippets, categories, copy, `run --yes`, switches (through the running app), macros, `settings` (theme, Dock, menu bar…) and `doctor`. Use `--json`. Deleting, running a command (`run`, which grants control) and `paste` need `--yes`: check with the user first. `paste CATEGORY NAME --target BUNDLE_ID --yes` types a Paste snippet into the named app through the running app; it needs Accessibility and never pastes into whatever is in front.
4. **Execute snippets** run commands on the user's Mac after a confirmation. Never create or import one without showing the user the exact command.
5. Report what you installed, which permissions are still needed and anything you changed.

---

# Part 2 — Changing the code (contributors)

Work is tracked in GitHub issues: [CONTRIBUTING.md](CONTRIBUTING.md) covers labels, pull requests and releases.

## Scope and boundaries

- Native Swift app (`Package.swift`, `Sources/SnippetBar`, `Tests`). Do not commit app bundles, build caches, credentials, machine-specific paths or private notes.
- Building is never permission to install, launch the installed app, touch the user's snippets, publish or clean up. Those are owner decisions, asked each time.
- Keep extra Git worktrees outside this repo.

## Build and validate

```sh
swift build && swift test
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s scripts/tests
python3 scripts/bounded_build.py run    # managed universal app at .bounded-output/SnippetBar.app
```

The bounded build runs `scripts/build-app.sh` with a 4 GiB space reserve; see [docs/BUILD-STORAGE.md](docs/BUILD-STORAGE.md). Never bypass a low-space refusal. UI changes need both themes and a real launch of a test copy; tests never use the user's real snippet file.

Where `mac-run` exists, run the Swift commands above through it, as shown in the next section.

## Heavy work on the maintainer's computers

Only for computers that have the command `machines`. Skip this anywhere else. `machines setup` prints the full rules, also for the other computers.

- **Heavy build on the Mac mini** (Xcode, Swift, signing): put `mac-run --disk N --` in front. N is how many GB it needs while building. Builds run one after the other. When it refuses because the disk is too full, this project's rule applies: managed build output is removed only after the owner approves the exact `plan`.
- **Heavy command on one of the other computers:** they have a queue command too, and `machines setup` prints it. Add `--project <name>` to it when starting over SSH outside a T3 thread.
- Run heavy commands in the background or with a long timeout. When the queue says there is no room soon, tell the maintainer in this thread what takes the room and ask what to do, then carry on with work that needs no heavy command.
- If nobody answers, leave the job in the queue. Never go around the queue, stop someone else's job, or change the priority (`machines priority` is read-only for agents; only the maintainer changes it).
- **Need a simulator, phone, engine, model or other big tool?** Run `machines <name>` before you install one. It says which computer has it and how busy that is. "Unknown" or "not on the list" means ask the maintainer.
- Heavy commands here: `mac-run --disk 5 -- python3 scripts/bounded_build.py run`, `mac-run --disk 1 -- sh -c 'swift build && swift test'` and `mac-run --disk 1 -- bash scripts/verify_fresh_snapshot.sh`

## Invariants

- Snippet writes go through the repository's advisory lock with stale-write checks; the CLI and the app never overwrite each other's changes.
- The CLI is offline and does everything the app does (`SnippetCLI.appActions` lists each app action and its command, `CLIParityTests` checks them). A new app action needs its command in the same change. It acts only on an explicit command (`copy`, `run --yes`, `switch on|off`, `paste --target BUNDLE_ID --yes`, `settings set`). Paste goes through the running app, needs Accessibility (`doctor` reports it) and an explicit target app; it never pastes blind. On macOS switches go through the running app (request files in the snippets folder, by fingerprint only); on Linux the command runs them itself (`resume` at login). No network API.
- The `~/.local/bin/snippet-bar` link (`CLILink`) is created only on a free path or over a link into a Snippet Bar app, never over, through or instead of anyone else's file, and never fails the launch. A user's Remove is remembered per link path.
- Linux builds only the CLI (`Package.swift` `#if os(Linux)`): keep the shared files in its list free of AppKit/SwiftUI/Carbon, and put Linux-only code in `Linux/` folders.
- Execute snippets use structured argv and always ask before running. They are not sandboxed; say so plainly in docs.
- Paste targets the app captured when the panel opened; never paste blind into whatever is frontmost.

## Releases

Public source comes only from the allowlisted export (`scripts/release-allowlist.txt`, [docs/PUBLIC-EXPORT.md](docs/PUBLIC-EXPORT.md)); `scripts/verify_fresh_snapshot.sh` checks it. Packaging: `scripts/package-dmg.sh` and `scripts/verify-release.sh`. Release builds use the [Developer ID route](docs/DEVELOPER-ID.md); source builds stay ad-hoc signed. Notarization uses a local credential profile, never secret values in source or logs. Publishing, pushing, releases and visibility changes need explicit owner approval.
