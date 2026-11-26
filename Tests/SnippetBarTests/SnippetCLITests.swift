#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import XCTest
#if os(macOS)
import TicToolsTheme
#endif
@testable import SnippetBar

/// The `snippet-bar` command against a private temp folder (never the real
/// Application Support file), through the same repository and lock as the app.
final class SnippetCLITests: XCTestCase {
    private var root: URL!
    private var repository: SnippetRepository!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "SnippetCLITests-\(UUID().uuidString)")
        let data = root.appending(path: "data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let defaults = root.appending(path: "defaults.json")
        try Data(#"{"Everyday": {"Greeting": "Hello!"}, "Git": {"Status": "git status"}}"#.utf8).write(to: defaults)
        repository = SnippetRepository(userURL: data.appending(path: "snippets.json"), defaultsURL: defaults)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func cli(attempts: Int = 8, stdin: String = "") -> SnippetCLI {
        var cli = SnippetCLI(storage: RepositoryCLIStorage(repository: repository, attempts: attempts, pause: { _ in usleep(2_000) }))
        cli.version = "1.3.0"
        cli.readStandardInput = { Data(stdin.utf8) }
        return cli
    }

    @discardableResult
    private func run(_ arguments: [String], stdin: String = "") -> SnippetCLI.Output { cli(stdin: stdin).run(arguments) }

    private func json(_ arguments: [String]) throws -> [String: Any] {
        let output = run(arguments + ["--json"])
        XCTAssertEqual(output.stderr, "", "JSON mode writes nothing to stderr")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any])
    }

    #if os(macOS)
    func testOpenShowsWindowWithoutReadingOrWritingSnippets() throws {
        var subject = cli()
        var opens = 0
        subject.openWindow = { opens += 1 }
        let output = subject.run(["open", "--json"])
        XCTAssertEqual(output.exit, .ok)
        XCTAssertEqual(opens, 1)
        let envelope = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(envelope["command"] as? String, "open")
        XCTAssertFalse(FileManager.default.fileExists(atPath: repository.userURL.path))
        XCTAssertEqual(subject.run(["open", "unexpected"]).exit, .usage)
        XCTAssertEqual(subject.run(["open", "--body", "text"]).exit, .usage)
        XCTAssertEqual(subject.run(["open", "--help"]).exit, .ok)
        XCTAssertEqual(opens, 1, "help and invalid requests never launch")
        subject.openWindow = { throw CLIError.failed("Launch failed") }
        XCTAssertEqual(subject.run(["open"]).exit, .failed)
    }

    func testCLISharedErrorsStayEnglishUnderFrenchLocale() {
        ThemeLocalization.$languageOverride.withValue("fr") {
            let output = run(["add", "Everyday", "Greeting", "--body", "Unchanged"])
            XCTAssertEqual(output.exit, .refused)
            XCTAssertTrue(output.stderr.contains("already exists"), output.stderr)
            XCTAssertFalse(output.stderr.contains("existe déjà"))
            XCTAssertTrue(run(["show", "Everyday", "Greeting"]).stdout.contains("Hello!"))
        }
    }
    #endif

    func testReadCommandsDoNotCreateTheFile() throws {
        XCTAssertEqual(run(["list"]).exit, .ok)
        XCTAssertEqual(run(["categories"]).exit, .ok)
        XCTAssertEqual(run(["macros"]).exit, .ok)
        XCTAssertFalse(FileManager.default.fileExists(atPath: repository.userURL.path))
    }

    func testJSONEnvelopeForSuccessAndFailure() throws {
        let list = try json(["list"])
        XCTAssertEqual(list["schema"] as? String, "snippet-bar-cli/1")
        XCTAssertEqual(list["ok"] as? Bool, true)
        XCTAssertEqual(list["command"] as? String, "list")
        let result = try XCTUnwrap(list["result"] as? [String: Any])
        XCTAssertEqual(result["count"] as? Int, 2)
        let first = try XCTUnwrap((result["snippets"] as? [[String: Any]])?.first)
        XCTAssertEqual(first["name"] as? String, "Greeting")
        XCTAssertEqual(first["body"] as? String, "Hello!")
        XCTAssertTrue(first["shortcut"] is NSNull)

        let missing = run(["show", "Git", "Nope", "--json"])
        XCTAssertEqual(missing.exit, .notFound)
        let failure = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(missing.stdout.utf8)) as? [String: Any])
        XCTAssertEqual(failure["ok"] as? Bool, false)
        let error = try XCTUnwrap(failure["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? String, "not_found")
        XCTAssertEqual(error["exit"] as? Int, 6)
        XCTAssertNil(failure["result"])
    }

    func testAddShowEditRemoveSnippets() throws {
        XCTAssertEqual(run(["add", "Work", "Sign-off", "--body", "Thanks,\nAlex", "--shortcut", "ctrl+opt+s"]).exit, .ok)
        // Options may come first, and a body can come from stdin.
        XCTAssertEqual(run(["add", "--body-stdin", "--action", "paste", "Work", "Address"], stdin: "1 Main St").exit, .ok)
        let shown = try XCTUnwrap(try json(["show", "Work", "Sign-off"])["result"] as? [String: Any])
        let snippet = try XCTUnwrap(shown["snippet"] as? [String: Any])
        XCTAssertEqual(snippet["body"] as? String, "Thanks,\nAlex")
        XCTAssertEqual(snippet["shortcut"] as? String, "ctrl+opt+s")
        XCTAssertEqual(snippet["shortcutLabel"] as? String, "⌃⌥S")
        XCTAssertEqual(try repository.load().snippet(category: "Work", name: "Address")?.action, .paste)

        XCTAssertEqual(run(["edit", "Work", "Sign-off", "--rename", "Signature", "--move", "Mail",
                            "--action", "execute", "--executable", "/usr/bin/printf", "--arg", "two words", "--arg", ""]).exit, .ok)
        let edited = try XCTUnwrap(try repository.load().snippet(category: "Mail", name: "Signature"))
        XCTAssertEqual(edited.body, "Thanks,\nAlex", "the body is kept when not given")
        XCTAssertEqual(edited.shortcut?.canonical, "ctrl+opt+s", "the shortcut is kept when not given")
        XCTAssertEqual(edited.action, .execute(executable: "/usr/bin/printf", arguments: ["two words", ""]))
        XCTAssertNil(try repository.load().categories.first(where: { $0.name == "Work" })?.snippets.first(where: { $0.name == "Sign-off" }))

        XCTAssertEqual(run(["edit", "Mail", "Signature", "--body", "Cheers"]).exit, .ok)
        XCTAssertEqual(try repository.load().snippet(category: "Mail", name: "Signature")?.action,
                       .execute(executable: "/usr/bin/printf", arguments: ["two words", ""]), "execute stays execute with its argv")
        XCTAssertEqual(run(["edit", "Mail", "Signature", "--clear-shortcut", "--action", "copy"]).exit, .ok)
        XCTAssertNil(try repository.load().snippet(category: "Mail", name: "Signature")?.shortcut)

        XCTAssertEqual(run(["remove", "Mail", "Signature"]).exit, .usage, "remove needs --yes")
        XCTAssertNotNil(try repository.load().snippet(category: "Mail", name: "Signature"))
        XCTAssertEqual(run(["remove", "Mail", "Signature", "--yes"]).exit, .ok)
        XCTAssertNil(try repository.load().snippet(category: "Mail", name: "Signature"))
    }

    // MARK: edit --kind (the app editor's Text ↔ Switch)

    private func errorCode(_ arguments: [String]) throws -> (exit: SnippetCLI.Exit, code: String?, message: String) {
        let output = run(arguments + ["--json"])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any])
        let error = object["error"] as? [String: Any]
        return (output.exit, error?["code"] as? String, error?["message"] as? String ?? "")
    }

    func testEditKindTurnsATextSnippetIntoASwitchAndBackInOneSave() throws {
        // Text → Switch: the text becomes the command; it is then listed as a switch.
        XCTAssertEqual(run(["add", "Tools", "Awake", "--body", "sleep 300"]).exit, .ok)
        let converted = try XCTUnwrap(try json(["edit", "Tools", "Awake", "--kind", "switch"])["result"] as? [String: Any])
        XCTAssertEqual((converted["snippet"] as? [String: Any])?["kind"] as? String, "switch")
        var saved = try XCTUnwrap(try repository.load().snippet(category: "Tools", name: "Awake"))
        XCTAssertEqual(saved.kind, .switch)
        XCTAssertEqual(saved.body, "sleep 300")
        XCTAssertEqual(saved.action, .copy)
        XCTAssertNil(saved.shortcut)
        XCTAssertEqual(try repository.load().switchCount, 1)
        XCTAssertTrue(run(["list", "--category", "Tools"]).stdout.contains("Awake  [switch]"))

        // Switch → Text: kept as text with the same words; a row action may come with it.
        XCTAssertEqual(run(["edit", "Tools", "Awake", "--kind", "text", "--action", "paste"]).exit, .ok)
        saved = try XCTUnwrap(try repository.load().snippet(category: "Tools", name: "Awake"))
        XCTAssertEqual(saved.kind, .text)
        XCTAssertEqual(saved.body, "sleep 300")
        XCTAssertEqual(saved.action, .paste)
        XCTAssertEqual(try repository.load().switchCount, 0)
        let shown = try XCTUnwrap((try json(["show", "Tools", "Awake"])["result"] as? [String: Any])?["snippet"] as? [String: Any])
        XCTAssertNil(shown["kind"], "only switches carry kind")

        // Kind together with the rest is one atomic change: new command, new name, new category, a shortcut that is cleared.
        XCTAssertEqual(run(["edit", "Tools", "Awake", "--kind", "switch", "--action", "copy", "--clear-shortcut",
                            "--body", "sleep 400", "--rename", "Stay up", "--move", "Mac"]).exit, .ok)
        saved = try XCTUnwrap(try repository.load().snippet(category: "Mac", name: "Stay up"))
        XCTAssertEqual(saved.kind, .switch)
        XCTAssertEqual(saved.action, .copy)
        XCTAssertEqual(saved.body, "sleep 400")
        XCTAssertNil(try repository.load().snippet(category: "Tools", name: "Awake"))
        // Naming the kind it already is changes nothing.
        let before = try repository.load()
        XCTAssertEqual(run(["edit", "Mac", "Stay up", "--kind", "switch"]).exit, .ok)
        XCTAssertEqual(try repository.load(), before)
    }

    func testEditKindRefusedConversionsSaveNothing() throws {
        XCTAssertEqual(run(["add", "Tools", "Keyed", "--body", "echo hi", "--shortcut", "ctrl+opt+7"]).exit, .ok)
        XCTAssertEqual(run(["add", "Tools", "Pasted", "--body", "echo hi", "--action", "paste"]).exit, .ok)
        XCTAssertEqual(run(["add", "Tools", "Runs", "--body", "x", "--action", "execute", "--executable", "/usr/bin/true"]).exit, .ok)
        XCTAssertEqual(run(["add", "Tools", "Root", "--body", "sudo true"]).exit, .ok)
        XCTAssertEqual(run(["add", "Tools", "Plain", "--body", "sleep 1"]).exit, .ok)
        let before = try repository.load()

        // A switch has no row action or shortcut: what a snippet has is never dropped unasked.
        for name in ["Keyed", "Pasted", "Runs"] {
            let refused = try errorCode(["edit", "Tools", name, "--kind", "switch"])
            XCTAssertEqual(refused.exit, .refused, name)
            XCTAssertEqual(refused.code, "switch_has_action", name)
            XCTAssertTrue(refused.message.contains("--clear-shortcut"), refused.message)
        }
        XCTAssertEqual(try errorCode(["edit", "Tools", "Plain", "--kind", "switch", "--shortcut", "ctrl+opt+8"]).code, "switch_has_action")
        XCTAssertEqual(try errorCode(["edit", "Tools", "Plain", "--kind", "switch", "--action", "paste"]).code, "switch_has_action")
        // The command rules of a switch.
        XCTAssertEqual(try errorCode(["edit", "Tools", "Root", "--kind", "switch"]).code, "admin_switch")
        XCTAssertEqual(try errorCode(["edit", "Tools", "Plain", "--kind", "switch", "--body", "sudo true"]).code, "admin_switch")
        XCTAssertEqual(try errorCode(["edit", "Tools", "Plain", "--kind", "switch", "--body", "a\u{0}b"]).code, "invalid_switch_command")
        // Not a kind.
        XCTAssertEqual(run(["edit", "Tools", "Plain", "--kind", "bogus"]).exit, .usage)
        XCTAssertEqual(run(["edit", "Tools", "Nope", "--kind", "switch"]).exit, .notFound)
        XCTAssertEqual(try repository.load(), before, "every refused conversion saved nothing")

        // Converting everything that blocks it, in the same call, works.
        XCTAssertEqual(run(["edit", "Tools", "Keyed", "--kind", "switch", "--clear-shortcut"]).exit, .ok)
        XCTAssertEqual(run(["edit", "Tools", "Pasted", "--kind", "switch", "--action", "copy"]).exit, .ok)
        XCTAssertEqual(run(["edit", "Tools", "Runs", "--kind", "switch", "--action", "copy"]).exit, .ok)
        XCTAssertEqual(try repository.load().switchCount, 3)
    }

    func testEditKindKeepsTheLimitOfThreeSwitches() throws {
        for index in 1...3 { XCTAssertEqual(run(["add", "Tools", "S\(index)", "--kind", "switch", "--body", "sleep \(index)"]).exit, .ok) }
        XCTAssertEqual(run(["add", "Tools", "Text", "--body", "sleep 9"]).exit, .ok)
        let before = try repository.load()
        XCTAssertEqual(try errorCode(["edit", "Tools", "Text", "--kind", "switch"]).code, "too_many_switches")
        XCTAssertEqual(try repository.load(), before)
        // A switch may still be edited, and freeing a place lets the text one become a switch.
        XCTAssertEqual(run(["edit", "Tools", "S1", "--kind", "switch", "--body", "sleep 11"]).exit, .ok)
        XCTAssertEqual(run(["edit", "Tools", "S2", "--kind", "text"]).exit, .ok)
        XCTAssertEqual(run(["edit", "Tools", "Text", "--kind", "switch"]).exit, .ok)
        XCTAssertEqual(try repository.load().switchCount, 3)
    }

    func testEditKindStopsTheAppsRunningSwitchViaTheSavedChange() throws {
        // The saved snippet no longer equals the running one, which is exactly what
        // the app (willChange) and Linux (reconcile) stop a running switch for.
        XCTAssertEqual(run(["add", "Tools", "Awake", "--kind", "switch", "--body", "sleep 300"]).exit, .ok)
        let running = try XCTUnwrap(try repository.load().snippet(category: "Tools", name: "Awake"))
        XCTAssertEqual(run(["edit", "Tools", "Awake", "--kind", "text"]).exit, .ok)
        XCTAssertNotEqual(try repository.load().snippet(category: "Tools", name: "Awake"), running)
    }

    func testEditHelpDocumentsKind() {
        for text in [run(["edit", "--help"]).stdout, run(["--help"]).stdout] {
            XCTAssertTrue(text.contains("--kind text|switch"), text)
        }
        XCTAssertTrue(run(["edit", "--help"]).stdout.contains("--clear-shortcut"))
    }

    func testValidationErrorsUseTheirExitCodesAndChangeNothing() throws {
        XCTAssertEqual(run(["add", "Git", "Status", "--body", "dup"]).exit, .refused)
        XCTAssertEqual(run(["add", "Git", "Empty", "--body", ""]).exit, .refused)
        XCTAssertEqual(run(["add", "Git", "NoBody"]).exit, .usage)
        XCTAssertEqual(run(["add", "Git", "Run", "--body", "x", "--action", "execute"]).exit, .usage)
        XCTAssertEqual(run(["add", "Git", "Run", "--body", "x", "--action", "execute", "--executable", "relative"]).exit, .refused)
        XCTAssertEqual(run(["add", "Git", "Arg", "--body", "x", "--arg", "a"]).exit, .usage)
        XCTAssertEqual(run(["add", "Git", "Twice", "--body", "x", "--body", "y"]).exit, .usage)
        XCTAssertEqual(run(["frobnicate"]).exit, .usage)
        XCTAssertEqual(run(["list", "--category", "Nope"]).exit, .notFound)
        XCTAssertEqual(run(["show", "Git"]).exit, .usage)
        XCTAssertEqual(run(["list", "extra"]).exit, .usage)
        XCTAssertEqual(try repository.load().categories.flatMap(\.snippets).map(\.name), ["Greeting", "Status"])
    }

    func testMacrosSetClearListAndConflicts() throws {
        XCTAssertEqual(run(["macro", "set", "Everyday", "Greeting", "ctrl+opt+1"]).exit, .ok)
        let duplicate = run(["macro", "set", "Git", "Status", "⌃⌥1"])
        XCTAssertEqual(duplicate.exit, .refused)
        XCTAssertTrue(duplicate.stderr.contains("Greeting"), duplicate.stderr)
        XCTAssertEqual(run(["macro", "set", "Git", "Status", "cmd+c"]).exit, .refused)
        XCTAssertEqual(run(["macro", "set", "Git", "Status", "k"]).exit, .refused)
        XCTAssertEqual(run(["macro", "set", "Git", "Status", "ctrl+banana"]).exit, .refused)
        XCTAssertEqual(run(["macro", "set", "Git", "Nope", "ctrl+opt+2"]).exit, .notFound)
        let failure = try json(["macro", "set", "Git", "Status", "ctrl+opt+1"])
        XCTAssertEqual((failure["error"] as? [String: Any])?["code"] as? String, "duplicate_shortcut")

        let macros = try XCTUnwrap(try json(["macros"])["result"] as? [String: Any])
        XCTAssertEqual((macros["macros"] as? [[String: Any]])?.map { $0["shortcut"] as? String }, ["ctrl+opt+1"])
        XCTAssertEqual(run(["macro", "clear", "Everyday", "Greeting"]).exit, .ok)
        XCTAssertTrue(try repository.load().shortcutAssignments.isEmpty)
    }

    func testCategoryCommands() throws {
        XCTAssertEqual(run(["category", "add", "Empty"]).exit, .ok)
        XCTAssertEqual(run(["category", "add", "Empty"]).exit, .refused)
        XCTAssertEqual(run(["category", "rename", "Git", "Source control"]).exit, .ok)
        XCTAssertEqual(try repository.load().snippet(category: "Source control", name: "Status")?.body, "git status")
        let shown = try XCTUnwrap(try json(["category", "show", "Source control"])["result"] as? [String: Any])
        XCTAssertEqual(((shown["category"] as? [String: Any])?["snippets"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual(run(["category", "remove", "Source control", "--yes"]).exit, .refused, "non-empty needs --with-snippets")
        XCTAssertEqual(run(["category", "remove", "Source control"]).exit, .usage, "needs --yes")
        XCTAssertEqual(run(["category", "remove", "Source control", "--yes", "--with-snippets"]).exit, .ok)
        XCTAssertEqual(run(["category", "remove", "Empty", "--yes"]).exit, .ok)
        let categories = try XCTUnwrap(try json(["categories"])["result"] as? [String: Any])
        XCTAssertEqual((categories["categories"] as? [[String: Any]])?.map { $0["name"] as? String }, ["Everyday"])
        XCTAssertEqual(run(["category", "frob"]).exit, .usage)
    }

    func testArgumentsParseInOrderAndOptionValuesAreNeverSwitches() throws {
        // A name starting with a dash goes after "--"; order is kept.
        XCTAssertEqual(run(["add", "--body", "t", "--", "-dash category", "-dash name"]).exit, .ok)
        XCTAssertEqual(try repository.load().snippet(category: "-dash category", name: "-dash name")?.body, "t")
        XCTAssertEqual(run(["add", "Git", "--body", "x", "--", "-x"]).exit, .ok)
        XCTAssertNotNil(try repository.load().snippet(category: "Git", name: "-x"))
        // Values that look like global switches stay values.
        XCTAssertEqual(run(["add", "Tools", "du", "--action", "execute", "--executable", "/usr/bin/du", "--arg", "-h", "--arg", "--json", "--body", "--help"]).exit, .ok)
        let du = try XCTUnwrap(try repository.load().snippet(category: "Tools", name: "du"))
        XCTAssertEqual(du.action, .execute(executable: "/usr/bin/du", arguments: ["-h", "--json"]))
        XCTAssertEqual(du.body, "--help")
        XCTAssertEqual(run(["edit", "Tools", "du", "--body=--move"]).exit, .ok)
        XCTAssertEqual(try repository.load().snippet(category: "Tools", name: "du")?.body, "--move")
        XCTAssertEqual(run(["add", "Git", "x", "--body"]).exit, .usage, "a value option at the end needs its value")
        XCTAssertEqual(run(["list", "--frob"]).exit, .usage, "unknown switches are refused")
        XCTAssertEqual(run(["list", "--body", "x"]).exit, .usage, "an option the command does not take is refused")
    }

    func testHelpAndVersionNeedNoData() throws {
        XCTAssertTrue(run(["--help"]).stdout.contains("macro set CATEGORY NAME KEYS"))
        XCTAssertTrue(run([]).stdout.contains("Usage: snippet-bar"))
        XCTAssertTrue(run(["macro", "--help"]).stdout.contains("ctrl+opt+1"))
        XCTAssertEqual(run(["--version"]).stdout, "snippet-bar 1.3.0\n")
        let version = try XCTUnwrap(try json(["version"])["result"] as? [String: Any])
        XCTAssertEqual(version["version"] as? String, "1.3.0")
        XCTAssertFalse(FileManager.default.fileExists(atPath: repository.userURL.path))
    }

    #if os(macOS)
    /// #21: copy and run are commands on macOS too; run needs --yes. The
    /// pasteboard and the process are injected, never the real ones.
    func testCopyAndRunOnMacUseTheirEffectsAndRunNeedsYes() throws {
        XCTAssertEqual(run(["add", "Tools", "Echo", "--body", "x", "--action", "execute", "--executable", "/bin/echo", "--arg", "hi"]).exit, .ok)
        var subject = cli()
        var copied: [String] = []
        var executed: [[String]] = []
        subject.mac.writeClipboard = { copied.append($0) }
        subject.mac.execute = { executable, arguments, _ in executed.append([executable] + arguments); return 4 }

        let copy = subject.run(["copy", "Git", "Status", "--json"])
        XCTAssertEqual(copy.exit, .ok, copy.stdout)
        XCTAssertEqual(copied, ["git status"])
        XCTAssertEqual(subject.run(["copy", "Git", "Status", "--stdout"]).stdout, "git status")

        let refused = subject.run(["run", "Tools", "Echo"])
        XCTAssertEqual(refused.exit, .usage)
        XCTAssertTrue(refused.stderr.contains("--yes"))
        XCTAssertTrue(executed.isEmpty, "nothing runs without --yes")
        XCTAssertEqual(subject.run(["run", "Git", "Status", "--yes"]).exit, .refused, "only Execute snippets run")

        let ran = subject.run(["run", "Tools", "Echo", "--yes"])
        XCTAssertEqual(ran.commandStatus, 4, "the command's own exit status")
        XCTAssertEqual(executed, [["/bin/echo", "hi"]])
    }
    #endif

    func testAWriterHoldingTheLockMakesTheCLIReportBusyAndChangeNothing() throws {
        XCTAssertEqual(run(["category", "add", "Seed"]).exit, .ok)
        let before = try Data(contentsOf: repository.userURL)
        let directory = open(repository.userURL.deletingLastPathComponent().path, O_RDONLY | O_DIRECTORY)
        XCTAssertGreaterThanOrEqual(directory, 0)
        XCTAssertEqual(flock(directory, LOCK_EX), 0) // the app or bridge saving right now
        let busy = cli(attempts: 3).run(["add", "Seed", "x", "--body", "y", "--json"])
        XCTAssertEqual(busy.exit, .busy)
        XCTAssertTrue(busy.stdout.contains(#""code":"busy""#))
        XCTAssertEqual(try Data(contentsOf: repository.userURL), before)
        flock(directory, LOCK_UN)
        close(directory)
        XCTAssertEqual(cli().run(["add", "Seed", "x", "--body", "y"]).exit, .ok)
    }

    func testConcurrentWritersNeverLoseEachOthersSnippets() throws {
        XCTAssertEqual(run(["category", "add", "Race"]).exit, .ok)
        let repository = self.repository!
        DispatchQueue.concurrentPerform(iterations: 4) { worker in
            var cli = SnippetCLI(storage: RepositoryCLIStorage(repository: repository, attempts: 200,
                                                               pause: { _ in usleep(useconds_t.random(in: 500...3_000)) }))
            cli.version = "test"
            for index in 0..<8 {
                let output = cli.run(["add", "Race", "w\(worker)-\(index)", "--body", "b"])
                XCTAssertEqual(output.exit, .ok, output.stderr)
            }
        }
        XCTAssertEqual(try repository.load().categories.first(where: { $0.name == "Race" })?.snippets.count, 32)
    }
}
