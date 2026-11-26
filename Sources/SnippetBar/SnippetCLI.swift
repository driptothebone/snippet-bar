import Foundation
#if os(macOS)
import TicToolsTheme
#endif

/// `snippet-bar`: the command-line tool for people and agents (docs/CLI.md).
/// It lists, shows, adds, edits and removes snippets and categories and sets
/// or clears macro shortcuts, straight in snippets.json, under the same
/// advisory lock and stale-write check the app and the dashboard bridge use.
/// Everything else the app lets a person do is a command too (#21,
/// SnippetCLIApp.swift): copy, run (--yes), paste (--yes, into a named app),
/// switches (--yes to turn one on), quit (--yes), settings, the
/// ~/.local/bin link and doctor. Only granting a permission is left to a
/// person. On macOS switches and paste go through the running app;
/// Linux has no app, so there the command runs them itself (Linux/LinuxCLI.swift).
struct SnippetCLI {
    static let schema = "snippet-bar-cli/1"
    /// The app's version, for `snippet-bar version`.
    static var bundleVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "development"
    }

    enum Exit: Int32 {
        case ok = 0
        case failed = 1
        case usage = 2
        case busy = 3
        case notFound = 6
        case refused = 7
    }

    struct Output: Equatable {
        var stdout = ""
        var stderr = ""
        var exit: Exit = .ok
        /// `run`: the process exits with the command's own status instead.
        var commandStatus: Int32? = nil
    }

    let storage: any SnippetCLIStorage
    var version = "development"
    var openWindow: () throws -> Void = { try SnippetWindowLauncher.open() }
    var readStandardInput: () -> Data = { FileHandle.standardInput.readDataToEndOfFile() }
    var readFile: (String) throws -> Data = { try Data(contentsOf: URL(fileURLWithPath: $0)) }
    #if os(Linux)
    /// Clipboard, process and switch effects (tests inject their own).
    var linux = LinuxCommands()
    #else
    /// Pasteboard and process effects (tests inject their own).
    var mac = MacCommands()
    #endif
    /// This process's environment (`PATH` for `cli` and `doctor`).
    var environment: [String: String] = ProcessInfo.processInfo.environment
    /// Where snippets.json is, for `doctor`.
    var dataFilePath: String?
    /// The app's settings; nil (Linux) makes `settings` refuse.
    var settingsStore: (any CLISettingsStore)?
    /// Called after `settings set|reset`, so a running app rereads them.
    var settingsChanged: () -> Void = {}
    /// The ~/.local/bin link; nil (Linux) makes `cli` refuse.
    var link: CLILink?
    /// Switches through the running app (macOS); nil uses the platform's own.
    var appSwitches: AppSwitchClient?
    /// Paste through the running app (macOS); nil (Linux) makes `paste` refuse.
    var appPaste: AppPasteClient?
    /// Quits this copy of the app (macOS); nil (Linux) makes `quit` refuse.
    var quitApp: (() throws -> AppQuitOutcome)?
    /// `doctor`: whether the app is running; nil skips the check.
    var appRunning: (() -> Bool?)?
    /// `doctor`: the app's Accessibility as it last recorded it; nil skips the check.
    var accessibility: (() -> Bool?)?

    // MARK: - Entry

    func run(_ arguments: [String]) -> Output {
        #if os(macOS)
        ThemeLocalization.$languageOverride.withValue("en") { runEnglish(arguments) }
        #else
        runEnglish(arguments) // Linux messages are English only.
        #endif
    }

    private func runEnglish(_ arguments: [String]) -> Output {
        // One left-to-right pass: an option's value (even "-h" or "--json")
        // is never read as a switch, and arguments keep their order.
        var parser: ArgumentParser
        do { parser = try ArgumentParser(arguments) } catch let error as CLIError {
            return failure(json: arguments.contains("--json"), command: nil, error)
        } catch {
            return failure(json: arguments.contains("--json"), command: nil, CLIError(error))
        }
        let json = parser.flag("--json")
        let wantsHelp = [parser.flag("--help"), parser.flag("-h")].contains(true)
        let wantsVersion = parser.flag("--version")
        let command = parser.nextPositional()
        do {
            if wantsVersion || command == "version" {
                return success(json: json, command: "version", result: ["version": version, "schema": Self.schema],
                               human: "snippet-bar \(version)")
            }
            guard let command, command != "help" else {
                return success(json: json, command: "help", result: ["usage": Self.usage], human: Self.usage)
            }
            if wantsHelp {
                let text = Self.helpText(for: command) ?? Self.usage
                return success(json: json, command: command, result: ["usage": text], human: text)
            }
            switch command {
            #if os(macOS)
            case "open":
                try parser.finish()
                try openWindow()
                return success(json: json, command: "open", result: ["requested": true], human: "Requested Dashboard.")
            #endif
            case "list": return try list(&parser, json: json)
            case "show": return try show(&parser, json: json)
            case "add": return try add(&parser, json: json)
            case "edit": return try edit(&parser, json: json)
            case "remove", "rm", "delete": return try remove(&parser, json: json)
            case "categories": return try categoryList(&parser, json: json)
            case "category": return try category(&parser, json: json)
            case "macros": return try macroList(&parser, json: json)
            case "macro": return try macro(&parser, json: json)
            case "copy": return try copySnippet(&parser, json: json)
            case "run": return try runSnippet(&parser, json: json)
            case "settings": return try settingsCommand(&parser, json: json)
            case "cli": return try cliCommand(&parser, json: json)
            case "doctor": return try doctor(&parser, json: json)
            case "switch", "switches":
                if let appSwitches {
                    return command == "switch" ? try appSwitch(&parser, json: json, client: appSwitches)
                        : try appSwitchStatus(&parser, json: json, command: "switches", client: appSwitches)
                }
                #if os(Linux)
                return command == "switch" ? try linuxSwitch(&parser, json: json)
                    : try linuxSwitchStatus(&parser, json: json, command: "switches")
                #else
                throw CLIError.failed("Switches are unavailable: the snippets folder could not be found.")
                #endif
            #if os(Linux)
            case "resume": return try linuxResume(&parser, json: json)
            #endif
            case "paste": return try pasteSnippet(&parser, json: json)
            case "quit": return try quitCommand(&parser, json: json)
            default: throw CLIError.usage("Unknown command “\(command)”. Run snippet-bar --help.")
            }
        } catch let error as CLIError {
            return failure(json: json, command: command, error)
        } catch {
            return failure(json: json, command: command, CLIError(error))
        }
    }

    // MARK: - Snippets

    private func list(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        let category = try parser.option("--category")
        try parser.finish()
        let document = try storage.read()
        if let category, !document.categories.contains(where: { $0.name == category }) {
            throw CLIError.notFound("There is no category “\(category)”.")
        }
        let categories = document.categories.filter { category == nil || $0.name == category }
        let snippets = categories.flatMap { cat in cat.snippets.map { Self.object(category: cat.name, $0) } }
        var lines: [String] = []
        for cat in categories {
            lines.append(cat.name)
            if cat.snippets.isEmpty { lines.append("  (no snippets)") }
            for snippet in cat.snippets {
                var line = "  \(snippet.name)  [\(Self.label(snippet))]"
                if let shortcut = snippet.shortcut { line += "  \(shortcut.display)" }
                lines.append(line)
            }
        }
        if lines.isEmpty { lines = ["No snippets."] }
        return success(json: json, command: "list", result: ["snippets": snippets, "count": snippets.count],
                       human: lines.joined(separator: "\n"))
    }

    private func show(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        let category = try parser.positional("CATEGORY")
        let name = try parser.positional("NAME")
        try parser.finish()
        let snippet = try find(category, name, in: storage.read())
        var lines = ["\(name) (\(category))", snippet.kind == .switch ? "Kind: switch" : "Action: \(Self.actionName(snippet.action))"]
        if case let .execute(executable, arguments) = snippet.action {
            lines.append("Executable: \(executable)")
            lines.append("Arguments: \(SnippetArgumentEditor.encode(arguments))")
        }
        lines.append("Shortcut: \(snippet.shortcut.map { "\($0.display) (\($0.canonical))" } ?? "none")")
        lines.append("")
        lines.append(snippet.body)
        return success(json: json, command: "show", result: ["snippet": Self.object(category: category, snippet)],
                       human: lines.joined(separator: "\n"))
    }

    private func add(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        let body = try readBody(&parser)
        let kindName = try parser.option("--kind")
        let actionName = try parser.option("--action") ?? "copy"
        let executable = try parser.option("--executable")
        let arguments = parser.repeatedOption("--arg")
        let noArguments = parser.flag("--no-args")
        let shortcut = try parser.option("--shortcut").map(Self.parseShortcut)
        let category = try parser.positional("CATEGORY")
        let name = try parser.positional("NAME")
        try parser.finish()
        guard let body else { throw CLIError.usage("add needs the snippet text: --body TEXT, --body-file PATH or --body-stdin.") }
        guard let kind = SnippetDocument.Kind(rawValue: kindName ?? "text") else {
            throw CLIError.usage("--kind must be text or switch.")
        }
        let action = try Self.action(named: actionName, executable: executable, arguments: arguments,
                                     noArguments: noArguments, existing: nil)
        let document = try storage.mutate {
            try $0.addSnippet(category: category, name: name, body: body, action: action, shortcut: shortcut, kind: kind)
        }
        let trimmedCategory = category.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let snippet = try find(trimmedCategory, trimmedName, in: document)
        return success(json: json, command: "add", result: ["snippet": Self.object(category: trimmedCategory, snippet)],
                       human: "Added “\(trimmedName)” to \(trimmedCategory).")
    }

    private func edit(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        let newName = try parser.option("--rename")
        let newCategory = try parser.option("--move")
        let kindName = try parser.option("--kind")
        let body = try readBody(&parser)
        let actionName = try parser.option("--action")
        let executable = try parser.option("--executable")
        let arguments = parser.repeatedOption("--arg")
        let noArguments = parser.flag("--no-args")
        let shortcutText = try parser.option("--shortcut")
        let clearShortcut = parser.flag("--clear-shortcut")
        let category = try parser.positional("CATEGORY")
        let name = try parser.positional("NAME")
        try parser.finish()
        guard shortcutText == nil || !clearShortcut else {
            throw CLIError.usage("Use --shortcut or --clear-shortcut, not both.")
        }
        let newKind: SnippetDocument.Kind?
        if let kindName {
            guard let parsed = SnippetDocument.Kind(rawValue: kindName) else { throw CLIError.usage("--kind must be text or switch.") }
            newKind = parsed
        } else {
            newKind = nil
        }
        let shortcutEdit: SnippetDocument.ShortcutEdit = clearShortcut ? .replace(nil)
            : try shortcutText.map { .replace(try Self.parseShortcut($0)) } ?? .keep
        let finalCategory = (newCategory ?? category).trimmingCharacters(in: .whitespacesAndNewlines)
        let finalName = (newName ?? name).trimmingCharacters(in: .whitespacesAndNewlines)
        // One atomic change, like the app's editor Save: the kind goes through
        // updateSnippet with the rest, so the switch limit, the command check and
        // the "a switch has no row action or shortcut" rule apply to the result,
        // and a refused change saves nothing.
        let document = try storage.mutate { document in
            let existing = try find(category, name, in: document)
            let action = try Self.action(named: actionName, executable: executable, arguments: arguments,
                                         noArguments: noArguments, existing: existing.action)
            do {
                try document.updateSnippet(category: category, originalName: name, newCategory: finalCategory,
                                           newName: finalName, body: body ?? existing.body, action: action,
                                           shortcut: shortcutEdit, kind: newKind)
            } catch SnippetMutationError.switchHasAction where newKind == .switch && existing.kind == .text {
                // The app's editor drops these silently; a command never loses them unasked.
                throw CLIError(code: "switch_has_action",
                               message: "A switch has no row action or shortcut. To turn “\(name)” into one, also give --action copy and --clear-shortcut (its current action and shortcut are then lost).",
                               exit: .refused)
            }
        }
        let snippet = try find(finalCategory, finalName, in: document)
        return success(json: json, command: "edit", result: ["snippet": Self.object(category: finalCategory, snippet)],
                       human: "Saved “\(finalName)” in \(finalCategory).")
    }

    private func remove(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        let confirmed = parser.flag("--yes") || parser.flag("-y")
        let category = try parser.positional("CATEGORY")
        let name = try parser.positional("NAME")
        try parser.finish()
        guard confirmed else { throw CLIError.usage("remove deletes “\(name)”. Add --yes to confirm.") }
        _ = try storage.mutate { try $0.deleteSnippet(category: category, name: name) }
        return success(json: json, command: "remove", result: ["removed": ["category": category, "name": name]],
                       human: "Removed “\(name)” from \(category).")
    }

    // MARK: - Categories

    private func categoryList(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        try parser.finish()
        let document = try storage.read()
        let rows = document.categories.map { ["name": $0.name, "snippets": $0.snippets.count] as [String: Any] }
        let human = document.categories.isEmpty ? "No categories."
            : document.categories.map { "\($0.name)  (\($0.snippets.count))" }.joined(separator: "\n")
        return success(json: json, command: "categories", result: ["categories": rows, "count": rows.count], human: human)
    }

    private func category(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        let sub = try parser.positional("list|show|add|rename|remove")
        switch sub {
        case "list": return try categoryList(&parser, json: json)
        case "show":
            let name = try parser.positional("NAME")
            try parser.finish()
            let document = try storage.read()
            guard let category = document.categories.first(where: { $0.name == name }) else {
                throw CLIError.notFound("There is no category “\(name)”.")
            }
            let snippets = category.snippets.map { Self.object(category: name, $0) }
            let human = ([name] + (category.snippets.isEmpty ? ["  (no snippets)"] : category.snippets.map {
                "  \($0.name)  [\(Self.label($0))]" + ($0.shortcut.map { "  \($0.display)" } ?? "")
            })).joined(separator: "\n")
            return success(json: json, command: "category show",
                           result: ["category": ["name": name, "snippets": snippets] as [String: Any]], human: human)
        case "add":
            let name = try parser.positional("NAME")
            try parser.finish()
            _ = try storage.mutate { try $0.addCategory(name) }
            let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
            return success(json: json, command: "category add", result: ["category": ["name": trimmed, "snippets": 0] as [String: Any]],
                           human: "Added the category “\(trimmed)”.")
        case "rename":
            let name = try parser.positional("NAME")
            let newName = try parser.positional("NEW_NAME")
            try parser.finish()
            let document = try storage.mutate { try $0.renameCategory(name, to: newName) }
            let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
            let count = document.categories.first(where: { $0.name == trimmed })?.snippets.count ?? 0
            return success(json: json, command: "category rename",
                           result: ["category": ["name": trimmed, "snippets": count] as [String: Any], "previousName": name],
                           human: "Renamed “\(name)” to “\(trimmed)”.")
        case "remove", "rm", "delete":
            let withSnippets = parser.flag("--with-snippets")
            let confirmed = parser.flag("--yes") || parser.flag("-y")
            let name = try parser.positional("NAME")
            try parser.finish()
            guard confirmed else { throw CLIError.usage("category remove deletes “\(name)”. Add --yes to confirm.") }
            _ = try storage.mutate { try $0.deleteCategory(name, includingSnippets: withSnippets) }
            return success(json: json, command: "category remove", result: ["removed": ["name": name]],
                           human: "Removed the category “\(name)”.")
        default:
            throw CLIError.usage("Unknown category command “\(sub)”. Use list, show, add, rename or remove.")
        }
    }

    // MARK: - Macros

    private func macroList(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        try parser.finish()
        let document = try storage.read()
        let rows = document.shortcutAssignments.map { assignment -> [String: Any] in
            ["category": assignment.category, "name": assignment.snippet.name, "action": Self.actionName(assignment.snippet.action),
             "shortcut": assignment.shortcut.canonical, "shortcutLabel": assignment.shortcut.display]
        }
        let human = rows.isEmpty ? "No macros. Assign one with: snippet-bar macro set CATEGORY NAME ctrl+opt+1"
            : document.shortcutAssignments.map {
                "\($0.shortcut.display)  \($0.snippet.name) (\($0.category))  [\(Self.actionName($0.snippet.action))]"
            }.joined(separator: "\n")
        return success(json: json, command: "macros", result: ["macros": rows, "count": rows.count], human: human)
    }

    private func macro(_ parser: inout ArgumentParser, json: Bool) throws -> Output {
        let sub = try parser.positional("list|set|clear")
        switch sub {
        case "list": return try macroList(&parser, json: json)
        case "set", "clear":
            let category = try parser.positional("CATEGORY")
            let name = try parser.positional("NAME")
            let shortcut = sub == "set" ? try Self.parseShortcut(parser.positional("KEYS")) : nil
            try parser.finish()
            let document = try storage.mutate { try $0.setShortcut(category: category, name: name, shortcut: shortcut) }
            let snippet = try find(category, name, in: document)
            let human = shortcut.map { "“\(name)” now runs on \($0.display) (\($0.canonical))." } ?? "Cleared the shortcut of “\(name)”."
            return success(json: json, command: "macro \(sub)", result: ["snippet": Self.object(category: category, snippet)],
                           human: human)
        default:
            throw CLIError.usage("Unknown macro command “\(sub)”. Use list, set or clear.")
        }
    }

    // MARK: - Pieces

    private func readBody(_ parser: inout ArgumentParser) throws -> String? {
        let inline = try parser.option("--body")
        let file = try parser.option("--body-file")
        let fromStandardInput = parser.flag("--body-stdin")
        guard [inline != nil, file != nil, fromStandardInput].filter({ $0 }).count <= 1 else {
            throw CLIError.usage("Give the text once: --body, --body-file or --body-stdin.")
        }
        let data: Data
        if let inline { return inline }
        if let file {
            do { data = try readFile(file) } catch { throw CLIError.failed("Could not read \(file): \(error.localizedDescription)") }
        } else if fromStandardInput {
            data = readStandardInput()
        } else {
            return nil
        }
        guard data.count <= SnippetRepository.maximumDocumentBytes, let text = String(data: data, encoding: .utf8) else {
            throw CLIError.refused("The snippet text must be UTF-8 and at most 16 MiB.")
        }
        return text
    }

    func find(_ category: String, _ name: String, in document: SnippetDocument) throws -> SnippetDocument.Snippet {
        guard let snippet = document.snippet(category: category, name: name) else {
            throw CLIError.notFound("There is no snippet “\(name)” in “\(category)”.")
        }
        return snippet
    }

    static func parseShortcut(_ text: String) throws -> SnippetShortcut {
        do { return try SnippetShortcut(parsing: text) } catch {
            throw CLIError.refused(error.localizedDescription)
        }
    }

    static func action(named name: String?, executable: String?, arguments: [String], noArguments: Bool,
                       existing: SnippetDocument.Action?) throws -> SnippetDocument.Action {
        let hasCommandOptions = executable != nil || !arguments.isEmpty || noArguments
        if !arguments.isEmpty && noArguments { throw CLIError.usage("Use --arg or --no-args, not both.") }
        let resolved = name ?? existing.map(actionName) ?? "copy"
        switch resolved {
        case "copy", "paste":
            if hasCommandOptions { throw CLIError.usage("--executable, --arg and --no-args are only for --action execute.") }
            return resolved == "copy" ? .copy : .paste
        case "execute":
            var currentExecutable: String?
            var currentArguments: [String] = []
            if case let .execute(executable, arguments) = existing {
                currentExecutable = executable
                currentArguments = arguments
            }
            guard let finalExecutable = executable ?? currentExecutable else {
                throw CLIError.usage("--action execute needs --executable /absolute/path.")
            }
            let finalArguments = noArguments ? [] : (arguments.isEmpty ? currentArguments : arguments)
            guard SnippetDocument.Action.isSafeCommand(executable: finalExecutable, arguments: finalArguments) else {
                throw CLIError.refused(SnippetMacroError.invalidExecutable.localizedDescription)
            }
            return .execute(executable: finalExecutable, arguments: finalArguments)
        default:
            throw CLIError.usage("--action must be copy, paste or execute.")
        }
    }

    static func actionName(_ action: SnippetDocument.Action) -> String {
        switch action {
        case .copy: "copy"
        case .paste: "paste"
        case .execute: "execute"
        }
    }

    /// `switch` for a switch, else its action (list output).
    static func label(_ snippet: SnippetDocument.Snippet) -> String {
        snippet.kind == .switch ? "switch" : actionName(snippet.action)
    }

    static func object(category: String, _ snippet: SnippetDocument.Snippet) -> [String: Any] {
        var object: [String: Any] = [
            "category": category, "name": snippet.name, "body": snippet.body, "action": actionName(snippet.action),
            "shortcut": snippet.shortcut?.canonical ?? NSNull(), "shortcutLabel": snippet.shortcut?.display ?? NSNull(),
        ]
        // Only switches carry `kind`, so every other object is unchanged.
        if snippet.kind == .switch { object["kind"] = "switch" }
        if case let .execute(executable, arguments) = snippet.action {
            object["executable"] = executable
            object["arguments"] = arguments
        }
        return object
    }

    /// The data folder or the bundled defaults could not be found.
    static func setupFailure(_ message: String, json: Bool) -> Output {
        SnippetCLI(storage: UnavailableStorage()).failure(json: json, command: nil, .failed(message))
    }

    func success(json: Bool, command: String, result: [String: Any], human: String) -> Output {
        guard json else { return Output(stdout: human + "\n") }
        return Output(stdout: Self.encode(["schema": Self.schema, "command": command, "ok": true, "result": result]))
    }

    func failure(json: Bool, command: String?, _ error: CLIError) -> Output {
        guard json else { return Output(stderr: "snippet-bar: \(error.message)\n", exit: error.exit) }
        let object: [String: Any] = [
            "schema": Self.schema, "command": command ?? NSNull(), "ok": false,
            "error": ["code": error.code, "message": error.message, "exit": Int(error.exit.rawValue)],
        ]
        return Output(stdout: Self.encode(object), exit: error.exit)
    }

    private static func encode(_ object: [String: Any]) -> String {
        let data = (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self) + "\n"
    }
}

