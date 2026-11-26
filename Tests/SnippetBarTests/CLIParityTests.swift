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

/// #21: everything the app lets a person do is a command. The list of app
/// actions (`SnippetCLI.appActions`) against the commands that exist, plus the
/// new commands (settings, switches through the app, doctor), all against a
/// private temp folder and in-memory settings.
final class CLIParityTests: XCTestCase {
    private var root: URL!
    private var data: URL!
    private var repository: SnippetRepository!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("CLIParityTests-\(UUID().uuidString)")
        data = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = data.appendingPathComponent("snippets.json")
        let document = #"{"$snippetBar": {"switchMigration": true}, "Everyday": {"Greeting": "Hello!"}, "Mac": {"Awake": {"body": "sleep 600", "kind": "switch"}}}"#
        repository = SnippetRepository(userURL: file, defaultsURL: file, builtInDefaults: Data(document.utf8))
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    private func cli() -> SnippetCLI {
        var cli = SnippetCLI(storage: RepositoryCLIStorage(repository: repository, attempts: 3, pause: { _ in }))
        cli.version = "1.3.0"
        cli.dataFilePath = data.appendingPathComponent("snippets.json").path
        return cli
    }

    private func json(_ output: SnippetCLI.Output) throws -> [String: Any] {
        XCTAssertEqual(output.stderr, "")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any])
    }

    // MARK: Parity

    /// Only what macOS reserves for a person may lack a command, and that is a
    /// closed list: no free-text excuse, so Paste and Quit cannot be excluded.
    func testOnlyReservedPermissionGrantsMayLackACommand() {
        for action in SnippetCLI.appActions {
            XCTAssertTrue(!action.commands.isEmpty || action.reserved != nil, action.action)
        }
        let reserved = SnippetCLI.appActions.filter { $0.reserved != nil }
        XCTAssertEqual(reserved.map(\.action), ["Grant Accessibility"], "granting a permission is the only reserved action")
        XCTAssertEqual(reserved.first?.reserved, .grantingAccessibility)
        XCTAssertEqual(reserved.first?.commands, ["doctor"], "doctor still names where to grant it")
        XCTAssertEqual(AppAction.ReservedForPerson.allCases, [.grantingAccessibility])
    }

    func testPasteAndQuitAreCommandsNotExclusions() throws {
        for (needle, command) in [("Paste a snippet", "paste"), ("Quit", "quit")] {
            let action = try XCTUnwrap(SnippetCLI.appActions.first { $0.action.hasPrefix(needle) }, needle)
            XCTAssertEqual(action.commands, [command])
            XCTAssertNil(action.reserved)
        }
        let edit = try XCTUnwrap(SnippetCLI.appActions.first { $0.commands == ["edit"] })
        XCTAssertTrue(edit.action.contains("kind"), "editing the kind is part of editing")
    }

    func testEveryListedCommandExistsAndIsInTheUsage() {
        #if os(Linux)
        let skipped: Set = ["open", "paste", "quit"] // no window or app on Linux
        #else
        let skipped: Set<String> = []
        #endif
        for action in SnippetCLI.appActions {
            for command in action.commands {
                let word = String(command.split(separator: " ")[0])
                guard !skipped.contains(word) else { continue }
                XCTAssertNotNil(SnippetCLI.helpText(for: word), "\(command) has help (\(action.action))")
                let output = cli().run([word, "--help"])
                XCTAssertEqual(output.exit, .ok, command)
                // The usage has a line for the command naming each of its words.
                let words = command.split(separator: " ").map(String.init)
                let lines = SnippetCLI.usage.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                    .filter { $0.hasPrefix(word + " ") || $0 == word || $0.hasPrefix(word + ",") }
                XCTAssertTrue(words.dropFirst().allSatisfy { sub in lines.contains { $0.contains(sub) } } && !lines.isEmpty,
                              "the usage lists \(command)")
            }
        }
    }

    func testUnknownCommandsAreStillRefused() {
        XCTAssertEqual(cli().run(["frobnicate"]).exit, .usage, "the parity check above would pass for anything otherwise")
        XCTAssertNil(SnippetCLI.helpText(for: "frobnicate"))
    }

    #if os(macOS)
    /// Every Settings page is covered, and the settings the command names are
    /// the keys, values and defaults the app itself uses.
    func testSettingsPagesAndKeysMatchTheApp() throws {
        let covered = Set(SnippetCLI.appActions.compactMap(\.settingsPage))
        XCTAssertEqual(covered, Set(SettingsPage.allCases.map(\.rawValue)))
        func setting(_ name: String) throws -> CLISetting { try CLISetting.named(name) }
        XCTAssertEqual(try setting("theme").defaultsKey, VisualTheme.defaultsKey)
        XCTAssertEqual(try setting("theme").defaultValue as? String, VisualTheme.defaultTheme.rawValue)
        guard case let .choice(themes, _) = try setting("theme").kind else { return XCTFail() }
        XCTAssertEqual(Set(themes), Set(VisualTheme.allCases.map(\.rawValue)))
        XCTAssertEqual(try setting("accent").defaultsKey, AccentChoice.defaultsKey)
        XCTAssertEqual(try setting("accent").defaultValue as? String, AccentChoice.defaultChoice.rawValue)
        guard case let .choice(accents, _) = try setting("accent").kind else { return XCTFail() }
        XCTAssertEqual(Set(accents), Set(AccentChoice.allCases.map(\.rawValue)))
        XCTAssertEqual(try setting("crt-sweep").defaultsKey, ThemePreferences.sweepDefaultsKey)
        XCTAssertEqual(try setting("crt-sweep").defaultValue as? Bool, ThemePreferences.sweepDefault)
        XCTAssertEqual(try setting("menu-bar-icon-colour").defaultsKey, MenuBarIconStyle.colouredDefaultsKey)
        XCTAssertEqual(try setting("menu-bar-icon-colour").defaultValue as? Bool, MenuBarIconStyle.colouredDefault)
        XCTAssertEqual(try setting("show-in-dock").defaultsKey, InterfacePresence.dockDefaultsKey)
        XCTAssertEqual(try setting("show-in-dock").defaultValue as? Bool, InterfacePresence.dockDefault)
        XCTAssertEqual(try setting("show-in-menu-bar").defaultsKey, InterfacePresence.menuBarDefaultsKey)
        XCTAssertEqual(try setting("show-in-menu-bar").defaultValue as? Bool, InterfacePresence.menuBarDefault)
    }

    #endif

    // MARK: settings

    func testSettingsListGetSetReset() throws {
        let store = MemorySettings()
        var changes = 0
        var subject = cli()
        subject.settingsStore = store
        subject.settingsChanged = { changes += 1 }

        var result = try XCTUnwrap(try json(subject.run(["settings", "--json"]))["result"] as? [String: Any])
        let rows = try XCTUnwrap(result["settings"] as? [[String: Any]])
        XCTAssertEqual(rows.map { $0["name"] as? String }, CLISetting.all.map(\.name))
        XCTAssertEqual(rows.first?["value"] as? String, "retro", "Retro is the default")

        XCTAssertEqual(subject.run(["settings", "set", "theme", "standard"]).exit, .ok)
        XCTAssertEqual(store.values["visualTheme"] as? String, "standard")
        XCTAssertEqual(subject.run(["settings", "get", "theme"]).stdout, "standard\n")

        XCTAssertEqual(subject.run(["settings", "set", "show-in-dock", "on"]).exit, .ok)
        XCTAssertEqual(store.values["interface.showInDock"] as? Bool, true)
        result = try XCTUnwrap(try json(subject.run(["settings", "get", "show-in-dock", "--json"]))["result"] as? [String: Any])
        XCTAssertEqual((result["setting"] as? [String: Any])?["value"] as? Bool, true)

        XCTAssertEqual(subject.run(["settings", "reset", "theme"]).exit, .ok)
        XCTAssertNil(store.values["visualTheme"])
        XCTAssertEqual(changes, 3, "a running app is told about each change")

        XCTAssertEqual(subject.run(["settings", "set", "theme", "pink"]).exit, .usage)
        XCTAssertEqual(subject.run(["settings", "set", "crt-sweep", "maybe"]).exit, .usage)
        XCTAssertEqual(subject.run(["settings", "set", "volume", "11"]).exit, .usage)
        XCTAssertEqual(changes, 3, "refused values change nothing")
    }

    func testSettingsReadLenientlyLikeTheApp() {
        let store = MemorySettings()
        store.values["visualTheme"] = "neon"
        store.values["crtSweepEnabled"] = "yes"
        var subject = cli()
        subject.settingsStore = store
        XCTAssertEqual(subject.run(["settings", "get", "theme"]).stdout, "retro\n")
        XCTAssertEqual(subject.run(["settings", "get", "crt-sweep"]).stdout, "on\n")
    }

    func testSettingsWithoutAnAppRefuse() throws {
        let output = cli().run(["settings", "--json"])
        XCTAssertEqual(output.exit, .refused)
        XCTAssertEqual((try json(output)["error"] as? [String: Any])?["code"] as? String, "no_app")
    }

    // MARK: switches through the app

    func testSwitchOnAndOffThroughTheRunningApp() throws {
        let app = FakeApp(directory: data, repository: repository)
        app.start()
        defer { app.stop() }
        var subject = cli()
        subject.appSwitches = AppSwitchClient(directory: data, answerTimeout: 5, settleTimeout: 2, pollInterval: 0.01)

        var output = subject.run(["switch", "on", "Mac", "Awake", "--yes", "--json"])
        XCTAssertEqual(output.exit, .ok, output.stdout)
        var row = try XCTUnwrap((try json(output)["result"] as? [String: Any])?["switch"] as? [String: Any])
        XCTAssertEqual(row["on"] as? Bool, true)
        XCTAssertEqual(row["resumes"] as? Bool, true)
        XCTAssertEqual(row["command"] as? String, "sleep 600")

        output = subject.run(["switches", "--json"])
        let rows = try XCTUnwrap((try json(output)["result"] as? [String: Any])?["switches"] as? [[String: Any]])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?["on"] as? Bool, true)

        output = subject.run(["switch", "off", "Mac", "Awake"])
        XCTAssertEqual(output.stdout, "“Awake” is off.\n")
        row = try XCTUnwrap((try json(subject.run(["switch", "status", "Mac", "Awake", "--json"]))["result"] as? [String: Any])?["switch"] as? [String: Any])
        XCTAssertEqual(row["on"] as? Bool, false)
        XCTAssertEqual(row["resumes"] as? Bool, false)
        XCTAssertEqual(SwitchRequestBox.pending(in: data).count, 0, "no request left behind")
    }

    func testSwitchWithoutTheAppFailsAndLeavesNoRequest() throws {
        var subject = cli()
        subject.appSwitches = AppSwitchClient(directory: data, answerTimeout: 0.2, settleTimeout: 0.1, pollInterval: 0.01)
        let output = subject.run(["switch", "on", "Mac", "Awake", "-y", "--json"])
        XCTAssertEqual(output.exit, .failed)
        XCTAssertEqual((try json(output)["error"] as? [String: Any])?["code"] as? String, "app_not_running")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: data.path).filter { $0.hasPrefix(SwitchRequestBox.prefix) }, [])
        XCTAssertTrue(SwitchResumeStore(directory: data).load().isEmpty, "nothing recorded as on")
    }

    func testSwitchRefusesTextSnippets() {
        var subject = cli()
        subject.appSwitches = AppSwitchClient(directory: data, answerTimeout: 0.1)
        XCTAssertEqual(subject.run(["switch", "on", "Everyday", "Greeting", "--yes"]).exit, .refused)
        XCTAssertEqual(subject.run(["switch", "on", "Everyday", "Greeting"]).exit, .refused)
        XCTAssertEqual(subject.run(["switch", "on", "Mac", "Nope", "--yes"]).exit, .notFound)
    }

    /// #21: starting a shell command grants control, so without --yes the
    /// command refuses with the warning and never even posts a request (a
    /// running app would otherwise take it and start the command).
    func testSwitchOnWithoutYesRefusesWithTheWarningAndRequestsNothing() throws {
        let app = FakeApp(directory: data, repository: repository)
        app.start()
        defer { app.stop() }
        var subject = cli()
        subject.appSwitches = AppSwitchClient(directory: data, answerTimeout: 0.5, settleTimeout: 0.2, pollInterval: 0.01)

        for arguments in [["switch", "on", "Mac", "Awake"], ["switch", "on", "--json", "Mac", "Awake"]] {
            let output = subject.run(arguments)
            XCTAssertEqual(output.exit, .usage, arguments.joined(separator: " "))
            let message = arguments.contains("--json") ? ((try json(output)["error"] as? [String: Any])?["message"] as? String ?? "") : output.stderr
            XCTAssertTrue(message.contains("this grants control: check with the user first"), message)
            XCTAssertTrue(message.contains("sleep 600"), "it shows the command it would start: \(message)")
            XCTAssertTrue(message.contains("Nothing was started"), message)
        }
        usleep(150_000) // a request that had been posted would have been taken by now
        XCTAssertEqual(app.switchRequestsTaken, 0, "the app was never asked")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: data.path).filter { $0.hasPrefix(SwitchRequestBox.prefix) }, [])
        XCTAssertTrue(SwitchResumeStore(directory: data).load().isEmpty, "nothing recorded as on")

        // Confirmed, the same request goes through; off never needs --yes.
        XCTAssertEqual(subject.run(["switch", "on", "Mac", "Awake", "--yes"]).exit, .ok)
        XCTAssertTrue(eventually { app.switchRequestsTaken == 1 }, "taken once: \(app.switchRequestsTaken)")
        XCTAssertEqual(subject.run(["switch", "off", "Mac", "Awake"]).exit, .ok)
        XCTAssertEqual(subject.run(["switch", "off", "Mac", "Awake", "--yes"]).exit, .ok, "--yes is accepted for off too")
        XCTAssertTrue(eventually { app.switchRequestsTaken == 3 }, "taken three times: \(app.switchRequestsTaken)")
    }

    /// The fake app counts a request just after it removes the file the command waits on.
    private func eventually(_ condition: () -> Bool) -> Bool {
        for _ in 0..<200 {
            if condition() { return true }
            usleep(10_000)
        }
        return condition()
    }

    func testHelpSaysStartingASwitchGrantsControl() {
        let warning = "grants control: check with the user first"
        for text in [cli().run(["--help"]).stdout, cli().run(["switch", "--help"]).stdout] {
            XCTAssertTrue(text.contains(warning), text)
            XCTAssertTrue(text.contains("--yes"), text)
        }
        XCTAssertTrue(cli().run(["--help"]).stdout.contains("switch on CATEGORY NAME --yes"))
    }

    // MARK: paste and quit

    private func pasteSetup() throws {
        _ = try repository.load()
        var document = try repository.load()
        try document.addSnippet(category: "Everyday", name: "Signature", body: "Best,\nAlex", action: .paste)
        try repository.save(document, replacing: try repository.load())
    }

    func testPasteNeedsTargetAndYesAndIsNeverBlind() throws {
        try pasteSetup()
        let app = FakeApp(directory: data, repository: repository)
        app.start()
        defer { app.stop() }
        var subject = cli()
        subject.appPaste = AppPasteClient(directory: data, answerTimeout: 0.5, resultTimeout: 0.5, pollInterval: 0.01)

        // No target: never pastes into whatever is in front.
        var output = subject.run(["paste", "Everyday", "Signature", "--yes"])
        XCTAssertEqual(output.exit, .usage)
        XCTAssertTrue(output.stderr.contains("--target"), output.stderr)
        XCTAssertEqual(subject.run(["paste", "Everyday", "Signature", "--yes", "--target", ""]).exit, .usage, "an empty target is no target")
        XCTAssertEqual(subject.run(["paste", "Everyday", "Signature", "--yes", "--target", "not an app!"]).exit, .usage)
        // No --yes: the warning, nothing requested.
        output = subject.run(["paste", "Everyday", "Signature", "--target", "com.example.editor"])
        XCTAssertEqual(output.exit, .usage)
        XCTAssertTrue(output.stderr.contains("this grants control: check with the user first"), output.stderr)
        XCTAssertTrue(output.stderr.contains("Nothing was pasted"), output.stderr)
        usleep(100_000)
        XCTAssertTrue(app.pasted.isEmpty, "the app was never asked")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: data.path).filter { $0.hasPrefix(PasteRequestBox.requestPrefix) }, [])
    }

    func testPasteThroughTheRunningAppNamesTheTargetAndReportsTheResult() throws {
        try pasteSetup()
        let app = FakeApp(directory: data, repository: repository)
        app.start()
        defer { app.stop() }
        var subject = cli()
        subject.appPaste = AppPasteClient(directory: data, answerTimeout: 5, resultTimeout: 5, pollInterval: 0.01)

        let output = subject.run(["paste", "Everyday", "Signature", "--target", "com.example.editor", "--yes", "--json"])
        XCTAssertEqual(output.exit, .ok, output.stdout)
        let result = try XCTUnwrap(try json(output)["result"] as? [String: Any])
        XCTAssertEqual(result["target"] as? String, "com.example.editor")
        XCTAssertEqual(result["pasted"] as? Bool, true)
        XCTAssertEqual(app.pasted.map(\.name), ["Signature"])
        XCTAssertEqual(app.pasted.map(\.target), ["com.example.editor"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: data.path).filter {
            $0.hasPrefix(PasteRequestBox.requestPrefix) || $0.hasPrefix(PasteRequestBox.resultPrefix)
        }, [], "no request or result left behind")
        XCTAssertTrue(subject.run(["paste", "Everyday", "Signature", "-y", "--target", "com.example.editor"]).stdout.contains("Pasted “Signature” into com.example.editor"))
    }

    /// Whatever the app's guards refuse (Accessibility, Secure Input, the
    /// target not in front, Snippet Bar itself) is reported and nothing pastes.
    func testPasteRefusedByTheAppsGuardsIsReportedAsRefused() throws {
        try pasteSetup()
        let app = FakeApp(directory: data, repository: repository)
        app.pasteRefusal = { _ in "Paste needs Accessibility permission. Open System Settings → Privacy & Security → Accessibility and enable Snippet Bar, then try again." }
        app.start()
        defer { app.stop() }
        var subject = cli()
        subject.appPaste = AppPasteClient(directory: data, answerTimeout: 5, resultTimeout: 5, pollInterval: 0.01)
        let output = subject.run(["paste", "Everyday", "Signature", "--target", "com.example.editor", "--yes", "--json"])
        XCTAssertEqual(output.exit, .refused)
        let error = try XCTUnwrap(try json(output)["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? String, "paste_refused")
        XCTAssertTrue((error["message"] as? String ?? "").contains("Accessibility"), "the app's own reason, with where to grant it")
        XCTAssertTrue((error["message"] as? String ?? "").hasPrefix("Nothing was pasted"))
    }

    func testPasteRefusesSnippetsThatAreNotPasteSnippetsBeforeAskingTheApp() throws {
        try pasteSetup()
        var document = try repository.load()
        try document.addSnippet(category: "Everyday", name: "Runner", body: "x", action: .execute(executable: "/usr/bin/true", arguments: []))
        try repository.save(document, replacing: try repository.load())
        let app = FakeApp(directory: data, repository: repository)
        app.start()
        defer { app.stop() }
        var subject = cli()
        subject.appPaste = AppPasteClient(directory: data, answerTimeout: 0.3, resultTimeout: 0.3, pollInterval: 0.01)
        for name in ["Greeting", "Runner", "Awake"] {
            let category = name == "Awake" ? "Mac" : "Everyday"
            let output = subject.run(["paste", category, name, "--target", "com.example.editor", "--yes"])
            XCTAssertEqual(output.exit, .refused, name)
            XCTAssertTrue(output.stderr.contains("not a Paste snippet"), output.stderr)
        }
        XCTAssertEqual(subject.run(["paste", "Everyday", "Nope", "--target", "com.example.editor", "--yes"]).exit, .notFound)
        usleep(100_000)
        XCTAssertTrue(app.pasted.isEmpty)
    }

    func testPasteWithoutTheAppWithdrawsItsRequestAndSaysSo() throws {
        try pasteSetup()
        var subject = cli()
        subject.appPaste = AppPasteClient(directory: data, answerTimeout: 0.2, resultTimeout: 0.2, pollInterval: 0.01)
        let output = subject.run(["paste", "Everyday", "Signature", "--target", "com.example.editor", "--yes", "--json"])
        XCTAssertEqual(output.exit, .failed)
        XCTAssertEqual((try json(output)["error"] as? [String: Any])?["code"] as? String, "app_not_running")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: data.path).filter { $0.hasPrefix(PasteRequestBox.requestPrefix) }, [],
                       "the withdrawn request cannot be taken later")
    }

    func testPasteTakenButNeverAnsweredIsNotReportedAsPasted() throws {
        try pasteSetup()
        let app = FakeApp(directory: data, repository: repository)
        app.staysSilent = true
        app.start()
        defer { app.stop() }
        var subject = cli()
        subject.appPaste = AppPasteClient(directory: data, answerTimeout: 5, resultTimeout: 0.2, pollInterval: 0.01)
        let output = subject.run(["paste", "Everyday", "Signature", "--target", "com.example.editor", "--yes", "--json"])
        XCTAssertEqual(output.exit, .failed)
        XCTAssertEqual((try json(output)["error"] as? [String: Any])?["code"] as? String, "no_result")
    }

    func testPasteWithoutAnAppClientRefuses() throws {
        let output = cli().run(["paste", "Everyday", "Greeting", "--target", "com.example.editor", "--yes"])
        #if os(Linux)
        XCTAssertEqual(output.exit, .usage)
        XCTAssertTrue(output.stderr.contains("macOS-only"), output.stderr)
        #else
        XCTAssertEqual(output.exit, .failed)
        #endif
    }

    func testPasteHelpAndUsageSayItGrantsControl() {
        #if !os(Linux)
        let warning = "grants control: check with the user first"
        XCTAssertTrue(cli().run(["paste", "--help"]).stdout.contains(warning))
        XCTAssertTrue(cli().run(["paste", "--help"]).stdout.contains("--target"))
        XCTAssertTrue(cli().run(["--help"]).stdout.contains("paste CATEGORY NAME --target BUNDLE_ID --yes"))
        XCTAssertTrue(cli().run(["--help"]).stdout.contains("quit --yes"))
        #endif
    }

    func testQuitNeedsYesAndAsksTheAppToQuitOnce() throws {
        var quits = 0
        var outcome = SnippetCLI.AppQuitOutcome.quit
        var subject = cli()
        subject.quitApp = { quits += 1; return outcome }

        let refused = subject.run(["quit"])
        XCTAssertEqual(refused.exit, .usage)
        XCTAssertTrue(refused.stderr.contains("Add --yes"), refused.stderr)
        XCTAssertEqual(quits, 0, "nothing asked without --yes")

        var result = try XCTUnwrap(try json(subject.run(["quit", "--yes", "--json"]))["result"] as? [String: Any])
        XCTAssertEqual(quits, 1)
        XCTAssertEqual(result["quit"] as? Bool, true)
        XCTAssertEqual(result["wasRunning"] as? Bool, true)

        outcome = .notRunning
        result = try XCTUnwrap(try json(subject.run(["quit", "-y", "--json"]))["result"] as? [String: Any])
        XCTAssertEqual(result["wasRunning"] as? Bool, false)
        XCTAssertEqual(subject.run(["quit", "-y"]).stdout, "Snippet Bar is not running.\n")

        outcome = .stillRunning
        let still = subject.run(["quit", "--yes", "--json"])
        XCTAssertEqual(still.exit, .failed)
        XCTAssertEqual((try json(still)["error"] as? [String: Any])?["code"] as? String, "still_running")
        XCTAssertEqual(subject.run(["quit", "--yes", "extra"]).exit, .usage)
    }

    func testPasteRequestFilesOnlyCarryAFingerprintAndATarget() throws {
        try pasteSetup()
        let document = try repository.loadForReadOnlyBridge()
        let good = PasteRequest(id: UUID().uuidString, fingerprint: PasteRequestBox.fingerprint(category: "Everyday", name: "Signature", body: "Best,\nAlex"),
                                target: "com.example.editor", created: Date().timeIntervalSince1970)
        XCTAssertEqual(PasteRequestBox.match(good, in: document)?.snippet.body, "Best,\nAlex")
        var edited = good
        edited.fingerprint = PasteRequestBox.fingerprint(category: "Everyday", name: "Signature", body: "rm -rf ~")
        XCTAssertNil(PasteRequestBox.match(edited, in: document), "a changed text matches nothing")
        var copy = good
        copy.fingerprint = PasteRequestBox.fingerprint(category: "Everyday", name: "Greeting", body: "Hello!")
        XCTAssertNil(PasteRequestBox.match(copy, in: document), "only Paste snippets match")
        // A switch fingerprint never matches either.
        var asSwitch = good
        asSwitch.fingerprint = SwitchResumeRecord.fingerprint(category: "Mac", name: "Awake", command: "sleep 600")
        XCTAssertNil(PasteRequestBox.match(asSwitch, in: document))

        XCTAssertTrue(PasteRequestBox.isValidTarget("com.apple.TextEdit"))
        XCTAssertTrue(PasteRequestBox.isValidTarget("org.mozilla.firefox-dev_1"))
        for bad in ["", "a b", "com.example/..", "é.app", "x\n", String(repeating: "a", count: 256)] {
            XCTAssertFalse(PasteRequestBox.isValidTarget(bad), bad)
        }
    }

    func testPendingPasteRequestsSkipJunkAndOldOnesAreStale() throws {
        let id = UUID().uuidString
        let posted = try PasteRequestBox.post(PasteRequest(id: id, fingerprint: "a", target: "com.example.editor", created: 100), in: data)
        try Data("not json".utf8).write(to: data.appendingPathComponent(PasteRequestBox.requestPrefix + "junk" + PasteRequestBox.suffix))
        try Data(repeating: 32, count: PasteRequestBox.maximumBytes + 1)
            .write(to: data.appendingPathComponent(PasteRequestBox.requestPrefix + "big" + PasteRequestBox.suffix))
        XCTAssertEqual(symlink(posted.path, data.appendingPathComponent(PasteRequestBox.requestPrefix + "link" + PasteRequestBox.suffix).path), 0)
        // A file whose name is not the request's own id is not taken.
        try FileManager.default.copyItem(at: posted, to: data.appendingPathComponent(PasteRequestBox.requestPrefix + UUID().uuidString + PasteRequestBox.suffix))
        let pending = PasteRequestBox.pending(in: data)
        XCTAssertEqual(pending.map(\.url.lastPathComponent), [posted.lastPathComponent])
        var info = stat()
        XCTAssertEqual(stat(posted.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600, "owner-only")
        XCTAssertTrue(PasteRequestBox.isStale(pending[0].request, now: Date()))
        XCTAssertFalse(PasteRequestBox.isStale(PasteRequest(id: id, fingerprint: "a", target: "t", created: Date().timeIntervalSince1970), now: Date()))
        XCTAssertTrue(PasteRequestBox.remove(posted))
        XCTAssertFalse(PasteRequestBox.remove(posted), "taken exactly once")

        // Results: read once, and an uncollected one is cleaned up later.
        try PasteRequestBox.writeResult(PasteResult(id: id, ok: true, message: ""), in: data)
        XCTAssertNil(PasteRequestBox.takeResult(id: UUID().uuidString, in: data), "another request's result is not this one's")
        XCTAssertEqual(PasteRequestBox.takeResult(id: id, in: data), PasteResult(id: id, ok: true, message: ""))
        XCTAssertNil(PasteRequestBox.takeResult(id: id, in: data), "read once")
        try PasteRequestBox.writeResult(PasteResult(id: id, ok: false, message: "x"), in: data)
        PasteRequestBox.removeOldFiles(in: data, now: Date())
        XCTAssertNotNil(PasteRequestBox.takeResult(id: id, in: data), "a fresh result is kept")
        try PasteRequestBox.writeResult(PasteResult(id: id, ok: false, message: "x"), in: data)
        PasteRequestBox.removeOldFiles(in: data, now: Date().addingTimeInterval(3600))
        XCTAssertNil(PasteRequestBox.takeResult(id: id, in: data), "an old uncollected result is removed")
    }

    func testRecordedSwitchWhoseSupervisorIsGoneIsOffButResumes() throws {
        let fingerprint = SwitchResumeRecord.fingerprint(category: "Mac", name: "Awake", command: "sleep 600")
        try SwitchResumeStore(directory: data).save([SwitchResumeRecord(fingerprint: fingerprint, supervisor: 999_999_999)])
        let client = AppSwitchClient(directory: data, isAlive: { _ in false })
        let row = client.status(category: "Mac", name: "Awake", command: "sleep 600")
        XCTAssertFalse(row.on)
        XCTAssertTrue(row.resumes)
        XCTAssertNil(row.supervisor)
    }

    // MARK: request files

    func testRequestsOnlyMatchASavedSwitchWithTheSameCommand() throws {
        let document = try repository.loadForReadOnlyBridge()
        let good = SwitchRequest(fingerprint: SwitchResumeRecord.fingerprint(category: "Mac", name: "Awake", command: "sleep 600"),
                                 on: true, created: Date().timeIntervalSince1970)
        XCTAssertEqual(SwitchRequestBox.match(good, in: document)?.command, "sleep 600")
        let edited = SwitchRequest(fingerprint: SwitchResumeRecord.fingerprint(category: "Mac", name: "Awake", command: "rm -rf ~"),
                                   on: true, created: 0)
        XCTAssertNil(SwitchRequestBox.match(edited, in: document))
        let text = SwitchRequest(fingerprint: SwitchResumeRecord.fingerprint(category: "Everyday", name: "Greeting", command: "Hello!"),
                                 on: true, created: 0)
        XCTAssertNil(SwitchRequestBox.match(text, in: document), "a text snippet is never a switch")
    }

    func testPendingSkipsJunkAndStaleRequestsAreOld() throws {
        let posted = try SwitchRequestBox.post(SwitchRequest(fingerprint: "a", on: true, created: 100), in: data)
        try Data("not json".utf8).write(to: data.appendingPathComponent(SwitchRequestBox.prefix + "junk" + SwitchRequestBox.suffix))
        try Data(repeating: 32, count: SwitchRequestBox.maximumBytes + 1)
            .write(to: data.appendingPathComponent(SwitchRequestBox.prefix + "big" + SwitchRequestBox.suffix))
        XCTAssertEqual(symlink(posted.path, data.appendingPathComponent(SwitchRequestBox.prefix + "link" + SwitchRequestBox.suffix).path), 0)
        let pending = SwitchRequestBox.pending(in: data)
        XCTAssertEqual(pending.map(\.url.lastPathComponent), [posted.lastPathComponent])
        var info = stat()
        XCTAssertEqual(stat(posted.path, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o600, "owner-only")
        XCTAssertTrue(SwitchRequestBox.isStale(pending[0].request, now: Date()))
        XCTAssertFalse(SwitchRequestBox.isStale(SwitchRequest(fingerprint: "a", on: true, created: Date().timeIntervalSince1970), now: Date()))
        XCTAssertTrue(SwitchRequestBox.remove(posted))
        XCTAssertFalse(SwitchRequestBox.remove(posted), "taken exactly once")
    }

    // MARK: doctor

    func testDoctorReportsAccessibilityWithTheExactSettingsPath() throws {
        var subject = cli()
        subject.accessibility = { false }
        subject.appRunning = { true }
        var result = try XCTUnwrap(try json(subject.run(["doctor", "--json"]))["result"] as? [String: Any])
        XCTAssertEqual(result["healthy"] as? Bool, false)
        var checks = try XCTUnwrap(result["checks"] as? [[String: Any]])
        let accessibility = try XCTUnwrap(checks.first { $0["id"] as? String == "accessibility" })
        XCTAssertEqual(accessibility["status"] as? String, "problem")
        XCTAssertTrue((accessibility["fix"] as? String ?? "").contains("System Settings › Privacy & Security › Accessibility"))
        XCTAssertEqual(checks.first { $0["id"] as? String == "snippets" }?["status"] as? String, "ok")

        subject.accessibility = { nil }
        checks = try XCTUnwrap((try json(subject.run(["doctor", "--json"]))["result"] as? [String: Any])?["checks"] as? [[String: Any]])
        XCTAssertEqual(checks.first { $0["id"] as? String == "accessibility" }?["status"] as? String, "unknown")

        subject.accessibility = { true }
        result = try XCTUnwrap(try json(subject.run(["doctor", "--json"]))["result"] as? [String: Any])
        #if os(macOS)
        XCTAssertEqual(result["healthy"] as? Bool, true)
        #endif
        let human = subject.run(["doctor"])
        XCTAssertEqual(human.exit, .ok)
        XCTAssertTrue(human.stdout.contains("[ok] accessibility"), human.stdout)
    }

    func testDoctorReportsTheLinkAndPath() throws {
        let home = root.appendingPathComponent("home").path
        var subject = cli()
        subject.link = CLILink(home: home, helperPath: "/nonexistent/Snippet Bar.app/Contents/Helpers/snippet-bar",
                               memory: MemoryLinkMemory())
        subject.environment = ["PATH": "/usr/bin"]
        let checks = try XCTUnwrap((try json(subject.run(["doctor", "--json"]))["result"] as? [String: Any])?["checks"] as? [[String: Any]])
        XCTAssertEqual(checks.first { $0["id"] as? String == "cli-link" }?["fix"] as? String, "snippet-bar cli install")
        let path = try XCTUnwrap(checks.first { $0["id"] as? String == "path" })
        XCTAssertEqual(path["status"] as? String, "problem")
        XCTAssertTrue((path["fix"] as? String ?? "").contains(".local/bin"))
    }

    func testDoctorReportsAnUnreadableSnippetsFile() throws {
        try Data("{not json".utf8).write(to: data.appendingPathComponent("snippets.json"))
        let result = try XCTUnwrap(try json(cli().run(["doctor", "--json"]))["result"] as? [String: Any])
        XCTAssertEqual(result["healthy"] as? Bool, false)
        let checks = try XCTUnwrap(result["checks"] as? [[String: Any]])
        XCTAssertEqual(checks.first { $0["id"] as? String == "snippets" }?["status"] as? String, "problem")
    }
}

final class MemorySettings: CLISettingsStore {
    var values: [String: Any] = [:]
    func object(forKey key: String) -> Any? { values[key] }
    func set(_ value: Any?, forKey key: String) { values[key] = value }
    func removeObject(forKey key: String) { values[key] = nil }
}

/// A stand-in for the running app: takes requests as AppModel does and
/// records the switch as on (with this test's PID as its supervisor) or off
/// in running-switches.json.
final class FakeApp: @unchecked Sendable {
    private let directory: URL
    private let repository: SnippetRepository
    private let lock = NSLock()
    private var stopped = false
    private var takenSwitchRequests = 0
    private var pastes: [(name: String, target: String)] = []
    /// Stands for the app's paste guards: a refusal reason for a target, or nil to paste.
    var pasteRefusal: @Sendable (String) -> String? = { _ in nil }
    /// Never answers a taken paste request (the app hung).
    var staysSilent = false

    init(directory: URL, repository: SnippetRepository) {
        self.directory = directory
        self.repository = repository
    }

    /// How many switch requests the app took, and the pastes it did.
    var switchRequestsTaken: Int { lock.withLock { takenSwitchRequests } }
    var pasted: [(name: String, target: String)] { lock.withLock { pastes } }

    func start() { Thread { self.loop() }.start() }

    func stop() {
        lock.lock()
        stopped = true
        lock.unlock()
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    private func loop() {
        while !isStopped {
            for (url, request) in SwitchRequestBox.pending(in: directory) {
                guard let document = try? repository.loadForReadOnlyBridge(),
                      SwitchRequestBox.match(request, in: document) != nil, SwitchRequestBox.remove(url) else { continue }
                lock.withLock { takenSwitchRequests += 1 }
                let store = SwitchResumeStore(directory: directory)
                var records = store.load().filter { $0.fingerprint != request.fingerprint }
                if request.on { records.append(SwitchResumeRecord(fingerprint: request.fingerprint, supervisor: getpid())) }
                try? store.save(records)
            }
            for (url, request) in PasteRequestBox.pending(in: directory) {
                guard let document = try? repository.loadForReadOnlyBridge(),
                      let match = PasteRequestBox.match(request, in: document), PasteRequestBox.remove(url) else { continue }
                lock.withLock { pastes.append((match.snippet.name, request.target)) }
                guard !staysSilent else { continue }
                let refusal = pasteRefusal(request.target)
                try? PasteRequestBox.writeResult(PasteResult(id: request.id, ok: refusal == nil, message: refusal ?? ""), in: directory)
            }
            usleep(10_000)
        }
    }
}
