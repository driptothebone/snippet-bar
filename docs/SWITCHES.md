# Switch snippets

In Dashboard, add or edit a snippet and choose **Kind → Switch**. Enter a trusted foreground shell command in **Command**. Up to three switches are allowed across all categories. The menu, Retro **Switches** card and Dashboard show toggles sharing the same supervised runner. The Dashboard detail and panel also show **Off**, **On since HH:MM**, or **Stopped (exit N)**. Selecting a Dashboard switch opens its detail without running or copying the command. Turning on runs the command; turning off stops it. A switch you leave on stays on across quits, crashes, restarts and updates: see [Relaunch](#relaunch).

Switch commands run as your macOS account through `/bin/zsh -c`, with the app's environment and no login-shell startup. stdin, stdout and stderr go to `/dev/null`. Commands are **not sandboxed** and can use your files, network and other account privileges. Only save commands you trust. Commands beginning with `sudo` after whitespace trimming are refused: admin commands cannot run as a switch; add them as normal text snippets instead. There is no password or administrator-privileges path. This prefix check is a usability restriction, not a shell sandbox.

The starter **Keep Mac Awake** command is `caffeinate`: it prevents idle sleep while running. It does not promise lid-closed operation or prevent all sleep conditions. To keep the display awake too, edit the command to `caffeinate -d -i`.

## Lifetime

Each switch launches a separate, headless supervisor mode of the same Snippet Bar executable, before any UI or data loading. It uses `posix_spawn` to start `/bin/zsh -c COMMAND` in its own process group. The app owns the sole write end of a lifetime pipe. Off closes it; process exit/crash closes it in the kernel, including a SIGKILL crash. The supervisor is not a shell-profile or Terminal process. It sleeps in one `kevent` wait with no timer, so it does not wake while nothing happens: it wakes when the command's leader exits, when the lifetime pipe has data (ignored) or reaches EOF, or when its owner exits. It then also checks its parent identity (reparenting avoids recycled-PID checks). Each watch is registered before the state is checked again, so an exit just before registering is not missed; if something cannot be watched, the command is stopped rather than left running unwatched.

On EOF, a changed parent, or spontaneous command exit, the supervisor sends SIGTERM to the entire command group, gives it one second, then sends SIGKILL and reaps the leader. Exit observation uses `waitid(WNOWAIT)`, retaining the leader's PID until the last group signal so the process-group identifier cannot be recycled during the grace. Background descendants in the same group are included. Editing/deleting a running switch closes its pipe before replacing the in-memory document, including edits loaded from another writer. A runner retains the stopping supervisor until it exits, so toggling on during teardown cannot start an overlapping instance.

Use foreground commands, not daemon launchers: a command deliberately detaching into another session/process group escapes process-group management. External services a command contacts are not child processes. Killing the supervisor itself is also outside the UI-crash guarantee. No guarantee is made for system suspension or power loss.

Tests spawn only disposable fixture commands and a scratch Python owner, kill that owner with SIGKILL, and verify the leader, descendant and supervisor are no longer running. They never kill the real app or an unrelated `caffeinate`. Relaunch tests (`SwitchResumeTests`) use a temporary folder for `running-switches.json`, never the user's.

## Relaunch

Snippet Bar remembers which switches are on in `running-switches.json`, next to `snippets.json` (owner-only, atomic writes). For each switch the file holds only a SHA-256 fingerprint of its category, name and exact command, plus the supervisor's process ID, never the command itself. A long command therefore cannot make the file too large to load, and one switch cannot stop the others resuming. A switch is recorded when its command starts and removed when you turn it off, edit or delete it, when its command exits by itself (it shows **Stopped (exit N)**) or when it cannot start. Quitting from the menu, an update, a restart or a crash still stops the command (see Lifetime) but keeps the record: you did not turn it off.

At the next launch, once Snippet Bar is the only running copy, each recorded switch starts again, once, and shows as on. It starts only if `snippets.json` still holds a switch whose category, name and exact command match the saved fingerprint; anything else is dropped, so the file can never start a command you have not saved as a switch. If the previous copy's supervisor for that switch is still finishing (quit and reopen within a second), the switch shows as on and waits for it, and the old and new command never run at the same time. The wait has no time limit that lets the new command start anyway: after three seconds the switch keeps showing as on with **Waiting for the previous copy to finish**, checks about once a second, and starts only once that supervisor has ended. Turning the switch off, at any point while it waits, cancels it. Turning it back on while that supervisor is still alive waits for it again in the same way (and records the switch as on meanwhile); it never starts alongside it. Snippet Bar only checks that the saved process still exists; it never signals a process taken from the file. If that ID has been reused by an unrelated long-running process, the switch keeps waiting while that process runs; turning it off and quitting Snippet Bar clears the record, so the next launch starts with it off and turning it on then starts at once. A missing, unreadable, foreign or unknown-format file resumes nothing. This works the same for every switch; nothing is tied to Keep Mac Awake.

Known limit: the wait is tied to the same switch name and to the saved record. Renaming a switch, or quitting and reopening Snippet Bar after turning a switch off, within about one second of quitting (while the previous supervisor is still finishing) can briefly start a second copy of that command. For Keep Mac Awake a one-second overlap is harmless.

One-shot actions (Copy, Paste, Execute, macros) are never recorded and never run again on their own.

A test copy started with its own `SNIPPETBAR_DATA_DIRECTORY` reads and writes the file in that folder only, so it never resumes your switches.

## Command line

`snippet-bar switches` lists them; `snippet-bar switch on CATEGORY NAME --yes` and `switch off CATEGORY NAME` ask the running app to turn one on or off, exactly as its toggle does, through a request file in the snippets folder that names the switch only by its fingerprint ([docs/CLI.md › Switches on macOS](CLI.md#switches-on-macos)). Turning one on starts a shell command, which grants control, so it needs `--yes` (check with the user first); without it nothing is requested. It never starts a command itself on macOS: with no running app it fails and changes nothing. `snippet-bar edit … --kind switch|text` turns a text snippet into a switch and back, in one save.

## Linux

The Linux command line runs switches itself, under the same lifetime contract and with the same `running-switches.json`; `snippet-bar resume --yes` (at login) plays the part of the relaunch; like `switch on --yes`, it starts saved commands, so it asks for the confirmation. See [docs/CLI.md › Linux](CLI.md#linux).

## Starter content and migration

The repository seeds bundled examples only when `snippets.json` does not exist. Existing files do not receive those text examples and malformed files are never replaced.

On the first app launch with switch support, an existing document without switches receives one **Keep Mac Awake** (`caffeinate`) switch. A document already containing a switch gets only the migration flag. The app does this through the existing serial background store-save queue, directory lock and expected-document comparison. A rejected save shows the usual error; an unsaved migration is retried at the next launch. If the existing Mac category already has a text snippet named Keep Mac Awake, the switch uses a fresh Mac 2 (or subsequent) category without overwriting it.

Deleting the starter switch preserves the migration flag in the same saved document, so it will not return at the next launch. Fresh bundled content is already marked migrated. The CLI and dashboard bridge do not perform the app's upgrade migration.

## JSON format

Ordinary strings and existing macro objects still decode as text snippets. The optional `kind` field accepts `text` (ordinary Copy/Paste/Execute) and `switch`. Missing kind keeps the legacy behavior. Unknown kinds produce a validation error and the file is retained unchanged.

```json
{
  "$snippetBar": {"switchMigration": true},
  "Everyday": {"Greeting": "Hello!"},
  "Mac": {
    "Keep Mac Awake": {"body": "caffeinate", "kind": "switch"}
  }
}
```

Switch objects contain only `body` (the command) and `kind`. They cannot carry a row action or global shortcut. The maximum of three and command validation apply to mutations, decoding and encoding, not just the editor. Text snippets retain their earlier encoding (plain string for Copy without a shortcut, structured `action` objects otherwise).

The boolean `$snippetBar` metadata object is not a category: a boolean in this position was never valid in the legacy category format. If an existing category owns that name, the encoder appends underscores to find a free metadata name; legacy category content is preserved. The metadata marker is recognized only in `$snippetBar`-prefixed names with the exact boolean record shape. Files containing switches or metadata require 1.3.6 or later; older versions report a load error and do not rewrite them.