// MARK: - Errors

struct CLIError: Error, Equatable {
    let code: String
    let message: String
    let exit: SnippetCLI.Exit

    static func usage(_ message: String) -> Self { .init(code: "usage", message: message, exit: .usage) }
    static func notFound(_ message: String) -> Self { .init(code: "not_found", message: message, exit: .notFound) }
    static func refused(_ message: String) -> Self { .init(code: "refused", message: message, exit: .refused) }
    static func failed(_ message: String) -> Self { .init(code: "failed", message: message, exit: .failed) }

    init(code: String, message: String, exit: SnippetCLI.Exit) {
        self.code = code
        self.message = message
        self.exit = exit
    }

    /// Maps the model's and the storage's errors to the CLI's codes.
    init(_ error: any Error) {
        switch error {
        case let error as SnippetMutationError:
            switch error {
            case .snippetNotFound, .categoryNotFound:
                self = .notFound(error.localizedDescription)
            default:
                self.init(code: Self.code(for: error), message: error.localizedDescription, exit: .refused)
            }
        case let error as SnippetRepositoryError where error == .writerBusy || error == .documentChanged:
            self.init(code: "busy", message: "Snippet Bar's snippets kept changing while saving. Nothing was changed; try again.",
                      exit: .busy)
        case is SnippetMacroError:
            self = .refused(error.localizedDescription)
        default:
            self = .failed(error.localizedDescription)
        }
    }

