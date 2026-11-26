# Privacy

Snippet Bar runs locally. The app has no network client or listener, account, analytics, telemetry, advertising or sync. It does not automatically send data anywhere.

## Data stored on this Mac

Snippet Bar stores categories, snippet names and bodies, actions, shortcuts, switch commands and migration metadata in `~/Library/Application Support/SnippetBar/snippets.json`. The file is written atomically with owner-only file permissions. Snippet Bar does not log snippet contents.

Appearance, window and Dock/menu-bar choices are stored in the app's macOS preferences. Switches left on are remembered in `running-switches.json` next to `snippets.json`. That file records fingerprints of the saved switches and supervisor process IDs, not their command text.

Deleting a snippet or category removes it from the saved snippet document. Removing the app does not itself remove its snippet document or macOS preferences.

## Clipboard, paste and Accessibility

Copy writes the selected snippet body to the macOS clipboard. Paste uses Accessibility permission to send a paste keystroke to the app that was captured as the target. The target app receives the snippet through the macOS clipboard.

For Paste, Snippet Bar reads eligible existing clipboard items into memory, up to 4 MiB, temporarily replaces them with the snippet and attempts to restore them after 500 milliseconds. It refuses protected, changing or oversized clipboard contents and does not save the clipboard snapshot to disk. It observes the target app's bundle identifier to avoid pasting into the wrong app and does not save that identifier.

## Commands

The app shows the exact executable and arguments and asks before running an Execute snippet. Switches run when turned on and resume when the app next starts if left on. The app discards the commands’ standard input, output and error streams. These commands are not sandboxed: a command can read files, use the network or share data with the user's account permissions. Snippet Bar does not inspect or control what a user-approved command does.

## Command-line tool and local bridge

The bundled command-line tool reads and changes the same local snippet document. Its list and show commands can print snippet data when the user invokes them. It can also write to the clipboard, run Execute snippets, and ask the running app to paste or turn a switch on or off. `run`, `paste` and `switch on` require `--yes`. CLI `run` inherits the terminal’s input and output unless `--json` is used; review the command before running it.

The optional dashboard bridge communicates only over the invoking process's standard input and output. It has no network listener or URL scheme. A local process that invokes its list operation receives the saved snippet names, bodies and actions; confirmed copy, paste and execute requests can perform the requested action. Bridge errors do not log request contents.

## Changes and questions

This notice describes the current version. If a future version changes what the app collects or shares, this notice and the release notes change in the same release.

Questions: open an issue on this project's GitHub page.
