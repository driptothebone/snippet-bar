import Foundation
import Glibc

/// What only the Linux command line does. Linux has no Snippet Bar app, so
/// the command itself copies, runs and switches snippets when asked to
/// (docs/CLI.md, "Linux"). Tests replace these effects.
struct LinuxCommands {
    var environment = ProcessInfo.processInfo.environment
    var clipboardTool: ([String: String]) -> LinuxClipboard.Tool? = { LinuxClipboard.tool(environment: $0) }
    var writeClipboard: (String, LinuxClipboard.Tool, [String: String]) throws -> Void = LinuxClipboard.write
    /// Runs an Execute snippet and returns its exit status (128 + N after signal N).
    var execute: (_ executable: String, _ arguments: [String], _ quiet: Bool) throws -> Int32 = SnippetCLI.runProcess
    var switches: () throws -> LinuxSwitches = { throw CLIError.failed("Switches are unavailable.") }

    /// A new Linux snippets file starts empty. (The Mac's bundled examples
    /// are Mac-specific; the flag keeps the Mac app from adding its
    /// Keep Mac Awake switch if the file is ever used there.)
    static let starterDocument = Data(#"{"$snippetBar": {"switchMigration": true}}"#.utf8)
}

/// The repository storage, plus: after every saved change, a running switch
/// that was edited, renamed, moved or removed is stopped, as the app does.
struct LinuxCLIStorage: SnippetCLIStorage {
    let repository: () throws -> RepositoryCLIStorage
    let switches: () throws -> LinuxSwitches

    func read() throws -> SnippetDocument { try repository().read() }

    func mutate(_ change: (inout SnippetDocument) throws -> Void) throws -> SnippetDocument {
        let document = try repository().mutate(change)
        try? switches().reconcile(with: document)
        return document
    }
}

extension SnippetCLI {
    // MARK: switches

    func linuxSwitch(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        let sub = try parser.positional("on|off|status")
        switch sub {
        case "status": return try linuxSwitchStatus(&parser, json: json, command: "switch status")
        case "on", "off":
            // Turning one on runs its shell command (#21): it needs --yes and
            // nothing is started without it. Off only stops what was started.
            let confirmed = parser.flag("--yes") || parser.flag("-y")
            let category = try parser.positional("CATEGORY")
            let name = try parser.positional("NAME")
            try parser.finish()
            let snippet = try find(category, name, in: storage.read())
            guard snippet.kind == .switch else { throw CLIError.refused("“\(name)” is not a switch.") }
            if sub == "on" { try requireStartConfirmation(confirmed, command: "switch on", snippet: snippet) }
            let switches = try linux.switches()
            let row = sub == "on"
                ? try switches.turnOn(category: category, name: name, command: snippet.body)
                : try switches.turnOff(category: category, name: name, command: snippet.body)
            return success(json: json, command: "switch \(sub)", result: ["switch": Self.object(row)],
                           human: "“\(name)” is \(row.on ? "on" : "off").")
        default:
            throw CLIError.usage("Unknown switch command “\(sub)”. Use on, off or status.")
        }
    }

    func linuxSwitchStatus(_ parser: inout ArgumentParser, json: Bool, command: String) throws -> Output {
        let category = parser.nextPositional()
        let name = category == nil ? nil : try parser.positional("NAME")
        try parser.finish()
        let document = try storage.read()
        var rows = try linux.switches().status(in: document)
        if let category, let name {
            let snippet = try find(category, name, in: document)
            guard snippet.kind == .switch else { throw CLIError.refused("“\(name)” is not a switch.") }
            rows = rows.filter { $0.category == category && $0.name == name }
            return success(json: json, command: command, result: ["switch": rows.first.map(Self.object) ?? NSNull()],
                           human: rows.map(Self.line).joined(separator: "\n"))
        }
        return success(json: json, command: command, result: ["switches": rows.map(Self.object), "count": rows.count],
                       human: rows.isEmpty ? "No switches. Add one with: snippet-bar add CATEGORY NAME --kind switch --body COMMAND"
                           : rows.map(Self.line).joined(separator: "\n"))
    }

