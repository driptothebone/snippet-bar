import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// The commands that do what the app's buttons do (#21): copy, run,
/// switches, settings, the command-line link and doctor, plus the list of
/// app actions and the command for each (`appActions`, checked by a test).
/// Each effect is injected: production sets it per platform, tests set their
/// own. A command whose effect is missing explains why and changes nothing.
extension SnippetCLI {
    // MARK: copy / run

    func copySnippet(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        let toStandardOutput = parser.flag("--stdout")
        let category = try parser.positional("CATEGORY")
        let name = try parser.positional("NAME")
        try parser.finish()
        let snippet = try find(category, name, in: storage.read())
        guard snippet.kind == .text else {
            throw CLIError.refused("“\(name)” is a switch. Use snippet-bar switch on \"\(category)\" \"\(name)\" --yes, or switch off.")
        }
        if toStandardOutput {
            // The exact text, with no newline added.
            return json ? success(json: true, command: "copy", result: ["snippet": Self.object(category: category, snippet),
                                                                          "clipboard": NSNull()], human: "")
                : Output(stdout: snippet.body)
        }
        let clipboard = try writeClipboard(snippet.body)
        return success(json: json, command: "copy",
                       result: ["snippet": Self.object(category: category, snippet), "clipboard": clipboard],
                       human: "Copied “\(name)” (\(clipboard)).")
    }

    /// Puts `text` on the clipboard and names what did it.
    private func writeClipboard(_ text: String) throws -> String {
        #if os(Linux)
        guard let tool = linux.clipboardTool(linux.environment) else {
            throw CLIError(code: "no_clipboard", message: LinuxClipboard.unavailable, exit: .failed)
        }
        try linux.writeClipboard(text, tool, linux.environment)
        return tool.name
        #else
        try mac.writeClipboard(text)
        return "pasteboard"
        #endif
    }

    func runSnippet(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        let confirmed = parser.flag("--yes") || parser.flag("-y")
        let category = try parser.positional("CATEGORY")
        let name = try parser.positional("NAME")
        try parser.finish()
        let snippet = try find(category, name, in: storage.read())
        guard snippet.kind == .text, case let .execute(executable, arguments) = snippet.action else {
            let hint = snippet.kind == .switch ? "Use snippet-bar switch on … --yes." : "Use snippet-bar copy."
            throw CLIError.refused("“\(name)” is not an Execute snippet. \(hint)")
        }
        guard SnippetDocument.Action.isSafeCommand(executable: executable, arguments: arguments) else {
            throw CLIError.refused(SnippetMacroError.invalidExecutable.localizedDescription)
        }
        guard confirmed else {
            throw CLIError.usage("run starts \(executable) \(SnippetArgumentEditor.encode(arguments)) with your account's permissions: this grants control, check with the user first. Add --yes to confirm.")
        }
        #if os(Linux)
        let status = try linux.execute(executable, arguments, json)
        #else
        let status = try mac.execute(executable, arguments, json)
        #endif
        var output = json ? success(json: true, command: "run",
                                    result: ["snippet": Self.object(category: category, snippet), "status": Int(status)], human: "")
            : Output()
        output.commandStatus = status
        return output
    }

    /// Runs an Execute snippet's program (no shell) and returns its exit
    /// status (128 + N after signal N).
    static func runProcess(executable: String, arguments: [String], quiet: Bool) throws -> Int32 {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments // structured argv, no shell
        if quiet {
            // --json: stdout carries only the JSON object.
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
        }
        do { try process.run() } catch {
            throw CLIError.failed("Could not start \(executable): \(error.localizedDescription)")
        }
        process.waitUntilExit()
        return process.terminationReason == .uncaughtSignal ? 128 + process.terminationStatus : process.terminationStatus
    }

    // MARK: switches through the running app (macOS)

