# Command-line tool

`snippet-bar` lets you, a script or an agent acting for you do everything Snippet Bar does without opening its window: list, show, add, edit and remove snippets and categories, copy a snippet, run an Execute snippet (`--yes`), paste a Paste snippet into an app you name (`--yes`), turn switches on (`--yes`) and off, set or clear macro shortcuts, change the settings (theme included), quit the app (`--yes`) and check the setup (`doctor`). Only granting a permission stays with you ([what only you do](#what-only-you-do)). On Linux, where there is no app, the same command runs switches itself ([Linux](#linux)).

## Where it is

The app bundles it at `Snippet Bar.app/Contents/Helpers/snippet-bar` and turns it on by itself: at launch it links it as **`~/.local/bin/snippet-bar`**, so a terminal can run just `snippet-bar`. No Settings click is needed.

- It creates `~/.local/bin` if it is missing.
- It links only where that path is free, or holds a link of its own that is broken because the app was moved or deleted. A link counts as its own only when it points into a **Snippet Bar** app's `Contents/Helpers/snippet-bar`: an app whose `Info.plist` says `com.driptothebone.snippetbar` (whatever it is called), or, when the app is gone and nothing can be read, one named `Snippet Bar.app`, `SnippetBar.app` or a copy of those (`Snippet Bar 2.app`). A link into any other app's `Contents/Helpers/snippet-bar` (`Unrelated.app`, `Other.app`), working or broken, is someone else's. A working link to another copy of Snippet Bar is left as it is; `snippet-bar cli install` (or **Reinstall**) points it at this copy.
- It never overwrites, follows or removes a file, folder or link that is not its own (at launch, on `cli install` and on `cli remove`), and a problem never stops the app from launching.
- If you remove the link (**Settings › Agents › Remove** or `snippet-bar cli remove`), Snippet Bar remembers that and leaves it removed at every launch, until **Reinstall** or `snippet-bar cli install`. Deleting the link by hand is not remembered: the next launch makes it again. The choice is kept per link path, so a test copy started with a temporary `HOME` never changes it.
- `HOME` decides where the link goes (an absolute `$HOME`, else your account's home folder).

**Settings › Agents** shows the link, whether `~/.local/bin` is on your terminal's `PATH` (it asks your login shell once), **Remove** or **Reinstall**, the exact path of the helper and a button that copies a one-line instruction you can paste to your agent. If `~/.local/bin` is not on your `PATH`:

```sh
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zprofile   # then open a new terminal
```

The link points into the app, so the tool always matches the app it came from. The helper is a small launcher: it resolves its own path (through such a link) and runs the app's executable, `../MacOS/SnippetBar`, in command-line mode. Commands never start the menu-bar app or show a window. The explicit `open` command instead asks macOS to launch or reopen this exact app bundle; `switch` and `paste` ask the running app and fail if it is not running.

## How it works

The tool reads and writes the same file as the app, `~/Library/Application Support/SnippetBar/snippets.json`, with the same safety rules: owner-only atomic saves, the same nonblocking advisory lock the app and the dashboard bridge take, and a stale-write check. Every change is applied to the file as it is at that moment and saved only if nobody else saved in between; otherwise it is reapplied to the newer file (up to 8 tries with a short pause). If another writer keeps the lock the whole time, the command changes nothing and exits 3 (`busy`); try again.

Most commands work with the app closed. `switch on|off` and `paste` need the running app; `quit` is a no-op if it is not running. A running app notices the save within a moment, shows the new snippets and re-registers the macros. Nothing is sent over a network or a socket.

Read commands (`list`, `show`, `categories`, `category show`, `macros`) never create the file. On a Mac that has never run Snippet Bar they show the bundled examples; the first successful change saves the resulting document.

For tests, `SNIPPETBAR_DATA_DIRECTORY=/private/empty/test/folder` points one process at `<folder>/snippets.json` instead of your real file, as it does for the app.

## Commands

```text
snippet-bar [--json] <command> [arguments] [options]
```

Options can go before or after the arguments; an option's value is always the next word, even when it starts with a dash (`--arg -h`, `--body=--x`). Names with spaces need quotes. Everything after `--` is a name, in order, so a name that starts with a dash goes there: `snippet-bar add --body text -- Tools -n`.

| Command | What it does |
|---|---|
| `open` | Launches or reopens this copy of the app and shows its Dashboard. Works with both Dock and menu-bar icons hidden. Does not read or write snippets. `--json` acknowledges the launch request, not completion of window drawing. |
| `list [--category NAME]` | Every snippet (or one category's): category, name, action, shortcut. JSON includes each body. |
| `show CATEGORY NAME` | One snippet: action, command (execute only), shortcut and text. |
| `add CATEGORY NAME --body TEXT` | Adds a snippet; creates the category if needed. Text can also come from `--body-file PATH` or `--body-stdin`. Optional `--action copy\|paste\|execute` (default copy), `--executable /abs/path`, `--arg ARG` (repeat; each is one argument, exactly as given), `--no-args`, `--shortcut KEYS`. `--kind switch` adds a [switch](SWITCHES.md) instead: the text is its command (at most three). |
| `edit CATEGORY NAME [options]` | Changes a snippet: `--rename NAME`, `--move CATEGORY`, `--body`/`--body-file`/`--body-stdin`, `--action`, `--executable`, `--arg`/`--no-args`, `--shortcut KEYS` or `--clear-shortcut`, and `--kind text\|switch`. Anything you do not give is kept, including the shortcut and an execute snippet's arguments. `--kind` is the app editor's Kind picker: it turns a text snippet into a [switch](SWITCHES.md) (its text becomes the shell command) or a switch back into text, in the same single save as the other options, so a refused change saves nothing. A switch keeps its rules: at most three (`too_many_switches`), no command starting with `sudo` (`admin_switch`), and no row action or shortcut (`switch_has_action`): a snippet that has them is refused until you also give `--action copy` and `--clear-shortcut`, so nothing is dropped unasked. A running switch that is changed or converted is stopped, as in the app. |
| `remove CATEGORY NAME --yes` | Deletes a snippet. `--yes` is required. |
| `categories` | Categories with their snippet counts. |
| `category show NAME` | One category's snippets. |
| `category add NAME` | Adds an empty category. |
| `category rename NAME NEW_NAME` | Renames a category; its snippets and macros stay. |
| `category remove NAME --yes [--with-snippets]` | Deletes an empty category; `--with-snippets` also deletes what is in it. |
| `macros` | Assigned shortcuts. |
| `macro set CATEGORY NAME KEYS` | Gives a snippet a global shortcut. |
| `macro clear CATEGORY NAME` | Removes a snippet's shortcut. |
| `copy CATEGORY NAME [--stdout]` | Puts the snippet's text on the clipboard, as the app's Copy does. `--stdout` prints it instead, exactly, with no newline added. Paste snippets are copied. |
| `run CATEGORY NAME --yes` | Runs an Execute snippet: its absolute executable with its arguments, no shell, as you, and waits for it. Running a command grants control, so it needs `--yes` (check with the user first; `show` prints the command). It exits with the command's own status; with `--json` the command's output is discarded and `result.status` holds that status. |
| `switches`, `switch status [CATEGORY NAME]` | Each switch: `on` (its command is running now), `resumes` (saved as on: the app keeps it on, or turns it back on at its next launch) and its `supervisor` PID. |
| `paste CATEGORY NAME --target BUNDLE_ID --yes` | Types a Paste snippet (action `paste`) into the app with that bundle identifier, for example `--target com.apple.TextEdit`, through the running app and its Accessibility ([paste](#paste-and-quit-on-macos)). It never pastes into whatever is in front, so `--target` is required, and it grants control, so it needs `--yes` (check with the user first). |
| `switch on CATEGORY NAME --yes` | Turns a switch on in the running app, exactly as its toggle does ([switches](#switches-on-macos)). That starts its saved shell command with your account's permissions, which grants control, so it needs `--yes`: check with the user first (`switches` and `show` print the command). Without `--yes` it refuses (exit 2) and asks the app for nothing. |
| `switch off CATEGORY NAME` | Turns a switch off (stops its command). Needs no confirmation; `--yes` is accepted and ignored. |
| `quit --yes` | Quits this copy of the app, as the menu's Quit does: macros and switches stop until it runs again, and switches left on come back at the next launch ([quit](#paste-and-quit-on-macos)). |
| `settings [list]`, `settings get NAME` | The app's settings and their values ([settings](#settings)). |
| `settings set NAME VALUE`, `settings reset NAME` | Changes one, or puts it back to its default. A running app applies it by itself. |
| `cli status\|install\|remove` | The `~/.local/bin/snippet-bar` link: its state, the target, whether `~/.local/bin` is on this shell's `PATH`; link this copy; remove it (remembered). A file that is not Snippet Bar's is refused (`foreign_file`, exit 7) and left alone. |
| `doctor` | Checks the snippets file, the link and `PATH`, whether the app is running and whether it has Accessibility, and prints the exact fix for each problem ([doctor](#doctor)). Always exits 0; `result.healthy` is false when something needs fixing. |
| `version`, `--version` | The tool's version (the app's). |
| `help`, `--help`, `-h` | Usage. `<command> --help` works too. |

### Settings

| Name | Values (default first) | In the app |
|---|---|---|
| `theme` | `retro`, `standard` | Settings › Appearance › Theme |
| `accent` | `app`, `system` | Settings › Appearance › Accent colour (Standard only) |
| `crt-sweep` | `on`, `off` | Settings › Appearance › CRT refresh sweep (Retro only) |
| `menu-bar-icon-colour` | `on`, `off` | Settings › Appearance › Colour menu-bar icon (Retro only) |
| `show-in-dock` | `off`, `on` | Settings › Appearance › Show in Dock |
| `show-in-menu-bar` | `on`, `off` | Settings › Appearance › Show in menu bar |

`on`/`off` also accept `true`/`false`, `yes`/`no`, `1`/`0`. They are the app's own preferences (the same keys the app reads), so `settings get` shows what the app uses, and an unknown stored value reads as the default, as in the app. After a change the command tells a running Snippet Bar to reapply its settings. Both icons may be off; `snippet-bar open` still brings the window back. Linux has no app settings: there `settings` and `cli` explain that and change nothing (`no_app`, exit 7).

### Switches on macOS

Switches run inside the app: their commands live and stop with it ([switches](SWITCHES.md)). So `switch on|off` asks the running app. Turning one on starts its shell command as you, which grants control: `switch on` needs `--yes` (check with the user first) and, without it, refuses with "this grants control: check with the user first" before it posts anything, so the app is never asked. `switch off` only stops a command and needs no confirmation. With `--yes`, the command writes a small request file into the snippets folder, which the app already watches; the app takes it within a moment and turns the switch on or off as its toggle does, and the command then reports the switch's state from `running-switches.json`. A request names the switch only by the fingerprint of its category, name and exact command, so it can only turn on a switch saved in `snippets.json`, never carry a command of its own; the folder is owner-only and the app reads only small regular files owned by your account. If no app takes the request within 5 seconds, the command withdraws it and fails with `app_not_running` (exit 1), changing nothing: start the app with `snippet-bar open` and try again. `switch on` may report "starting" while the switch waits for its previous run to end. Requests older than 30 seconds are dropped. Switches that were left on come back when the app launches (the app's own behaviour, confirmed when you turned them on); no command starts them without `--yes`.

### Paste and quit on macOS

`paste CATEGORY NAME --target BUNDLE_ID --yes` types a Paste snippet into another app. The command runs as part of your terminal, which was not given Accessibility, so it asks the running Snippet Bar, the way `switch` does: a request file in the snippets folder names the snippet only by the fingerprint of its category, name and exact text, plus the target's bundle identifier, so it can never carry text of its own. The app takes it, brings the named app forward and runs the same guarded paste as the menu, panel and Dashboard: Accessibility must be on, macOS Secure Input must be off, the named app must really be in front, and it can be neither Snippet Bar nor tic-tools. It then writes a small result file that the command reads back. If any guard refuses, nothing is pasted and the command prints the app's own reason and exits 7 (`paste_refused`). Without the app running it withdraws its request and fails with `app_not_running` (exit 1); if the app took the request but never answered, it says so (`no_result`, exit 1) and does not claim a paste. It never pastes into whatever is in front (`--target` is required), only a snippet whose action is `paste`, and not without `--yes`: pasting types into another app as you, which grants control. Granting Accessibility itself stays with you; `doctor` names the exact place.

`quit --yes` asks this copy of Snippet Bar to quit, as the menu's Quit does, and waits up to 5 seconds for it to end. Its macros and switches stop until it runs again; switches left on come back at the next launch. If it is not running it says so and exits 0; if it is still running afterwards (it may be asking about something) it fails with `still_running` (exit 1). On Linux there is no app: `quit` refuses with `no_app`, and `paste` explains that pasting is macOS-only.

### Doctor

`snippet-bar doctor` prints one line per check, `[ok]`, `[problem]` or `[unknown]`, with a `Fix:` line for each problem. Checks: `snippets` (the file loads; its path), `cli-link` and `path` (macOS), `app` (Snippet Bar is running: macros, switches and Paste need it) and `accessibility` (macOS), or `clipboard` (Linux). The command runs as part of your terminal, so it cannot ask macOS whether *Snippet Bar* has Accessibility; the app records that at launch, whenever it becomes active and whenever it pastes, and `doctor` reports what the app last saw (`unknown` before the app ever ran). Granting it is yours alone: **System Settings › Privacy & Security › Accessibility**, turn on Snippet Bar (add it with **+** if it is not listed), then quit and reopen Snippet Bar.

### What only you do

Every action in the app has a command, except granting a macOS permission (a test, `CLIParityTests`, checks that each one exists, and that nothing else is excluded: the exception is a fixed list, not a free-text reason):

| In the app | Command |
|---|---|
| See snippets, categories and shortcuts | `list`, `show`, `categories`, `category show` |
| Add a snippet or a switch | `add` |
| Edit a snippet: rename, move, text, kind (text or switch), action, command, shortcut | `edit` |
| Delete a snippet | `remove` |
| Add, rename or delete a category | `category add`, `category rename`, `category remove` |
| Copy a snippet | `copy` |
| Execute a snippet (after confirming) | `run --yes` |
| Paste a snippet into another app | `paste --target BUNDLE_ID --yes` |
| Turn a switch on (after confirming) or off, see its state | `switch on --yes`, `switch off`, `switches` |
| Settings › Macros: assign, clear and list shortcuts | `macro set`, `macro clear`, `macros` |
| Settings › Appearance: theme, accent colour, CRT sweep, colour icon, Dock, menu bar | `settings` |
| Settings › Agents: where the command is; link or remove it | `cli status`, `cli install`, `cli remove` |
| Settings › About: where the snippets file is | `doctor` |
| Show the Dashboard | `open` |
| Quit Snippet Bar | `quit --yes` |

Not commands, on purpose, because macOS reserves them for a person:

- **Granting Accessibility** (System Settings › Privacy & Security › Accessibility, turn on Snippet Bar, add it with **+** if it is not listed), and the first open of an app that is not notarized (Privacy & Security › Open Anyway). `doctor` reports Accessibility and names the exact place; using an Accessibility that you already granted (Paste) is a command.

### Shortcut keys

`KEYS` is modifiers and one key joined by `+`: `ctrl+opt+1`, `cmd+shift+k`, `ctrl+opt+space`, `f5`. Modifiers: `ctrl` (`control`), `opt` (`option`, `alt`), `shift`, `cmd` (`command`); the symbols `⌃⌥⇧⌘K` work too. Keys: `a`–`z`, `0`–`9`, `f1`–`f20`, `space`, `return`, `tab`, `escape`, `delete`, `fwddelete`, `home`, `end`, `pageup`, `pagedown`, `left`, `right`, `up`, `down`, `keypad0`–`keypad9`, and the punctuation keys `` - = [ ] ; ' , . / \ ` `` (also `minus`, `equal`, `comma`, `period`, `slash`, `backslash`, `semicolon`, `quote`, `grave`, `leftbracket`, `rightbracket`). Letters and punctuation name key positions on a US keyboard; the app shows what your layout prints on that key.

The same rules as recording a shortcut in the app:

- It needs ⌘, ⌥ or ⌃ (function keys may stand alone): a plain key would stop you typing it.
- Standard macOS shortcuts such as `cmd+c`, `cmd+v`, `cmd+q`, `cmd+tab` and `cmd+space` are refused.
- A shortcut belongs to one snippet at a time; give it to another only after clearing it.

The file stores the canonical form (`shift+cmd+f5`). If another app or macOS already owns a combination, the app shows that under **Settings › Macros** once it tries to register it.

## Output and JSON

Human output goes to stdout; a failure is one line on stderr starting `snippet-bar:`.

With `--json` (anywhere on the line) the tool prints exactly one JSON object on stdout and nothing on stderr:

```json
{"command":"macro set","ok":true,"result":{"snippet":{"action":"copy","body":"Hello!","category":"Everyday","name":"Greeting","shortcut":"ctrl+opt+1","shortcutLabel":"⌃⌥1"}},"schema":"snippet-bar-cli/1"}
```

```json
{"command":"macro set","error":{"code":"duplicate_shortcut","exit":7,"message":"⌃⌥1 is already the shortcut of “Greeting” in Everyday. Clear it there first, or pick another."},"ok":false,"schema":"snippet-bar-cli/1"}
```

A snippet object has `category`, `name`, `body`, `action` (`copy`, `paste` or `execute`), `shortcut` (canonical text or `null`) and `shortcutLabel` (`⌃⌥1` or `null`); an execute snippet adds `executable` and `arguments`, and a switch adds `"kind": "switch"` (its `body` is the command). Success has `result`, failure has `error {code, message, exit}`, never both. New fields may be added; ignore ones you do not know.

| Exit | Meaning | `error.code` |
|---:|---|---|
| 0 | Done. | |
| 1 | Failed: the file could not be safely read or saved (unchanged), or a `--body-file` could not be read. | `failed` |
| 2 | Usage error; nothing changed. | `usage` |
| 3 | Another writer kept the lock or kept saving; nothing changed. Try again. | `busy` |
| 6 | No such snippet or category. | `not_found` |
| 7 | Refused: duplicate name, category or shortcut, unusable shortcut, empty field, non-absolute executable, non-empty category, someone else's file at the link path, a switch that cannot take a row action or shortcut, a paste the app's guards refused, settings, `cli` or `quit` on Linux. | `duplicate_snippet`, `duplicate_category`, `duplicate_shortcut`, `unusable_shortcut`, `category_not_empty`, `invalid`, `refused`, `foreign_file`, `switch_has_action`, `paste_refused`, `no_app` |

Exit 1 also covers `app_not_running` (`switch` or `paste` with no running app), `no_result` (`paste` taken but never answered), `still_running` (`quit` did not end the app) and `no_helper` (`cli install` from a build without the app bundle). `run` exits with the command's own status.

## Visibility and reopening

**Settings › Appearance** has independent **Show in menu bar** and **Show in Dock** switches. Both may be off; macros keep working. Launch from Finder or Spotlight, or run `snippet-bar open`, to bring the Dashboard back. The window supports one-click snippet actions, explicit Copy/Paste buttons, and add/edit/delete. Paste targets the app that was frontmost before the window was activated, with the same Accessibility and focus guards as the panel. Execute always asks for confirmation. The square gear enters Settings; the lit green gear returns to the Dashboard.

`open` requires the bundled helper (a standalone Swift build has no registered app bundle). It opens the bundle containing that helper, never another copy looked up by app name.

## Examples

```sh
snippet-bar add Work "Sign-off" --body $'Thanks,\nAlex' --shortcut ctrl+opt+s
snippet-bar add Tools "List files" --body "ls -la" --action execute --executable /bin/ls --arg -la
pbpaste | snippet-bar add Notes "From clipboard" --body-stdin
snippet-bar edit Work "Sign-off" --rename Signature --move Mail
snippet-bar macro set Mail Signature cmd+opt+s
snippet-bar --json macros
snippet-bar category rename Mail Email
snippet-bar copy Everyday Greeting
# Open an editable TextEdit document and grant Snippet Bar Accessibility.
snippet-bar edit Email Signature --action paste
snippet-bar paste Email Signature --target com.apple.TextEdit --yes
snippet-bar remove Email Signature --yes
snippet-bar switch on Mac "Keep Mac Awake" --yes
snippet-bar switch off Mac "Keep Mac Awake"
snippet-bar settings set theme standard
snippet-bar doctor
```

## Safety

- Running something grants control, so `run` needs `--yes`: check with the user first (`show` prints the exact program and arguments). In the app an Execute snippet still asks for confirmation every time. `switch on` starts a shell command, and `paste` types into another app, so both grant control too and need `--yes` (check with the user first); without it they refuse and nothing happens. `switch on` starts only a switch already saved in `snippets.json`, through the running app, and `paste` pastes only a Paste snippet saved in it into the app you name, through the running app's Accessibility and focus guards. `quit` stops the app's macros and switches, so it needs `--yes` as well.
- No shell is involved in storing commands: `--executable` must be an absolute path and each `--arg` is stored as one argument.
- It uses the same safety checks as the app for `snippets.json`: it refuses symlinks, files owned by someone else, folders others can write to, oversized files. A malformed file is never replaced.
- External editors do not take the advisory lock; quit Snippet Bar before editing the file by hand.

## Linux

Snippet Bar has no app, window, menu bar or pairing on Linux: there it is only this command, built from the same source and reading the same `snippets.json` format. The snippet, category and macro commands use the same format. `open` is not available on Linux, and `paste`, `quit`, `settings` and `cli` report that they need the macOS app. `switch` runs the switch itself instead of asking an app. You install it yourself (below); there is no link to manage.

### Build and install

You need a Swift 6 toolchain (swift.org) on aarch64 or x86_64 Linux. In a checkout:

```sh
swift build -c release --static-swift-stdlib
install -D -m 755 .build/release/snippet-bar ~/.local/bin/snippet-bar
```

`--static-swift-stdlib` links the Swift standard library into the binary, so the Swift toolchain is not needed at run time. Normal system libraries are still required. Make sure `~/.local/bin` is on your `PATH`. To test without touching your snippets, set `SNIPPETBAR_DATA_DIRECTORY` as above. `swift build && swift test` runs the Linux tests; the switch tests start the built `snippet-bar`, so build first.

### Where the snippets are

`$SNIPPETBAR_DATA_DIRECTORY/snippets.json` if set, else `$XDG_DATA_HOME/snippet-bar/snippets.json` (an absolute `XDG_DATA_HOME` only), else `~/.local/share/snippet-bar/snippets.json`. A new file starts empty (the Mac's examples are Mac-specific). The file, lock, safety checks and `running-switches.json` are the ones described above and in [switches](SWITCHES.md), so the file can be copied to or from a Mac.

### Linux differences

| Command | What it does |
|---|---|
| `copy CATEGORY NAME [--stdout]` | Puts the snippet's text on the clipboard with the first of `wl-copy` (Wayland, needs `WAYLAND_DISPLAY`), `xclip -selection clipboard` or `xsel -b` (X11, need `DISPLAY`) that is installed. With none (a headless box, an SSH session) it fails with `no_clipboard` (exit 1); `--stdout` prints the text instead, exactly, without an added newline. Install one with `sudo apt install wl-clipboard` (or `xclip`, `xsel`). Paste snippets are copied too. |
| `run CATEGORY NAME --yes` | As on macOS. |
| `switches`, `switch status [CATEGORY NAME]` | Each switch: `on` (running now), `resumes` (left on, so `resume` starts it if it is not running) and its `supervisor` PID. |
| `switch on CATEGORY NAME --yes` | Starts the switch's command and returns; it keeps running. On twice starts nothing twice. Starting a command grants control, so it needs `--yes` (check with the user first); without it the command refuses with "this grants control: check with the user first" and starts nothing. |
| `switch off CATEGORY NAME` | Stops it and returns once it has stopped (about a second). Needs no confirmation. |
| `resume --yes` | Turns back on every switch that was left on and is not running, for example after a logout or reboot. Running switches are left alone, so it is safe to run more than once. It starts the saved commands, so it needs `--yes` like `switch on`; without it nothing is started. (Linux only: on macOS the app does this at launch.) |
| `doctor` | Checks the snippets file and whether a clipboard tool is installed. |

Add a switch with `snippet-bar add Linux "Keep awake" --kind switch --body "systemd-inhibit --what=idle sleep infinity"` (`--kind switch` works on macOS too). A switch's snippet object has `"kind": "switch"`; a switch row is `{"category","name","command","on","resumes","supervisor"}`.

Pasting into another app needs the macOS app and its Accessibility, so it is macOS-only: `paste` explains that, and Paste snippets are copied. There is no app to `quit` either.

### Switches on Linux

`switch on` starts a small supervisor (a copy of `snippet-bar` in its own session). It starts a guardian (another copy, in its own process group) that runs `/bin/sh -c COMMAND` in its own process group, with input and output on `/dev/null`, and adopts every process the command leaves behind. The supervisor and the guardian sleep without a timer until the command exits or they are told to stop. Stopping is the macOS contract: SIGTERM to the whole group, one second, SIGKILL to the whole group. `switch off`, a logout or `systemctl --user stop` stop it; editing, renaming, moving or removing a running switch with the command stops it too. A switch whose command exits by itself is off; one stopped any other way (logout, reboot, a killed supervisor) stays remembered and comes back with `resume`. The whole group dies with its supervisor even if the supervisor is killed outright (SIGKILL), background processes included: the guardian sees its control pipe close and ends the group. A switch is never started while the supervisor or guardian of its previous run is still ending: `on` and `resume` wait for them (up to 10 s, then they report that it is still stopping), including after an `off` that timed out. If `resume` cannot save which switches are on, it stops what it just started and leaves the saved state as it was. `snippet-bar` signals a process only after `/proc` shows it is its own supervisor or guardian for that exact switch and folder, through a pidfd (Linux 5.3 or later). Commands are not sandboxed.

To bring switches back at login, run `snippet-bar resume --yes` from a systemd user unit (nothing is installed for you). Writing the unit is your standing confirmation that those saved commands may start at login; without `--yes` `resume` starts nothing:

```ini
# ~/.config/systemd/user/snippet-bar-resume.service
[Unit]
Description=Turn Snippet Bar switches back on

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=%h/.local/bin/snippet-bar resume --yes

[Install]
WantedBy=default.target
```

then `systemctl --user enable --now snippet-bar-resume.service`. `RemainAfterExit=yes` matters: the supervisors run inside this unit, and stopping it (at logout) stops them, remembered for the next login. Or add `~/.local/bin/snippet-bar resume --yes >/dev/null 2>&1` to a login script such as `~/.profile`.

### Shortcuts on Linux

Snippet Bar does not take global shortcuts on Linux; `macro set` still stores them for the Mac app. Bind a desktop shortcut to the command instead (use the full path):

- GNOME: Settings › Keyboard › View and Customize Shortcuts › Custom Shortcuts › +, command `snippet-bar copy CATEGORY NAME` (use the names of a snippet you added), written with the full path to `snippet-bar` (`command -v snippet-bar` prints it; shortcut commands do not expand `~`).
- KDE Plasma: System Settings › Keyboard › Shortcuts › Add New › Command or Script, command `snippet-bar run Tools "List files" --yes`, again with the full path.
- sway: `bindsym $mod+Shift+g exec ~/.local/bin/snippet-bar copy CATEGORY NAME` (replace the names with a snippet you added) in `~/.config/sway/config`.

Agents call the command directly, with `--json`.