    func linuxResume(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        // Starts every saved switch that is off: the same grant of control as
        // `switch on`, so the same --yes, and nothing is started without it (#21).
        let confirmed = parser.flag("--yes") || parser.flag("-y")
        try parser.finish()
        guard confirmed else {
            throw CLIError.usage("resume starts the shell commands of the switches that were left on (see them with snippet-bar switches) with your account's permissions: \(Self.grantsControl). Add --yes to confirm. Nothing was started.")
        }
        let document = try storage.read()
        let switches = try linux.switches()
        let outcome = try switches.resume(in: document)
        guard outcome.failed.isEmpty else {
            throw CLIError.failed("Could not start " + outcome.failed.map { "“\($0.name)” (\($0.category))" }.joined(separator: ", ")
                                  + "; it is off now.")
        }
        let rows = try switches.status(in: document)
        let human = outcome.started.isEmpty ? "Nothing to resume."
            : "Turned back on: " + outcome.started.map { "“\($0.name)” (\($0.category))" }.joined(separator: ", ") + "."
        return success(json: json, command: "resume",
                       result: ["started": outcome.started.map(Self.object), "switches": rows.map(Self.object)], human: human)
    }

    static func object(_ row: LinuxSwitches.Row) -> [String: Any] {
        ["category": row.category, "name": row.name, "command": row.command, "on": row.on, "resumes": row.resumes,
         "supervisor": row.supervisor.map { Int($0) } ?? NSNull()]
    }

    static func line(_ row: LinuxSwitches.Row) -> String {
        let state = row.on ? "on" : row.resumes ? "off (snippet-bar resume turns it back on)" : "off"
        return "\(row.name) (\(row.category)): \(state)"
    }
}

// MARK: - Help

extension SnippetCLI {
    static let linuxUsage = """
    snippet-bar: Snippet Bar's snippets, categories, switches and macros on Linux.

    Usage: snippet-bar [--json] <command> [arguments] [options]

    Snippets
      list [--category NAME]             List snippets.
      show CATEGORY NAME                 Show one snippet, with its text.
      add CATEGORY NAME --body TEXT      Add a snippet (or --body-file PATH, --body-stdin).
          [--action copy|paste|execute] [--executable /abs/path] [--arg ARG]... [--shortcut KEYS]
          [--kind switch]                (a switch: the text is its shell command)
      edit CATEGORY NAME [options]       Change a snippet: --rename NAME, --move CATEGORY, --kind text|switch,
          --body/--body-file/--body-stdin, --action, --executable, --arg/--no-args,
          --shortcut KEYS, --clear-shortcut. Anything not given is kept.
      remove CATEGORY NAME --yes         Delete a snippet.
      copy CATEGORY NAME [--stdout]      Put its text on the clipboard (wl-copy, xclip or xsel),
                                         or print it with --stdout.
      run CATEGORY NAME --yes            Run an Execute snippet and wait for it.

    Switches (shell commands that keep running until turned off)
      switches                           List switches and whether they are on.
      switch on CATEGORY NAME --yes      Turn one on: runs its shell command (this grants control: check with the user first).
      switch off CATEGORY NAME           Turn one off.
      switch status [CATEGORY NAME]      Same as switches, or one switch.
      resume --yes                       Turn back on the switches that were on (run it at login; grants control: --yes).

    Categories
      categories                         List categories with their snippet counts.
      category show NAME                 List one category's snippets.
      category add NAME                  Add an empty category.
      category rename NAME NEW_NAME      Rename a category.
      category remove NAME --yes [--with-snippets]
                                         Delete a category (an empty one, unless --with-snippets).

    Macros (stored for the Mac app; Linux has no global shortcuts)
      macros                             List assigned shortcuts.
      macro set CATEGORY NAME KEYS       Assign a shortcut, e.g. ctrl+opt+1 or cmd+shift+f5.
      macro clear CATEGORY NAME          Remove a snippet's shortcut.
      On Linux, bind a desktop shortcut to snippet-bar copy … or snippet-bar run … --yes instead.

    For the macOS app only (here they explain that and change nothing)
      settings [list|get|set|reset]      The app's settings.
      cli status|install|remove          The ~/.local/bin link the app makes.

    Other
      doctor                             What works and what is missing (clipboard tool, snippets file).
      version                            Print the version.
      help, --help                       This help. <command> --help works too.

    Pasting into another app needs macOS Accessibility: it is macOS-only. Paste snippets copy here.
    --json prints one JSON object: {"schema":"snippet-bar-cli/1","command":…,"ok":true,"result":…}
    or {"ok":false,"error":{"code","message","exit"}}.
    Exit codes: 0 done, 1 failed, 2 usage, 3 busy (try again), 6 not found, 7 refused;
    run exits with the command's own status.
    Data: $SNIPPETBAR_DATA_DIRECTORY, else $XDG_DATA_HOME/snippet-bar, else ~/.local/share/snippet-bar.
    Names with spaces need quotes: snippet-bar copy Git "Recent commits"
    """