    private static func code(for error: SnippetMutationError) -> String {
        switch error {
        case .tooManySwitches: "too_many_switches"
        case .adminSwitch: "admin_switch"
        case .invalidSwitchCommand: "invalid_switch_command"
        case .switchHasAction: "switch_has_action"
        case .duplicateSnippet: "duplicate_snippet"
        case .duplicateShortcut: "duplicate_shortcut"
        case .unusableShortcut: "unusable_shortcut"
        case .duplicateCategory: "duplicate_category"
        case .categoryNotEmpty: "category_not_empty"
        case .emptyCategory, .emptyName, .emptyBody: "invalid"
        case .snippetNotFound, .categoryNotFound: "not_found"
        }
    }
}

// MARK: - Storage

/// Where the CLI reads and writes. The production one is the app's own
/// `SnippetRepository` (same file, lock and checks); tests use a temp folder.
protocol SnippetCLIStorage {
    func read() throws -> SnippetDocument
    /// Applies `change` to the current document and saves it, retrying when
    /// another writer holds the lock or saved first. Returns the saved document.
    func mutate(_ change: (inout SnippetDocument) throws -> Void) throws -> SnippetDocument
}

private struct UnavailableStorage: SnippetCLIStorage {
    func read() throws -> SnippetDocument { throw CLIError.failed("unavailable") }
    func mutate(_ change: (inout SnippetDocument) throws -> Void) throws -> SnippetDocument { throw CLIError.failed("unavailable") }
}

