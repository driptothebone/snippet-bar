<div align="center">
  <img src="docs/images/snippet-bar-header.png" width="500" alt="Snippet Bar" />
  <p><strong>Keep useful text snippets one click away in your Mac's menu bar.</strong></p>
  <a href="https://github.com/driptothebone/snippet-bar/releases/latest">Download for macOS</a> · <a href="docs/CLI.md">Command line</a> · <a href="LICENSE">License</a>
  <p><sub>Part of the <strong>tic-tools</strong> suite: Visualizer · Voice Hub · Snippet Bar · Services Hub</sub></p>
</div>

A lightweight native macOS menu-bar app for keeping useful text snippets one click away. Snippet Bar works on its own; it is one of four small apps that share the same look.

Current version: **1.3.16**.

## Install

1. Download `Snippet-Bar-1.3.16.dmg` from [GitHub Releases](https://github.com/driptothebone/snippet-bar/releases/latest).
2. Open the disk image, drag **Snippet Bar.app** to **Applications**, then eject the disk image.
3. Open **Snippet Bar** from Applications. The release is Developer ID signed and notarized by Apple. If macOS shows its usual first-open confirmation, click **Open**. If macOS blocks it instead, [verify the checksum before proceeding](RELEASE.md#first-run--gatekeeper).
4. Click the Snippet Bar icon in the menu bar. Try **Everyday → Greeting** to copy a starter snippet, or choose **Dashboard → Add Snippet** to create your own. Copy does not need extra permission. To use Paste, enable **Snippet Bar** in **System Settings → Privacy & Security → Accessibility**.

### Two looks, the same snippets

**Retro CRT is the default.** Prefer native macOS controls? Choose **Standard** in Settings — one switch away.

| Retro CRT — default | Standard — opt-in |
|---|---|
| <img src="docs/images/snippet-bar-retro-manager.png" width="420" alt="Snippet Bar dashboard in the Retro CRT theme" /> | <img src="docs/images/snippet-bar-standard-manager.png" width="420" alt="Snippet Bar dashboard in the Standard theme" /> |

<p align="center"><img src="docs/images/snippet-bar-retro-menu.png" width="320" alt="The Snippet Bar menu-bar panel in Retro CRT" /></p>

Screenshots use sample snippets, not real data.

**Languages:** the interface follows the primary macOS preferred language (including a per-app language choice): French when it is French, English otherwise. Relaunch after changing the system language. Snippet names, categories, bodies and commands are your data and are never translated; starter examples and the default new category remain English. The command-line tool and its errors stay English.

Use snippets and manage their row actions from **Dashboard**. A text row click runs its action; explicit Copy and Paste buttons are also available. Switch rows have their own toggle. Add/edit/delete stay in the same window. Copy is the safe default. Paste requires Accessibility permission and checks the focused target; it temporarily replaces ordinary clipboard contents and attempts restoration after 500 ms without overwriting a newer copy. Protected or oversized clipboard contents are refused. Execute uses structured executable/arguments and requires confirmation every time. There is no implicit shell interpolation, but explicitly selecting a shell, interpreter or `osascript` runs code with your account's permissions: only execute trusted snippets.

**Switch snippets** run your own long-running command until you turn them off. Choose **Kind → Switch** in the editor, then enter a **Command**. Up to three switches appear in the menu, the Retro panel's **Switches** card and the Dashboard, with shared runtime state. The panel and Dashboard detail show **Off** / **On since HH:MM** beneath each name; selecting a switch only opens its detail, while its toggle runs or stops the command. A switch you leave on comes back on by itself after a quit, crash, restart or update, until you turn it off; one-shot Copy, Paste and Execute actions never re-run. A command that exits turns its switch off with its exit status, and it stays off. Editing or deleting a running switch stops it first.

The starter **Keep Mac Awake** switch runs `caffeinate` (prevents idle sleep, not lid-closed sleep). To also keep the display awake, edit its command to `caffeinate -d -i`. Switches use `/bin/zsh -c` with your account's permissions, without a login shell or administrator prompts. They are not sandboxed: only use trusted commands. Commands starting with `sudo` after trimming are refused; store those as normal text snippets instead. Output is discarded. Off, quit and app crashes stop the foreground command's process group with SIGTERM, then SIGKILL after a one-second grace; quit and crashes keep the switch on for the next launch. Use foreground commands: deliberately daemonized children that detach from that group are not managed. See [switch format and lifetime](docs/SWITCHES.md).

Give any text snippet a global shortcut and it becomes a **macro**: press the keys in any app and the snippet does its own action (copy, paste or execute, which still asks first). There is no limit on how many.

**Command line, on by default.** Everything you can do in the app is also a [`snippet-bar` command](docs/CLI.md): snippets (including their kind, text or switch), categories, copy, run (`--yes`), paste into an app you name (`--yes`), switches (turning one on needs `--yes`), macros, settings (theme included), quit (`--yes`) and `doctor`. At launch Snippet Bar links its bundled tool (`Snippet Bar.app/Contents/Helpers/snippet-bar`) as `~/.local/bin/snippet-bar` by itself, only where that path is free or already its own link, never over someone else's file. **Settings › Agents** shows the link and whether `~/.local/bin` is on your terminal's `PATH`, with **Remove** (remembered: it stays removed) and **Reinstall**; `snippet-bar cli status|install|remove` does the same. Only granting Accessibility stays with you, and `snippet-bar doctor` says where. The same command also builds on Linux (below).

For a separately built local dashboard, see [the app-owned stdio bridge contract](docs/DASHBOARD-INTEGRATION.md). It is a bounded local process protocol, not a listener or private-file integration.

## Use

**How it works:** organise snippets into categories, then click one to **Copy**,
**Paste into the focused app**, or **Execute** with confirmation every time.
Assign a global shortcut in its editor to make it a **macro** with the same action.
Switch snippets have a separate on/off toggle for a trusted foreground command.

1. Open **Snippet Bar.app**, then click its menu-bar item. Click a Copy snippet to replace the clipboard with its body.
2. Choose **Dashboard** → **Add Snippet** (or ⌘N) to add a category, name and body. Click a row to run its action; use Edit to edit or move/rename it, or Delete to remove it; deletion asks for confirmation.
3. Choose a row action in the editor: **Copy**, **Paste into focused app**, or **Execute (confirm every time)**. Execute arguments are a JSON string array such as `["--flag", "two words"]`; use `[]` for no arguments. Empty strings and embedded newlines remain distinct arguments.
4. Optional: click **Record Shortcut** in the editor and press the keys (with ⌘, ⌥ or ⌃; function keys may stand alone; Esc cancels) to make the snippet a macro. A plain typing key or a standard macOS shortcut such as ⌘C is refused, and a shortcut belongs to one snippet at a time. **Settings › Macros** lists every shortcut, whether it is working, and lets you clear one. If another app or macOS already owns a combination, it says so there and under the snippet.

Paste requires **System Settings → Privacy & Security → Accessibility → Snippet Bar**. Copy and snippet management do not. Paste refuses missing/changed targets, Snippet Bar itself, the dashboard and active macOS Secure Input. It cannot guarantee delivery to every custom or password field: focus an ordinary editable field first. The menu's **Quit Snippet Bar** (⌘Q) performs pending clipboard cleanup on orderly exit.

Macros work while Snippet Bar is running, in the background too, and need no extra permission (Carbon hot keys); a Paste macro still needs Accessibility and types into the app in front. This version has no built-in search box, text-expansion trigger, launch-at-login switch, sync, or import/export dialog. The Dashboard is the snippet manager; its gear opens Settings, whose pages are **Appearance**, **Macros**, **Agents** (the command-line tool and a line to paste to your agent) and **About**, in that order. The version is at the bottom-left of Settings. Only one copy runs at a time; opening another brings up the running copy. ⌘N, ⌘Q, Return and Escape are ordinary app/menu/editor shortcuts, not global shortcuts.

## Appearance

Snippet Bar uses the shared tic-tools look. **Retro CRT** (dark glass, grid, scanlines, pixel headings, in Snippet Bar's green) is the default; **Standard** is the plain macOS look. Choose **Dashboard → gear → Appearance** (the lit dashboard gear returns to Dashboard). The controls appear in this order:

- **Theme**: Retro CRT (default) or Standard.
- **Accent colour** (Standard only): App colour (default, Snippet Bar's green) or System accent.
- **CRT refresh sweep** (Retro only): a slow scan band drifting down the window. On by default; always off while macOS Reduce Motion is on.
- **Colour menu-bar icon** (Retro only, as in Voice Hub): on by default, the pixel clipboard in Snippet Bar's green; turn it off for one colour that matches the menu bar. The icon changes at once. In Standard the row is disabled: the menu bar always shows `</>`.
- **Show in Dock** (off by default).
- **Show in menu bar** (on by default).

The Dock and menu-bar switches are independent and both may be off. Opening Snippet Bar from Finder or Spotlight, or running `snippet-bar open`, brings back the Dashboard.

In Retro the menu-bar icon is the pixel clipboard from the app icon and its dropdown is a CRT panel that starts with the suite's header (the SNIPPET-BAR wordmark and a wide rectangular Settings gear that opens the dashboard on Settings, like ⌘,), then each category's snippets, one click to run. The footer has small grey **Dashboard** (bottom-left) and **Quit** links; ↑ ↓ Return Esc and ⌘Q work. Like a native menu it closes when you click anywhere else, including another app's menu-bar item, and when another tic-tools app opens its panel. The window's title bar is transparent and dark over the CRT floor, as in Visualizer. Standard keeps the `</>` icon, the native menu and the system title bar. Alerts and confirmation dialogs are drawn by macOS in both themes.

## Requirements

- macOS 14 or later
- Apple Silicon or Intel Mac
- For source builds: Xcode with a Swift 6 toolchain and the macOS SDK, plus Python 3 for the build manager

## Data compatibility

Snippet Bar preserves its established data location:

```text
~/Library/Application Support/SnippetBar/snippets.json
```

The document remains a JSON object of categories containing named snippet bodies. Switches store `{"body": "caffeinate", "kind": "switch"}`; a boolean migration record is separate from categories (see [format](docs/SWITCHES.md)). Switch files and migration metadata require 1.3.6 or later; older versions refuse them without changing them. Unknown kinds produce a load error, not execution. Missing kind remains ordinary Copy/Paste text. A snippet with a macro stores its shortcut in an optional `shortcut` field (for example `{"body": "Hello!", "action": "copy", "shortcut": "ctrl+opt+1"}`); snippets without one are written exactly as before, so files without macros stay readable by older versions. A file with macros needs 1.3.1 or later: an older version refuses it with a load error and leaves it untouched. Existing files are used in place; malformed files are never overwritten with defaults. Reads reject symlinks, non-regular files, foreign-owned files, and oversized documents. Writes are atomic and owner-only (`0600`). App and bridge saves use a nonblocking directory lock and compare against the document they loaded; stale edits fail rather than discarding another writer's snippets. The `snippet-bar` command uses the same lock and check, and the running app reloads the file shortly after another process saves it (and right after a refused save), so make a refused edit again on the reloaded snippets. External editors do not participate in this advisory lock.

For a manual backup/export, quit Snippet Bar and copy this file to an owner-only backup location. To restore compatible JSON, keep a backup first, replace the file while the app is closed, then reopen. There is no automatic repair or backup rotation: on a parse failure the original file is retained untouched and the app shows a load error instead of seeding defaults. Copy the damaged original before repairing it or restoring a known-good backup. The app never executes a command merely by loading a document.

The app has no network client, listener, analytics or snippet-content logging. Explicit Execute actions and switch commands are not sandboxed: a chosen command can access files, network or other resources with your account's authority.

New installs receive a greeting, sign-off, `pwd`, read-only Git commands and one **Keep Mac Awake** (`caffeinate`) switch, all editable or deletable. Existing files never receive the text examples. On the first upgrade with switches, a file with no switches receives just Keep Mac Awake; a saved migration flag ensures deleting it later sticks. Nothing starts automatically on a first launch; later, only switches you left on start again.

## Build and test

```bash
swift build
swift test
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s scripts/tests -v
python3 scripts/bounded_build.py run
```

The shared look is a vendored copy of the tic-tools theme kit (`Sources/TicToolsTheme`, version 1.2.9), with localization-only extensions for this app. Those extensions include the shared Appearance labels and accessibility strings; visual tokens are unchanged.

Tests use XCTest. A plain `swift test` can end with a separate Swift Testing runner reporting **0 tests in 0 suites** after a successful, nonempty XCTest summary; that is not missing test discovery. Read the `SnippetBarTests.xctest` summary, or use `swift test --disable-swift-testing` for an XCTest-only log. Do not use the empty secondary runner as the test count.

The package has two products: the app (`SnippetBar`) and the command-line launcher (`snippet-bar`), which the build places in `Contents/Helpers`. The managed build produces a universal `arm64` + `x86_64`, ad-hoc-signed `SnippetBar.app` in `.bounded-output`, reusing verified unchanged artifacts and incremental caches in `.bounded-cache`. It explicitly selects `--source-build`, so ordinary source builds need no private distribution-policy file. It never installs, launches, packages a DMG, or publishes, and success is **not distribution approval**. The build manager checks disk headroom; see [build and artifact storage](docs/BUILD-STORAGE.md). The low-level `scripts/build-app.sh --source-build` accepts explicit `SNIPPETBAR_BUILD_DIR` / `SNIPPETBAR_OUTPUT_DIR` for isolated verification and refuses an existing app output. With no argument (or `--release-build`), it retains the strict private-policy app scan; unknown or conflicting arguments are rejected. [Packaging/release verification](RELEASE.md) and [source-publication verification](docs/PUBLIC-EXPORT.md) remain separate strict gates requiring the owner's readable, nonempty external policy.

See [RELEASE.md](RELEASE.md) for first-open troubleshooting, isolated testing and packaging.

## Linux (command line only)

On Linux Snippet Bar is just the `snippet-bar` command: no app, window, menu bar or pairing. It uses the same `snippets.json` format, in `$XDG_DATA_HOME/snippet-bar` (else `~/.local/share/snippet-bar`; `SNIPPETBAR_DATA_DIRECTORY` overrides), and adds what the app would do: `copy` (with `wl-copy`, `xclip` or `xsel`, or `--stdout`), `run` for Execute snippets, and switches (`switch on --yes`, `switch off`, `switch status`, `resume --yes` at login; starting a command grants control). Pasting into other apps and global shortcuts are macOS-only; bind a desktop shortcut to `snippet-bar copy …` instead.

```sh
swift build -c release --static-swift-stdlib
install -D -m 755 .build/release/snippet-bar ~/.local/bin/snippet-bar
```

Details, the systemd unit for `resume` and shortcut examples: [docs/CLI.md › Linux](docs/CLI.md#linux).

## Artwork

`icon.icns` is the Snippet Bar member of the tic-tools CRT icon suite: the shared CRT TV housing with Snippet Bar's pixel clipboard on the glass, with simplified 16 and 32 px variants. It is packed byte for byte from the theme kit's rendered iconset and contains no font, SF Symbol, copied logo, or third-party visual asset. The Retro headings and wordmark use Press Start 2P (SIL Open Font License 1.1, `Sources/TicToolsTheme/Resources/PressStart2P-OFL.txt`), bundled in the app.

## License

MIT © 2026 driptothebone — see [LICENSE](LICENSE). See also the [privacy notice](PRIVACY.md) and [third-party notices](THIRD-PARTY-NOTICES.md).