    static let linuxHelp: [String: String] = [
        "copy": """
        snippet-bar copy CATEGORY NAME [--stdout] [--json]
        Puts the snippet's text on the clipboard with the first of wl-copy (Wayland), xclip -selection clipboard
        or xsel -b (X11) that is installed and has a display. --stdout prints the text instead, exactly, with no
        newline added (for a headless box or a pipe). Paste snippets are copied: pasting into another app is macOS-only.
        """,
        "run": """
        snippet-bar run CATEGORY NAME --yes [--json]
        Runs an Execute snippet: its executable with its arguments, no shell, with your account's permissions,
        and waits for it. --yes is the confirmation (see the command first with snippet-bar show).
        Exits with the command's status; with --json its output is discarded and result.status holds it.
        """,
        "switch": """
        snippet-bar switch on CATEGORY NAME --yes | switch off CATEGORY NAME | switch status [CATEGORY NAME] [--json]
        on starts the switch's command (/bin/sh -c COMMAND, own process group, output discarded) under a small
        supervisor that keeps running after this command returns. Starting a command with your account's
        permissions grants control: check with the user first. --yes is the confirmation (see the command with
        snippet-bar show); without it nothing is started. off stops it: SIGTERM to the whole group, one second,
        then SIGKILL. A switch stays on until turned off or its command exits; after a logout or reboot
        snippet-bar resume --yes turns it back on. Commands are not sandboxed.
        """,
        "switches": "snippet-bar switches [--json]\nLists switches: on, off, or off until snippet-bar resume turns it back on.",
        "resume": """
        snippet-bar resume --yes [--json]
        Turns back on every switch that was on and is not running (after a logout, reboot or crash). Switches
        already running are left alone, so it is safe to run more than once. It starts shell commands with your
        account's permissions, which grants control: check with the user first. --yes is the confirmation (see
        what was left on with snippet-bar switches); without it nothing is started. Run it from a systemd user
        unit or a login script (docs/CLI.md).
        """,
        "macro": """
        snippet-bar macro set CATEGORY NAME KEYS | macro clear CATEGORY NAME [--json]
        KEYS: modifiers and a key joined by +, e.g. ctrl+opt+1, cmd+shift+k, f5, ctrl+opt+space.
        Shortcuts are stored in the snippets file for the Mac app. Linux has no global shortcuts:
        bind a desktop shortcut to snippet-bar copy CATEGORY NAME or snippet-bar run CATEGORY NAME --yes.
        """,
        "paste": "Pasting into another app needs macOS Accessibility, so it is macOS-only. Use snippet-bar copy CATEGORY NAME.",
    ]
}