struct LazyCLIStorage: SnippetCLIStorage {
    let makeStorage: () throws -> RepositoryCLIStorage
    func read() throws -> SnippetDocument { try makeStorage().read() }
    func mutate(_ change: (inout SnippetDocument) throws -> Void) throws -> SnippetDocument {
        try makeStorage().mutate(change)
    }
}

/// Open the exact bundle that provided this helper, never another installed
/// copy resolved by name. Development executables must be in a test bundle.
enum SnippetWindowLauncher {
    static func open(bundleURL: URL = Bundle.main.bundleURL) throws {
        guard bundleURL.pathExtension == "app" else {
            throw CLIError.failed("open needs the helper inside Snippet Bar.app; a standalone development executable has no app bundle.")
        }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [bundleURL.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw CLIError.failed("Could not open this copy of Snippet Bar.") }
    }
}

struct RepositoryCLIStorage: SnippetCLIStorage {
    let repository: SnippetRepository
    var attempts = 8
    var pause: (Int) -> Void = { attempt in usleep(useconds_t(25_000 * (attempt + 1))) }

    func read() throws -> SnippetDocument { try repository.loadForReadOnlyBridge() }

    func mutate(_ change: (inout SnippetDocument) throws -> Void) throws -> SnippetDocument {
        var lastError: any Error = SnippetRepositoryError.writerBusy
        for attempt in 0..<attempts {
            do {
                let original = try repository.load()
                var candidate = original
                try change(&candidate)
                if candidate != original { try repository.save(candidate, replacing: original) }
                return candidate
            } catch let error as SnippetRepositoryError where error == .writerBusy || error == .documentChanged {
                lastError = error
                pause(attempt)
            }
        }
        throw lastError
    }
}