    func appSwitch(_ parser: inout ArgumentParser, json: Bool, client: AppSwitchClient) throws -> Output {
        let sub = try parser.positional("on|off|status")
        switch sub {
        case "status": return try appSwitchStatus(&parser, json: json, command: "switch status", client: client)
        case "on", "off":
            // Turning one on runs its shell command (#21): it needs --yes, and
            // nothing is posted without it. Off only stops what was started.
            let confirmed = parser.flag("--yes") || parser.flag("-y")
            let category = try parser.positional("CATEGORY")
            let name = try parser.positional("NAME")
            try parser.finish()
            let snippet = try find(category, name, in: storage.read())
            guard snippet.kind == .switch else { throw CLIError.refused("“\(name)” is not a switch.") }
            if sub == "on" { try requireStartConfirmation(confirmed, command: "switch on", snippet: snippet) }
            let row: AppSwitchClient.Row
            do { row = try client.request(sub == "on", category: category, name: name, command: snippet.body) } catch AppSwitchClient.Failure.noAnswer {
                throw CLIError(code: "app_not_running",
                               message: "Snippet Bar did not answer: switches run inside the app, and it is not running (or still starting). Start it with snippet-bar open, then try again. Nothing was changed.",
                               exit: .failed)
            }
            let human: String
            if row.resumes == (sub == "on") {
                human = "“\(name)” is \(sub)" + (sub == "on" && !row.on ? " (starting: waiting for its previous run to end)." : ".")
            } else {
                human = "Snippet Bar took the request, but “\(name)” is not \(sub) yet. Check with snippet-bar switches."
            }
            return success(json: json, command: "switch \(sub)", result: ["switch": Self.object(row)], human: human)
        default:
            throw CLIError.usage("Unknown switch command “\(sub)”. Use on, off or status.")
        }
    }

    /// Starting a switch (`switch on`, Linux `resume`) runs a saved shell command
    /// with the account's permissions. Like `run`, it grants control, so it
    /// refuses without `--yes` and starts nothing (#21).
    static let grantsControl = "this grants control: check with the user first"

    func requireStartConfirmation(_ confirmed: Bool, command: String, snippet: SnippetDocument.Snippet) throws {
        guard confirmed else {
            throw CLIError.usage("\(command) starts the shell command \(String(reflecting: snippet.body)) with your account's permissions: \(Self.grantsControl). Add --yes to confirm. Nothing was started.")
        }
    }

    func appSwitchStatus(_ parser: inout ArgumentParser, json: Bool, command: String, client: AppSwitchClient) throws -> Output {
        let category = parser.nextPositional()
        let name = category == nil ? nil : try parser.positional("NAME")
        try parser.finish()
        let document = try storage.read()
        if let category, let name {
            let snippet = try find(category, name, in: document)
            guard snippet.kind == .switch else { throw CLIError.refused("“\(name)” is not a switch.") }
            let row = client.status(category: category, name: name, command: snippet.body)
            return success(json: json, command: command, result: ["switch": Self.object(row)], human: Self.line(row))
        }
        let rows = client.status(in: document)
        return success(json: json, command: command, result: ["switches": rows.map(Self.object), "count": rows.count],
                       human: rows.isEmpty ? "No switches. Add one with: snippet-bar add CATEGORY NAME --kind switch --body COMMAND"
                           : rows.map(Self.line).joined(separator: "\n"))
    }

    static func object(_ row: AppSwitchClient.Row) -> [String: Any] {
        ["category": row.category, "name": row.name, "command": row.command, "on": row.on, "resumes": row.resumes,
         "supervisor": row.supervisor.map { Int($0) } ?? NSNull()]
    }

    static func line(_ row: AppSwitchClient.Row) -> String {
        let state = row.on ? "on" : row.resumes ? "off (comes back on when Snippet Bar runs)" : "off"
        return "\(row.name) (\(row.category)): \(state)"
    }

    // MARK: paste / quit (through the running app, macOS)

