import Foundation
import Glibc
import XCTest
@testable import SnippetBar

/// Linux-only commands (copy, run, --kind switch, help) and the data folder,
/// against a private temp folder and fake clipboard tools on PATH. Never the
/// user's snippets file or real clipboard.
final class LinuxCLITests: XCTestCase {
    private var root: URL!
    private var repository: SnippetRepository!
    private var bin: URL!
    private var log: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "LinuxCLITests-\(UUID().uuidString)")
        let data = root.appending(path: "data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        bin = root.appending(path: "bin")
        try FileManager.default.createDirectory(at: bin, withIntermediateDirectories: true)
        log = root.appending(path: "clipboard.log")
        let file = data.appending(path: "snippets.json")
        repository = SnippetRepository(userURL: file, defaultsURL: file, builtInDefaults: LinuxCommands.starterDocument)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    /// A fake clipboard tool: records its name, arguments and exact stdin.
    private func fakeTool(_ name: String, exit status: Int = 0) throws {
        let script = """
        #!/bin/sh
        { printf '%s' "\(name)"; for a in "$@"; do printf ' [%s]' "$a"; done; printf '\\n'; } > "\(log.path).args"
        /bin/cat > "\(log.path)"
        exit \(status)
        """
        let url = bin.appending(path: name)
        try Data(script.utf8).write(to: url)
        XCTAssertEqual(chmod(url.path, 0o755), 0)
    }

    private func cli(environment: [String: String]? = nil) -> SnippetCLI {
        var cli = SnippetCLI(storage: RepositoryCLIStorage(repository: repository, attempts: 3, pause: { _ in }))
        cli.version = "1.3.0"
        cli.linux.environment = environment ?? ["PATH": bin.path, "WAYLAND_DISPLAY": "wayland-test", "DISPLAY": ":99"]
        return cli
    }

    @discardableResult
    private func run(_ arguments: [String], environment: [String: String]? = nil) -> SnippetCLI.Output {
        cli(environment: environment).run(arguments)
    }

    private func json(_ output: SnippetCLI.Output) throws -> [String: Any] {
        XCTAssertEqual(output.stderr, "")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any])
    }

    // MARK: Data folder

    func testDataFolderFollowsOverrideThenXDGThenHome() throws {
        let manager = FileManager.default
        func folder(_ environment: [String: String]) throws -> String {
            try SnippetDataLocation.directory(environment: environment, fileManager: manager).path
        }
        XCTAssertEqual(try folder(["SNIPPETBAR_DATA_DIRECTORY": "/t/override", "XDG_DATA_HOME": "/t/xdg", "HOME": "/t/house"]), "/t/override")
        XCTAssertEqual(try folder(["XDG_DATA_HOME": "/t/xdg", "HOME": "/t/house"]), "/t/xdg/snippet-bar")
        XCTAssertEqual(try folder(["XDG_DATA_HOME": "relative/xdg", "HOME": "/t/house"]), "/t/house/.local/share/snippet-bar",
                       "a relative XDG_DATA_HOME is ignored, as the XDG spec says")
        XCTAssertEqual(try folder(["SNIPPETBAR_DATA_DIRECTORY": "", "HOME": "/t/house"]), "/t/house/.local/share/snippet-bar")
        XCTAssertThrowsError(try folder([:]))
    }

    func testNewFileStartsEmptyAndMarkedMigrated() throws {
        XCTAssertEqual(run(["list"]).stdout, "No snippets.\n")
        XCTAssertFalse(FileManager.default.fileExists(atPath: repository.userURL.path), "reading never creates the file")
        XCTAssertEqual(run(["add", "Everyday", "Greeting", "--body", "Hello!"]).exit, .ok)
        let document = try repository.load()
        XCTAssertTrue(document.switchMigrationCompleted, "the Mac app must not add Keep Mac Awake to a Linux file")
        XCTAssertEqual(document.categories.map(\.name), ["Everyday"])
        var info = stat()
        XCTAssertEqual(stat(repository.userURL.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600)
    }

    func testLinuxMessagesSubstituteArgumentsInOrder() {
        XCTAssertEqual(L("“%@” already exists in %@.", "A", "B"), "“A” already exists in B.")
        XCTAssertEqual(L("%@ and %@", 1), "1 and %@")
        XCTAssertEqual(L("no arguments"), "no arguments")
    }

    // MARK: Clipboard tool choice

    func testClipboardToolPrefersWaylandThenXclipThenXsel() throws {
        for name in ["wl-copy", "xclip", "xsel"] { try fakeTool(name) }
        let path = ["PATH": "relative/bin:" + bin.path]
        XCTAssertEqual(LinuxClipboard.tool(environment: path.merging(["WAYLAND_DISPLAY": "w", "DISPLAY": ":1"]) { a, _ in a })?.name, "wl-copy")
        let x11 = LinuxClipboard.tool(environment: path.merging(["DISPLAY": ":1"]) { a, _ in a })
        XCTAssertEqual(x11, .init(name: "xclip", path: bin.appending(path: "xclip").path, arguments: ["-selection", "clipboard"]),
                       "no Wayland display: X11")
        try FileManager.default.removeItem(at: bin.appending(path: "xclip"))
        XCTAssertEqual(LinuxClipboard.tool(environment: path.merging(["DISPLAY": ":1"]) { a, _ in a })?.arguments, ["-b", "-i"])
        XCTAssertEqual(LinuxClipboard.tool(environment: path.merging(["WAYLAND_DISPLAY": "w"]) { a, _ in a })?.name, "wl-copy")
        XCTAssertNil(LinuxClipboard.tool(environment: path), "headless: no display, no tool")
        XCTAssertNil(LinuxClipboard.tool(environment: ["PATH": "relative/bin", "DISPLAY": ":1", "WAYLAND_DISPLAY": "w"]),
                     "relative PATH entries are never searched")
        try FileManager.default.removeItem(at: bin.appending(path: "wl-copy"))
        XCTAssertEqual(LinuxClipboard.tool(environment: path.merging(["WAYLAND_DISPLAY": "w", "DISPLAY": ":1"]) { a, _ in a })?.name, "xsel")
    }

    func testCopyPipesTheExactTextToTheChosenTool() throws {
        try fakeTool("wl-copy")
        try fakeTool("xclip")
        let body = "Thanks,\nAlex — ✓ \"quoted\" $HOME `x`\n"
        XCTAssertEqual(run(["add", "Mail", "Sign-off", "--body", body]).exit, .ok)
        let output = run(["copy", "Mail", "Sign-off"])
        XCTAssertEqual(output.exit, .ok, output.stderr)
        XCTAssertEqual(output.stdout, "Copied “Sign-off” (wl-copy).\n")
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), body)
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: log.path + ".args"), encoding: .utf8), "wl-copy\n")

        let x11 = try json(run(["copy", "Mail", "Sign-off", "--json"], environment: ["PATH": bin.path, "DISPLAY": ":5"]))
        XCTAssertEqual((x11["result"] as? [String: Any])?["clipboard"] as? String, "xclip")
        XCTAssertEqual(try String(contentsOf: URL(fileURLWithPath: log.path + ".args"), encoding: .utf8), "xclip [-selection] [clipboard]\n")
    }

    func testCopyWithoutAClipboardFailsClearlyAndStdoutPrintsTheText() throws {
        XCTAssertEqual(run(["add", "Everyday", "Greeting", "--body", "Hello!\n"]).exit, .ok)
        let headless = ["PATH": bin.path]
        let failed = run(["copy", "Everyday", "Greeting"], environment: headless)
        XCTAssertEqual(failed.exit, .failed)
        XCTAssertTrue(failed.stderr.contains("No clipboard") && failed.stderr.contains("--stdout"), failed.stderr)
        let error = try json(run(["copy", "Everyday", "Greeting", "--json"], environment: headless))["error"] as? [String: Any]
        XCTAssertEqual(error?["code"] as? String, "no_clipboard")
        XCTAssertEqual(error?["exit"] as? Int, 1)

        let printed = run(["copy", "Everyday", "Greeting", "--stdout"], environment: headless)
        XCTAssertEqual(printed.exit, .ok)
        XCTAssertEqual(printed.stdout, "Hello!\n", "exactly the text, no newline added")
        let object = try json(run(["--json", "copy", "--stdout", "Everyday", "Greeting"], environment: headless))
        let result = try XCTUnwrap(object["result"] as? [String: Any])
        XCTAssertEqual((result["snippet"] as? [String: Any])?["body"] as? String, "Hello!\n")
        XCTAssertTrue(result["clipboard"] is NSNull)
        XCTAssertEqual(run(["copy", "Everyday", "Missing"]).exit, .notFound)
    }

    func testAFailingToolIsReported() throws {
        try fakeTool("wl-copy", exit: 4)
        XCTAssertEqual(run(["add", "Everyday", "Greeting", "--body", "Hello!"]).exit, .ok)
        let output = run(["copy", "Everyday", "Greeting"])
        XCTAssertEqual(output.exit, .failed)
        XCTAssertTrue(output.stderr.contains("wl-copy could not set the clipboard (exit 4)"), output.stderr)
    }

    func testPasteIsMacOSOnlyButPasteSnippetsCopy() throws {
        try fakeTool("wl-copy")
        XCTAssertEqual(run(["add", "Everyday", "Paste me", "--body", "text", "--action", "paste"]).exit, .ok)
        XCTAssertEqual(run(["copy", "Everyday", "Paste me"]).exit, .ok)
        XCTAssertEqual(try String(contentsOf: log, encoding: .utf8), "text")
        let paste = run(["paste", "Everyday", "Paste me"])
        XCTAssertEqual(paste.exit, .usage)
        XCTAssertTrue(paste.stderr.contains("macOS-only"), paste.stderr)
        XCTAssertTrue(run(["--help"]).stdout.contains("Pasting into another app needs macOS Accessibility: it is macOS-only."))
        XCTAssertTrue(run(["copy", "--help"]).stdout.contains("pasting into another app is macOS-only"))
        XCTAssertEqual(run(["open"]).exit, .usage, "there is no window to open on Linux")
        XCTAssertFalse(run(["--help"]).stdout.contains("  open "))
    }

    func testQuitHasNoAppToQuitOnLinux() throws {
        let output = run(["quit", "--yes", "--json"])
        XCTAssertEqual(output.exit, .refused)
        XCTAssertEqual((try json(output)["error"] as? [String: Any])?["code"] as? String, "no_app")
        XCTAssertEqual(run(["quit"]).exit, .refused, "there is nothing to confirm either")
    }

    // MARK: Starting a switch grants control (#21)

    func testHelpSaysStartingASwitchGrantsControl() {
        let warning = "grants control: check with the user first"
        for text in [run(["--help"]).stdout, run(["switch", "--help"]).stdout, run(["resume", "--help"]).stdout] {
            XCTAssertTrue(text.contains(warning), text)
            XCTAssertTrue(text.contains("--yes"), text)
        }
        XCTAssertTrue(run(["--help"]).stdout.contains("switch on CATEGORY NAME --yes"))
        XCTAssertTrue(run(["--help"]).stdout.contains("resume --yes"))
    }

    func testSwitchOnAndResumeRefuseWithoutYesBeforeTouchingTheSwitches() throws {
        XCTAssertEqual(run(["add", "Linux", "Awake", "--kind", "switch", "--body", "sleep 100"]).exit, .ok)
        var asked = 0
        var subject = cli()
        subject.linux.switches = { asked += 1; throw CLIError.failed("must not be reached") }
        for arguments in [["switch", "on", "Linux", "Awake"], ["resume"]] {
            let output = subject.run(arguments + ["--json"])
            XCTAssertEqual(output.exit, .usage, arguments.joined(separator: " "))
            let error = try XCTUnwrap(try json(output)["error"] as? [String: Any])
            XCTAssertTrue((error["message"] as? String ?? "").contains("this grants control: check with the user first"))
        }
        XCTAssertEqual(asked, 0, "no switch was started, stopped or even looked at")
        // Confirmed, the same commands do reach the switches.
        XCTAssertEqual(subject.run(["switch", "on", "Linux", "Awake", "--yes"]).exit, .failed)
        XCTAssertEqual(subject.run(["resume", "-y"]).exit, .failed)
        XCTAssertEqual(asked, 2)
        // off is never confirmed: it only stops.
        XCTAssertEqual(subject.run(["switch", "off", "Linux", "Awake"]).exit, .failed)
        XCTAssertEqual(asked, 3)
    }

    // MARK: run

    func testRunNeedsYesRunsArgvWithoutAShellAndPassesTheStatus() throws {
        let out = root.appending(path: "ran.txt")
        let script = #"printf '%s|' "$@" > "$0"; exit 3"#
        XCTAssertEqual(run(["add", "Tools", "Record", "--body", "record arguments", "--action", "execute",
                            "--executable", "/bin/sh", "--arg", "-c", "--arg", script, "--arg", out.path,
                            "--arg", "two words", "--arg", "$HOME"]).exit, .ok)
        let unconfirmed = run(["run", "Tools", "Record"])
        XCTAssertEqual(unconfirmed.exit, .usage)
        XCTAssertTrue(unconfirmed.stderr.contains("Add --yes to confirm") && unconfirmed.stderr.contains("/bin/sh"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path), "nothing runs without --yes")

        let ran = run(["run", "Tools", "Record", "--yes"])
        XCTAssertEqual(ran.commandStatus, 3, "the command's own exit status")
        XCTAssertEqual(try String(contentsOf: out, encoding: .utf8), "two words|$HOME|", "each argument exactly, no expansion")

        try FileManager.default.removeItem(at: out)
        let object = try json(run(["--json", "run", "-y", "Tools", "Record"]))
        XCTAssertEqual((object["result"] as? [String: Any])?["status"] as? Int, 3)
        XCTAssertTrue(FileManager.default.fileExists(atPath: out.path))
    }

    func testRunRefusesCopySnippetsAndSwitches() throws {
        XCTAssertEqual(run(["add", "Everyday", "Greeting", "--body", "Hello!"]).exit, .ok)
        XCTAssertEqual(run(["add", "Linux", "Awake", "--kind", "switch", "--body", "sleep 1"]).exit, .ok)
        var executed = 0
        var subject = cli()
        subject.linux.execute = { _, _, _ in executed += 1; return 0 }
        XCTAssertEqual(subject.run(["run", "Everyday", "Greeting", "--yes"]).exit, .refused)
        let output = subject.run(["run", "Linux", "Awake", "--yes"])
        XCTAssertEqual(output.exit, .refused)
        XCTAssertTrue(output.stderr.contains("switch on"), output.stderr)
        XCTAssertEqual(subject.run(["copy", "Linux", "Awake"]).exit, .refused, "a switch's command is not copied")
        XCTAssertEqual(executed, 0)
    }

    // MARK: --kind switch

    func testAddKindSwitchAndListShowsIt() throws {
        let added = try json(run(["add", "Linux", "Awake", "--kind", "switch", "--body", "sleep 100", "--json"]))
        let snippet = try XCTUnwrap((added["result"] as? [String: Any])?["snippet"] as? [String: Any])
        XCTAssertEqual(snippet["kind"] as? String, "switch")
        XCTAssertEqual(run(["list"]).stdout, "Linux\n  Awake  [switch]\n")
        XCTAssertTrue(run(["show", "Linux", "Awake"]).stdout.contains("Kind: switch"))
        XCTAssertEqual(try repository.load().snippet(category: "Linux", name: "Awake")?.kind, .switch)
        XCTAssertEqual(run(["add", "Linux", "Other", "--kind", "bogus", "--body", "x"]).exit, .usage)
        XCTAssertEqual(run(["add", "Linux", "Root", "--kind", "switch", "--body", "sudo true"]).exit, .refused)
        XCTAssertEqual(run(["add", "Linux", "Keyed", "--kind", "switch", "--body", "true", "--shortcut", "ctrl+opt+1"]).exit, .refused)
        let text = try json(run(["add", "Everyday", "Greeting", "--body", "Hi", "--json"]))
        XCTAssertNil(((text["result"] as? [String: Any])?["snippet"] as? [String: Any])?["kind"], "text snippets are unchanged")
    }
}