// MARK: - Arguments

/// Options may come before, between or after the positional arguments.
/// Parsed once, left to right: a value option takes the next word whatever it
/// looks like; "--" ends options, so later words are positional, in order.
struct ArgumentParser {
    /// Every option that takes a value, in any command.
    static let valueOptions: Set<String> = ["--body", "--body-file", "--action", "--executable", "--arg",
                                            "--shortcut", "--rename", "--move", "--category", "--kind", "--target"]
    private var positionals: [String] = []
    private var values: [(name: String, value: String)] = []
    private var switches: [String] = []

    init(_ words: [String]) throws {
        var index = 0
        var optionsEnded = false
        while index < words.count {
            let word = words[index]
            index += 1
            if optionsEnded || word == "-" || !word.hasPrefix("-") {
                positionals.append(word)
            } else if word == "--" {
                optionsEnded = true
            } else if Self.valueOptions.contains(word) {
                guard index < words.count else { throw CLIError.usage("\(word) needs a value.") }
                values.append((word, words[index]))
                index += 1
            } else if let equals = word.firstIndex(of: "="), Self.valueOptions.contains(String(word[..<equals])) {
                values.append((String(word[..<equals]), String(word[word.index(after: equals)...])))
            } else {
                switches.append(word)
            }
        }
    }