    /// `paste CATEGORY NAME --target BUNDLE_ID --yes`: types a Paste snippet
    /// into the app named. The running app does it, with Snippet Bar's own
    /// Accessibility and the guards its menu uses (PasteRequest.swift); this
    /// side refuses anything that could paste blind: no `--target`, no `--yes`,
    /// not a Paste snippet. Granting Accessibility itself stays with the user.
    func pasteSnippet(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        let confirmed = parser.flag("--yes") || parser.flag("-y")
        let target = try parser.option("--target")
        let category = try parser.positional("CATEGORY")
        let name = try parser.positional("NAME")
        try parser.finish()
        guard let client = appPaste else {
            #if os(Linux)
            throw CLIError.usage("Pasting into another app is macOS-only (it needs the app and Accessibility). Use snippet-bar copy CATEGORY NAME.")
            #else
            throw CLIError.failed("Paste is unavailable: the snippets folder could not be found.")
            #endif
        }
        guard let target else {
            throw CLIError.usage("paste needs --target BUNDLE_ID, the app to paste into (for example --target com.apple.TextEdit). It never pastes into whatever is in front.")
        }
        guard PasteRequestBox.isValidTarget(target) else {
            throw CLIError.usage("--target must be an app's bundle identifier such as com.apple.TextEdit.")
        }
        let snippet = try find(category, name, in: storage.read())
        guard snippet.kind == .text, snippet.action == .paste else {
            let hint = snippet.kind == .switch ? "Use snippet-bar switch on … --yes." : snippet.action == .copy
                ? "Its action is copy: use snippet-bar copy, or snippet-bar edit … --action paste." : "Use snippet-bar run."
            throw CLIError.refused("“\(name)” is not a Paste snippet. \(hint)")
        }
        guard confirmed else {
            throw CLIError.usage("paste types “\(name)” into \(target) as if you typed it, and \(Self.grantsControl). Add --yes to confirm. Nothing was pasted.")
        }
        let result: PasteResult
        do { result = try client.request(category: category, name: name, body: snippet.body, target: target) } catch AppPasteClient.Failure.noAnswer {
            throw CLIError(code: "app_not_running",
                           message: "Snippet Bar did not answer: pasting is done by the running app, and it is not running (or still starting). Start it with snippet-bar open, then try again. Nothing was pasted.",
                           exit: .failed)
        } catch AppPasteClient.Failure.noResult {
            throw CLIError(code: "no_result",
                           message: "Snippet Bar took the request but did not say how it went. Check \(target); run snippet-bar doctor to see whether the app is running and has Accessibility.",
                           exit: .failed)
        }
        guard result.ok else {
            // The app's own reason (Accessibility, Secure Input, the target not in front, …).
            throw CLIError(code: "paste_refused", message: "Nothing was pasted: \(result.message)", exit: .refused)
        }
        return success(json: json, command: "paste", result: ["snippet": Self.object(category: category, snippet), "target": target, "pasted": true],
                       human: "Pasted “\(name)” into \(target).")
    }

    enum AppQuitOutcome: Equatable {
        /// Snippet Bar was not running.
        case notRunning
        /// It was running and has ended.
        case quit
        /// It was asked to quit and is still running (it may be saving, or asking).
        case stillRunning
    }

    /// `quit --yes`: asks this copy of the app to quit, like the menu's Quit
    /// (it saves, and stops its switches; switches left on come back at the
    /// next launch). It ends macros and switches until the app runs again, so
    /// it asks for `--yes` like the other commands that stop work.
    func quitCommand(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        let confirmed = parser.flag("--yes") || parser.flag("-y")
        try parser.finish()
        guard let quitApp else {
            throw CLIError(code: "no_app", message: "There is no app to quit: on Linux snippet-bar is the whole tool. Stop a switch with snippet-bar switch off CATEGORY NAME.", exit: .refused)
        }
        guard confirmed else {
            throw CLIError.usage("quit closes Snippet Bar: its macros and switches stop until it runs again (switches left on come back at its next launch). Add --yes to confirm. Nothing was changed.")
        }
        switch try quitApp() {
        case .notRunning:
            return success(json: json, command: "quit", result: ["wasRunning": false, "quit": false], human: "Snippet Bar is not running.")
        case .quit:
            return success(json: json, command: "quit", result: ["wasRunning": true, "quit": true],
                           human: "Snippet Bar quit. Switches left on come back at its next launch.")
        case .stillRunning:
            throw CLIError(code: "still_running", message: "Snippet Bar was asked to quit but is still running (it may be asking about something). Check it, then try again.", exit: .failed)
        }
    }

    // MARK: settings

    func settingsCommand(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        guard let store = settingsStore else {
            throw CLIError(code: "no_app", message: "There are no app settings here: on Linux snippet-bar is the whole tool, with no window, theme or menu bar.", exit: .refused)
        }
        let sub = parser.nextPositional() ?? "list"
        switch sub {
        case "list":
            try parser.finish()
            let rows = CLISetting.all.map { $0.object(store) }
            let human = CLISetting.all.map { "\($0.name) = \($0.text(store))    (\($0.place))" }.joined(separator: "\n")
            return success(json: json, command: "settings", result: ["settings": rows], human: human)
        case "get":
            let setting = try CLISetting.named(try parser.positional("NAME"))
            try parser.finish()
            return success(json: json, command: "settings get", result: ["setting": setting.object(store)], human: setting.text(store))
        case "set", "reset":
            let setting = try CLISetting.named(try parser.positional("NAME"))
            let value = sub == "set" ? try parser.positional("VALUE") : nil
            try parser.finish()
            if let value { store.set(try setting.parse(value), forKey: setting.defaultsKey) } else { store.removeObject(forKey: setting.defaultsKey) }
            settingsChanged()
            return success(json: json, command: "settings \(sub)", result: ["setting": setting.object(store)],
                           human: "\(setting.name) = \(setting.text(store)). A running Snippet Bar picks it up by itself.")
        default:
            throw CLIError.usage("Unknown settings command “\(sub)”. Use list, get NAME, set NAME VALUE or reset NAME.")
        }
    }