    mutating func flag(_ name: String) -> Bool {
        guard let index = switches.firstIndex(of: name) else { return false }
        switches.remove(at: index)
        return true
    }

    mutating func option(_ name: String) throws -> String? {
        let values = repeatedOption(name)
        guard values.count <= 1 else { throw CLIError.usage("\(name) can be given only once.") }
        return values.first
    }

    mutating func repeatedOption(_ name: String) -> [String] {
        let found = values.filter { $0.name == name }.map(\.value)
        values.removeAll { $0.name == name }
        return found
    }

    mutating func nextPositional() -> String? {
        positionals.isEmpty ? nil : positionals.removeFirst()
    }

    mutating func positional(_ label: String) throws -> String {
        guard let word = nextPositional() else { throw CLIError.usage("Missing \(label).") }
        return word
    }

    func finish() throws {
        let rest = positionals + values.map(\.name) + switches
        guard rest.isEmpty else { throw CLIError.usage("Unexpected \(rest.map { "“\($0)”" }.joined(separator: " ")).") }
    }
}

// MARK: - Help

extension SnippetCLI {
    static func helpText(for command: String) -> String? {
        #if os(Linux)
        if let text = linuxHelp[command] { return text }
        if command == "open" || command == "quit" { return nil } // no app on Linux
        #endif
        return help[command]
    }

    #if os(Linux)
    static let usage = linuxUsage
    #else
    static let usage = """
    snippet-bar: everything Snippet Bar does, from the command line.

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
      copy CATEGORY NAME [--stdout]      Put its text on the clipboard, or print it with --stdout.
      run CATEGORY NAME --yes            Run an Execute snippet and wait for it (grants control: --yes).
      paste CATEGORY NAME --target BUNDLE_ID --yes
                                         Paste a Paste snippet into that app, through the running app (grants control: --yes).

    Switches (run inside the app, which must be running)
      switches                           List switches and whether they are on.
      switch on CATEGORY NAME --yes      Turn one on: runs its shell command (this grants control: check with the user first).
      switch off CATEGORY NAME           Turn one off.
      switch status [CATEGORY NAME]      Same as switches, or one switch.

    Categories
      categories                         List categories with their snippet counts.
      category show NAME                 List one category's snippets.
      category add NAME                  Add an empty category.
      category rename NAME NEW_NAME      Rename a category.
      category remove NAME --yes [--with-snippets]
                                         Delete a category (an empty one, unless --with-snippets).

    Macros (global shortcuts that run a snippet's action from any app)
      macros                             List assigned shortcuts.
      macro set CATEGORY NAME KEYS       Assign a shortcut, e.g. ctrl+opt+1 or cmd+shift+f5.
      macro clear CATEGORY NAME          Remove a snippet's shortcut.

    Settings and setup
      settings [list]                    The app's settings (theme, accent, CRT sweep, icon, Dock, menu bar).
      settings get|set|reset NAME [VALUE]
                                         Read, change or reset one, e.g. settings set theme standard.
      cli status|install|remove          The ~/.local/bin/snippet-bar link (the app makes it at launch).
      doctor                             What works and what is missing, with the exact fix.
      open                               Show the Dashboard (even with both icons hidden).
      quit --yes                         Quit Snippet Bar (stops its macros and switches until it runs again).
      version                            Print the version.
      help, --help                       This help. <command> --help works too.

    Only you can grant Accessibility (paste needs it): doctor shows where. Everything else the app does is a command.
    --json prints one JSON object: {"schema":"snippet-bar-cli/1","command":…,"ok":true,"result":…}
    or {"ok":false,"error":{"code","message","exit"}}.
    Exit codes: 0 done, 1 failed, 2 usage, 3 busy (try again), 6 not found, 7 refused;
    run exits with the command's own status.
    Names with spaces need quotes: snippet-bar show Git "Recent commits"
    """
    #endif