    // MARK: cli (the ~/.local/bin link)

    func cliCommand(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        guard let link else {
            throw CLIError(code: "no_app", message: "On Linux snippet-bar is not inside an app, so there is no link to manage: install it with install -D -m 755 .build/release/snippet-bar ~/.local/bin/snippet-bar (docs/CLI.md).", exit: .refused)
        }
        let sub = parser.nextPositional() ?? "status"
        try parser.finish()
        do {
            switch sub {
            case "status": break
            case "install": try link.install()
            case "remove": try link.remove()
            default: throw CLIError.usage("Unknown cli command “\(sub)”. Use status, install or remove.")
            }
        } catch let failure as CLILink.Failure {
            switch failure.kind {
            case .foreign: throw CLIError(code: "foreign_file", message: failure.message, exit: .refused)
            case .noHelper: throw CLIError(code: "no_helper", message: failure.message, exit: .failed)
            case .failed: throw CLIError.failed(failure.message)
            }
        }
        let state = link.state()
        let onPath = CLILink.isOnPath(link.binDirectory, path: environment["PATH"])
        var result: [String: Any] = ["link": link.linkPath, "helper": link.helperPath, "state": state.name,
                                     "removedByUser": link.removedByUser, "onPath": onPath, "binDirectory": link.binDirectory]
        switch state {
        case let .otherCopy(target), let .foreignLink(target): result["target"] = target
        default: result["target"] = NSNull()
        }
        var lines = [Self.linkLine(link, state)]
        lines.append(onPath ? "\(link.binDirectory) is on PATH." : "\(link.binDirectory) is not on this shell's PATH. " + Self.pathFix)
        return success(json: json, command: "cli \(sub)", result: result, human: lines.joined(separator: "\n"))
    }

    static let pathFix = #"Add it: echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zprofile, then open a new terminal."#

    static func linkLine(_ link: CLILink, _ state: CLILink.State) -> String {
        switch state {
        case .installed: return "\(link.linkPath) → \(link.helperPath)"
        case .missing where link.removedByUser:
            return "\(link.linkPath): removed by you; Snippet Bar leaves it removed. snippet-bar cli install brings it back."
        case .missing: return "\(link.linkPath): not linked. snippet-bar cli install links it (Snippet Bar also does at launch)."
        case let .otherCopy(target):
            return "\(link.linkPath) → \(target), another copy of Snippet Bar. snippet-bar cli install links this copy instead."
        case let .foreignLink(target):
            return "\(link.linkPath) → \(target) is not Snippet Bar's. It is left alone."
        case .foreignFile: return "\(link.linkPath) is a file or folder that is not Snippet Bar's. It is left alone."
        }
    }

    // MARK: doctor

    struct Check {
        enum Status: String { case ok, problem, unknown }
        let id: String
        let status: Status
        let detail: String
        var fix: String?

        var object: [String: Any] { ["id": id, "status": status.rawValue, "detail": detail, "fix": fix ?? NSNull()] }
        var line: String { "[\(status.rawValue)] \(id): \(detail)" + (fix.map { "\n    Fix: \($0)" } ?? "") }
    }