    static let help: [String: String] = [
        "open": "snippet-bar open [--json]\nLaunch or reopen this copy of Snippet Bar and show its Dashboard. Never runs a snippet.",
        "list": "snippet-bar list [--category NAME] [--json]\nLists every snippet: category, name, action and shortcut. JSON includes each body.",
        "show": "snippet-bar show CATEGORY NAME [--json]\nShows one snippet: action, command (execute only), shortcut and text.",
        "add": """
        snippet-bar add CATEGORY NAME (--body TEXT | --body-file PATH | --body-stdin)
            [--action copy|paste|execute] [--executable /abs/path] [--arg ARG]... [--no-args] [--shortcut KEYS] [--json]
        Adds a snippet. A new category is created when needed. The action defaults to copy.
        execute needs --executable (an absolute path); each --arg is one argument, exactly as given.
        --kind switch adds a switch instead: the text is its shell command (at most 3 switches).
        """,
        "edit": """
        snippet-bar edit CATEGORY NAME [--rename NAME] [--move CATEGORY]
            [--body TEXT | --body-file PATH | --body-stdin] [--action copy|paste|execute]
            [--executable /abs/path] [--arg ARG]... [--no-args] [--shortcut KEYS | --clear-shortcut]
            [--kind text|switch] [--json]
        Changes a snippet. Everything you do not give is kept, including its shortcut.
        --kind turns a text snippet into a switch (its text becomes the shell command) or back, in one save with
        the rest, as the app's editor does: at most 3 switches, no command starting with sudo, and a switch has
        no row action or shortcut, so a snippet that has them needs --action copy and --clear-shortcut too,
        or the change is refused and nothing is saved. A running switch that changes is stopped.
        """,
        "remove": "snippet-bar remove CATEGORY NAME --yes [--json]\nDeletes a snippet. --yes is required.",
        "categories": "snippet-bar categories [--json]\nLists categories with their snippet counts.",
        "category": """
        snippet-bar category list | show NAME | add NAME | rename NAME NEW_NAME | remove NAME --yes [--with-snippets]
        remove deletes an empty category; --with-snippets also deletes the snippets in it.
        """,
        "macros": "snippet-bar macros [--json]\nLists assigned shortcuts.",
        "macro": """
        snippet-bar macro set CATEGORY NAME KEYS | macro clear CATEGORY NAME [--json]
        KEYS: modifiers and a key joined by +, e.g. ctrl+opt+1, cmd+shift+k, f5, ctrl+opt+space.
        Needs ⌘, ⌥ or ⌃ (function keys may stand alone); standard shortcuts such as cmd+c are refused,
        and a shortcut belongs to one snippet at a time. The running app picks the change up by itself.
        """,
        "copy": """
        snippet-bar copy CATEGORY NAME [--stdout] [--json]
        Puts the snippet's text on the clipboard, as the app's Copy does. --stdout prints the text instead,
        exactly, with no newline added. Paste snippets are copied: pasting into another app stays in the app.
        """,
        "run": """
        snippet-bar run CATEGORY NAME --yes [--json]
        Runs an Execute snippet: its executable with its arguments, no shell, with your account's permissions,
        and waits for it. This grants control: check with the user first; --yes is the confirmation (see the
        command with snippet-bar show). Exits with the command's status; with --json its output is discarded
        and result.status holds it.
        """,
        "switch": """
        snippet-bar switch on CATEGORY NAME --yes | switch off CATEGORY NAME | switch status [CATEGORY NAME] [--json]
        Turns a switch on or off in the running Snippet Bar, as its toggle does (switches live and stop with
        the app; docs/SWITCHES.md). Turning one on starts its shell command with your account's permissions:
        this grants control: check with the user first. --yes is the confirmation (see the command with
        snippet-bar show); without it nothing is requested or started. If the app is not running it fails with
        app_not_running and changes nothing: start it with snippet-bar open.
        """,
        "paste": """
        snippet-bar paste CATEGORY NAME --target BUNDLE_ID --yes [--json]
        Types a Paste snippet (its action is paste) into the app with that bundle identifier, for example
        --target com.apple.TextEdit. The running Snippet Bar does it, with the Accessibility you gave it and the
        guards its menu uses: Accessibility on, no Secure Input, and the target app in front (it is brought forward
        first) and not Snippet Bar itself; otherwise nothing is pasted and the reason is printed. It never pastes
        into whatever happens to be in front, so --target is required. Pasting types into another app as you:
        this grants control: check with the user first; --yes is the confirmation. Only you can grant Accessibility
        (snippet-bar doctor shows where). With the app not running it fails with app_not_running.
        """,
        "quit": """
        snippet-bar quit --yes [--json]
        Quits this copy of Snippet Bar, as the menu's Quit does. Its macros and switches stop until it runs again;
        switches left on come back at the next launch. --yes is required. Not running: says so and exits 0.
        """,
        "switches": "snippet-bar switches [--json]\nLists switches: on, off, or off until Snippet Bar runs again and turns it back on.",
        "settings": """
        snippet-bar settings [list] | settings get NAME | settings set NAME VALUE | settings reset NAME [--json]
        The app's Settings › Appearance (macOS app only):
          theme retro|standard, accent app|system, crt-sweep on|off, menu-bar-icon-colour on|off,
          show-in-dock on|off, show-in-menu-bar on|off.
        A running Snippet Bar applies a change by itself. Both icons may be off: snippet-bar open still works.
        """,
        "cli": """
        snippet-bar cli status | cli install | cli remove [--json]
        The link ~/.local/bin/snippet-bar → Snippet Bar.app/Contents/Helpers/snippet-bar (macOS app only).
        Snippet Bar makes it at launch when the path is free, and never touches a file or link that is not its own.
        remove deletes the link and remembers it, so launches leave it removed; install brings it back.
        status also says whether ~/.local/bin is on this shell's PATH.
        """,
        "doctor": """
        snippet-bar doctor [--json]
        Checks the snippets file, the ~/.local/bin link and PATH, whether the app is running and whether it has
        Accessibility (for Paste), or on Linux a clipboard tool, and gives the exact fix for each problem.
        What only you can grant (Accessibility) is named with its place in System Settings. Always exits 0;
        result.healthy is false when something needs fixing.
        """,
    ]
}