    func doctor(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        try parser.finish()
        var checks: [Check] = []
        let file = dataFilePath ?? "snippets.json"
        do {
            let document = try storage.read()
            let count = document.categories.reduce(0) { $0 + $1.snippets.count }
            checks.append(Check(id: "snippets", status: .ok, detail: "\(count) snippets in \(document.categories.count) categories, \(file)"))
        } catch {
            checks.append(Check(id: "snippets", status: .problem, detail: "\(file): \(CLIError(error).message)",
                                fix: "Quit Snippet Bar and check the file; it is never replaced while it cannot be read."))
        }
        if let link {
            let state = link.state()
            let fine = state == .installed || (state == .missing && link.removedByUser)
            checks.append(Check(id: "cli-link", status: fine ? .ok : .problem, detail: Self.linkLine(link, state),
                                fix: fine ? nil : state.isOurs || state == .missing ? "snippet-bar cli install"
                                    : "Move \(link.linkPath) away, then run snippet-bar cli install."))
            let onPath = CLILink.isOnPath(link.binDirectory, path: environment["PATH"])
            checks.append(Check(id: "path", status: onPath ? .ok : .problem,
                                detail: onPath ? "\(link.binDirectory) is on PATH." : "\(link.binDirectory) is not on this shell's PATH.",
                                fix: onPath ? nil : Self.pathFix))
        }
        if let appRunning {
            let running = appRunning()
            checks.append(Check(id: "app", status: running == true ? .ok : running == false ? .problem : .unknown,
                                detail: running == true ? "Snippet Bar is running." : running == false
                                    ? "Snippet Bar is not running: macros, switches and Paste need it." : "Could not tell whether Snippet Bar is running.",
                                fix: running == true ? nil : "snippet-bar open"))
        }
        if let accessibility {
            let trusted = accessibility()
            checks.append(Check(id: "accessibility", status: trusted == true ? .ok : trusted == false ? .problem : .unknown,
                                detail: trusted == true ? "Snippet Bar may paste into other apps (Accessibility is on, as the app last saw it)."
                                    : trusted == false ? "Paste needs Accessibility, and Snippet Bar does not have it (as the app last saw it). Copy and Execute work without it."
                                    : "Not known yet: Snippet Bar records it when it runs. Paste needs Accessibility.",
                                fix: trusted == true ? nil : Self.accessibilityFix))
        }
        #if os(Linux)
        if let tool = linux.clipboardTool(linux.environment) {
            checks.append(Check(id: "clipboard", status: .ok, detail: "copy uses \(tool.name)."))
        } else {
            checks.append(Check(id: "clipboard", status: .problem, detail: LinuxClipboard.unavailable,
                                fix: "sudo apt install wl-clipboard (Wayland) or xclip (X11); copy --stdout works without one."))
        }
        #endif
        let healthy = !checks.contains { $0.status == .problem }
        return success(json: json, command: "doctor", result: ["healthy": healthy, "checks": checks.map(\.object)],
                       human: checks.map(\.line).joined(separator: "\n"))
    }

    /// Only a person can grant it, in exactly this place.
    static let accessibilityFix = "Only you can grant it: System Settings › Privacy & Security › Accessibility, turn on Snippet Bar (add it with + if it is not listed), then quit and reopen Snippet Bar."
}

// MARK: - Settings

/// The app's settings, as `snippet-bar settings` names them. The defaults
/// keys and values are the ones the app stores (checked by a macOS test
/// against the theme kit and the app's own constants).
struct CLISetting: Sendable {
    enum Kind: Sendable {
        case choice([String], default: String)
        case flag(default: Bool)
    }
    let name: String
    let defaultsKey: String
    let kind: Kind
    /// Where it is in the app.
    let place: String

    static let all: [CLISetting] = [
        CLISetting(name: "theme", defaultsKey: "visualTheme", kind: .choice(["retro", "standard"], default: "retro"),
                   place: "Settings › Appearance › Theme"),
        CLISetting(name: "accent", defaultsKey: "accentColour", kind: .choice(["app", "system"], default: "app"),
                   place: "Settings › Appearance › Accent colour (Standard only)"),
        CLISetting(name: "crt-sweep", defaultsKey: "crtSweepEnabled", kind: .flag(default: true),
                   place: "Settings › Appearance › CRT refresh sweep (Retro only)"),
        CLISetting(name: "menu-bar-icon-colour", defaultsKey: "interface.colouredMenuBarIcon", kind: .flag(default: true),
                   place: "Settings › Appearance › Colour menu-bar icon (Retro only)"),
        CLISetting(name: "show-in-dock", defaultsKey: "interface.showInDock", kind: .flag(default: false),
                   place: "Settings › Appearance › Show in Dock"),
        CLISetting(name: "show-in-menu-bar", defaultsKey: "interface.showInMenuBar", kind: .flag(default: true),
                   place: "Settings › Appearance › Show in menu bar"),
    ]

    static func named(_ name: String) throws -> CLISetting {
        guard let setting = all.first(where: { $0.name == name }) else {
            throw CLIError.usage("Unknown setting “\(name)”. Settings: \(all.map(\.name).joined(separator: ", ")).")
        }
        return setting
    }

    /// The stored value, read as leniently as the app reads it: anything
    /// missing or unknown is the default.
    func value(_ store: any CLISettingsStore) -> Any {
        let stored = store.object(forKey: defaultsKey)
        switch kind {
        case let .choice(values, fallback):
            guard let text = stored as? String, values.contains(text) else { return fallback }
            return text
        case let .flag(fallback):
            return stored as? Bool ?? fallback
        }
    }

    var defaultValue: Any {
        switch kind {
        case let .choice(_, fallback): fallback
        case let .flag(fallback): fallback
        }
    }

    func text(_ store: any CLISettingsStore) -> String {
        let value = value(store)
        if let on = value as? Bool { return on ? "on" : "off" }
        return "\(value)"
    }

    func object(_ store: any CLISettingsStore) -> [String: Any] {
        var object: [String: Any] = ["name": name, "value": value(store), "default": defaultValue, "place": place]
        if case let .choice(values, _) = kind { object["values"] = values } else { object["values"] = ["on", "off"] }
        return object
    }

    func parse(_ text: String) throws -> Any {
        switch kind {
        case let .choice(values, _):
            guard values.contains(text) else { throw CLIError.usage("\(name) must be \(values.joined(separator: " or ")).") }
            return text
        case .flag:
            switch text.lowercased() {
            case "on", "true", "yes", "1": return true
            case "off", "false", "no", "0": return false
            default: throw CLIError.usage("\(name) must be on or off.")
            }
        }
    }
}

/// Where settings live: the app's defaults on macOS; a dictionary in tests.
protocol CLISettingsStore {
    func object(forKey key: String) -> Any?
    func set(_ value: Any?, forKey key: String)
    func removeObject(forKey key: String)
}

extension UserDefaults: CLISettingsStore {}

/// Keys the app writes so `snippet-bar doctor` can report what only the
/// app can see.
enum AppDiagnostics {
    /// Bool: AXIsProcessTrusted() as the app last saw it.
    static let accessibilityKey = "diagnostics.accessibilityTrusted"
}

// MARK: - Parity

/// Everything a person can do in the app, and the command that does it (#21).
/// A test checks every command here exists; docs/CLI.md has the same table.
struct AppAction {
    /// What macOS keeps for a person (#21): the one reason an action may have
    /// no command. It is a closed list, not free text, so nothing else can be
    /// excluded by giving a reason; a test pins which actions use it. Using a
    /// permission that was already granted (Paste) or quitting is not here.
    enum ReservedForPerson: String, CaseIterable {
        /// Turning on Accessibility in System Settings.
        case grantingAccessibility
    }

    let action: String
    /// Commands as typed after `snippet-bar`. Empty only when `reserved` is set.
    let commands: [String]
    /// The Settings page it covers (`SettingsPage` raw value), if any.
    var settingsPage: String?
    /// Set only for what macOS reserves for a person; `commands` may still
    /// hold the command that reports it (doctor).
    var reserved: ReservedForPerson?
}

extension SnippetCLI {
    static let appActions: [AppAction] = [
        AppAction(action: "See snippets, categories and shortcuts", commands: ["list", "show", "categories", "category show"]),
        AppAction(action: "Add a snippet or a switch", commands: ["add"]),
        AppAction(action: "Edit a snippet: rename, move, text, kind (text or switch), action, command, shortcut", commands: ["edit"]),
        AppAction(action: "Delete a snippet", commands: ["remove"]),
        AppAction(action: "Add, rename or delete a category", commands: ["category add", "category rename", "category remove"]),
        AppAction(action: "Copy a snippet", commands: ["copy"]),
        AppAction(action: "Execute a snippet (after confirming)", commands: ["run"]),
        AppAction(action: "Turn a switch on or off and see its state", commands: ["switch on", "switch off", "switches"]),
        AppAction(action: "Assign, clear and list macro shortcuts", commands: ["macro set", "macro clear", "macros"],
                  settingsPage: "macros"),
        AppAction(action: "Theme, accent colour, CRT sweep, colour icon, Dock and menu bar", commands: ["settings"],
                  settingsPage: "display"),
        AppAction(action: "Where the command is; link or remove ~/.local/bin/snippet-bar", commands: ["cli status", "cli install", "cli remove"],
                  settingsPage: "agents"),
        AppAction(action: "Where the snippets file is; what is missing", commands: ["doctor"], settingsPage: "about"),
        AppAction(action: "Show the Dashboard", commands: ["open"]),
        AppAction(action: "Paste a snippet into another app (after confirming, into the app you name)", commands: ["paste"]),
        AppAction(action: "Quit Snippet Bar", commands: ["quit"]),
        // Granting Accessibility is the user's alone; doctor reports it and names the exact place.
        AppAction(action: "Grant Accessibility", commands: ["doctor"], reserved: .grantingAccessibility),
    ]
}
