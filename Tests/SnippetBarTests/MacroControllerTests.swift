import AppKit
import Carbon
import SwiftUI
import TicToolsTheme
import XCTest
@testable import SnippetBar

@MainActor
final class FakeRegistrar: HotKeyRegistering {
    var onPress: ((UInt32) -> Void)?
    var registered: [UInt32: SnippetShortcut] = [:]
    var refuse: Set<SnippetShortcut> = []
    var unregisterCount = 0

    func register(_ shortcut: SnippetShortcut, id: UInt32) -> OSStatus {
        if refuse.contains(shortcut) { return OSStatus(eventHotKeyExistsErr) }
        registered[id] = shortcut
        return noErr
    }

    func unregisterAll() {
        registered = [:]
        unregisterCount += 1
    }

    func press(_ shortcut: SnippetShortcut) {
        for (id, value) in registered where value == shortcut { onPress?(id) }
    }
}

@MainActor
final class MacroControllerTests: XCTestCase {
    private let k1 = try! SnippetShortcut(parsing: "ctrl+opt+1")
    private let k2 = try! SnippetShortcut(parsing: "ctrl+opt+2")

    private func document(_ snippets: [(String, String, SnippetShortcut?)]) -> SnippetDocument {
        var categories: [SnippetDocument.Category] = []
        for (category, name, shortcut) in snippets {
            let snippet = SnippetDocument.Snippet(name: name, body: name, shortcut: shortcut)
            if let index = categories.firstIndex(where: { $0.name == category }) { categories[index].snippets.append(snippet) }
            else { categories.append(.init(name: category, snippets: [snippet])) }
        }
        return SnippetDocument(categories: categories)
    }

    func testRegistersEveryAssignedShortcutAndRunsTheSnippetForItsKeys() {
        let registrar = FakeRegistrar()
        let controller = MacroController(registrar: registrar)
        var triggered: [Selection] = []
        controller.onTrigger = { triggered.append($0) }
        controller.apply(document([("A", "one", k1), ("A", "plain", nil), ("B", "two", k2)]))
        XCTAssertEqual(Set(registrar.registered.values), [k1, k2])
        XCTAssertEqual(controller.registrations, [Selection(category: "A", name: "one"): .active,
                                                  Selection(category: "B", name: "two"): .active])
        registrar.press(k2)
        XCTAssertEqual(triggered, [Selection(category: "B", name: "two")])
    }

    func testNoLimitOnTheNumberOfMacros() throws {
        let registrar = FakeRegistrar()
        let controller = MacroController(registrar: registrar)
        let keys = Array("abcdefghijklmnopqrstuvwxyz0123456789")
        let rows = try keys.map { ("Board", "macro \($0)", Optional(try SnippetShortcut(parsing: "ctrl+opt+\($0)"))) }
        controller.apply(document(rows))
        XCTAssertEqual(registrar.registered.count, keys.count)
        XCTAssertTrue(controller.registrations.values.allSatisfy { $0 == .active })
    }

    func testDuplicateInAHandEditedFileGoesToTheFirstAndRefusalsAreReported() {
        let registrar = FakeRegistrar()
        registrar.refuse = [k2]
        let controller = MacroController(registrar: registrar)
        controller.apply(document([("A", "first", k1), ("B", "second", k1), ("C", "taken", k2)]))
        XCTAssertEqual(registrar.registered.count, 1)
        XCTAssertEqual(controller.registrations[Selection(category: "A", name: "first")], .active)
        XCTAssertEqual(controller.registrations[Selection(category: "B", name: "second")], .duplicate(of: Selection(category: "A", name: "first")))
        let refused = controller.registrations[Selection(category: "C", name: "taken")]
        XCTAssertEqual(refused, .failed(OSStatus(eventHotKeyExistsErr)))
        XCTAssertEqual(refused?.note(for: k2, label: "⌃⌥2"), "⌃⌥2 is already used by another app or macOS.")
        XCTAssertTrue(refused?.isProblem == true)
    }

    func testPausingWhileRecordingUnregistersAndIgnoresPressesThenRestores() {
        let registrar = FakeRegistrar()
        let controller = MacroController(registrar: registrar)
        var triggered = 0
        controller.onTrigger = { _ in triggered += 1 }
        controller.apply(document([("A", "one", k1)]))
        let id = registrar.registered.keys.first!
        controller.setPaused(true)
        XCTAssertTrue(registrar.registered.isEmpty)
        XCTAssertEqual(controller.registrations[Selection(category: "A", name: "one")], .paused)
        registrar.onPress?(id)
        XCTAssertEqual(triggered, 0)
        controller.setPaused(false)
        XCTAssertEqual(Array(registrar.registered.values), [k1])
        registrar.press(k1)
        XCTAssertEqual(triggered, 1)
    }

    func testAPressQueuedBeforeAReRegistrationCannotRunAnotherSnippet() {
        let registrar = FakeRegistrar()
        let controller = MacroController(registrar: registrar)
        var triggered: [Selection] = []
        controller.onTrigger = { triggered.append($0) }
        controller.apply(document([("A", "one", k1)]))
        let staleID = registrar.registered.keys.first!
        controller.apply(document([("A", "one", nil), ("B", "two", k2)]))
        XCTAssertFalse(registrar.registered.keys.contains(staleID), "ids are never reused")
        registrar.onPress?(staleID)
        XCTAssertTrue(triggered.isEmpty)
    }

    func testReapplyingDropsRemovedShortcuts() {
        let registrar = FakeRegistrar()
        let controller = MacroController(registrar: registrar)
        controller.apply(document([("A", "one", k1)]))
        controller.apply(document([("A", "one", nil)]))
        XCTAssertTrue(registrar.registered.isEmpty)
        XCTAssertTrue(controller.registrations.isEmpty)
    }

    func testRecorderNoteRefusesDuplicatesAndWarnsAboutMacOSShortcuts() throws {
        let doc = document([("A", "one", k1)])
        func note(_ shortcut: SnippetShortcut?, recording: Bool = false, problem: SnippetShortcutProblem? = nil,
                  editing: (String, String)? = nil, macOS: Bool = false) -> ShortcutRecorderNote {
            ShortcutRecorderNote.resolve(recording: recording, problem: problem, shortcut: shortcut, document: doc,
                                         editing: editing.map { (category: $0.0, name: $0.1) }, label: \.display, takenByMacOS: { _ in macOS })
        }
        XCTAssertEqual(note(nil), .none)
        XCTAssertEqual(note(nil, recording: true), .listening)
        XCTAssertEqual(note(nil, recording: true, problem: .needsModifier), .refused(.needsModifier))
        let duplicate = note(k1)
        XCTAssertEqual(duplicate, .duplicate(shortcut: "⌃⌥1", category: "A", name: "one"))
        XCTAssertTrue(duplicate.blocksSave)
        XCTAssertEqual(note(k1, editing: ("A", "one")), .none, "its own shortcut is no clash")
        XCTAssertEqual(note(k2, macOS: true), .takenByMacOS("⌃⌥2"))
        XCTAssertFalse(note(k2, macOS: true).blocksSave)
    }
}

@MainActor
final class SnippetActionsTests: XCTestCase {
    @MainActor private final class Recorder {
        var copied: [String] = []
        var launched: [(String, [String])] = []
        var pastedTo: [String] = []
        var reports: [String] = []
        var activated: [String] = []
    }

    @MainActor private final class Front {
        var value: String?
        init(_ value: String?) { self.value = value }
    }

    private func actions(_ recorder: Recorder, frontmost: @escaping @MainActor () -> String? = { "com.example.editor" },
                         confirm: Bool = true, activate: (@MainActor (String) -> Void)? = nil) -> SnippetActions {
        var seams = SnippetActions.Seams()
        seams.executor = {
            SnippetMacroExecutor(writeToPasteboard: { recorder.copied.append($0) },
                                 temporaryPaste: { _, post in try post() },
                                 isAccessibilityTrusted: { true }, isSecureInput: { false },
                                 frontmostBundleIdentifier: frontmost,
                                 postPasteEvent: { recorder.pastedTo.append(frontmost() ?? "") },
                                 launchProcess: { recorder.launched.append(($0, $1)) },
                                 snippetBarBundleIdentifier: "com.driptothebone.snippetbar")
        }
        seams.frontmostBundleIdentifier = frontmost
        seams.confirmExecute = { _, _, _ in confirm }
        seams.report = { recorder.reports.append($0) }
        seams.activate = { recorder.activated.append($0); activate?($0) }
        return SnippetActions(seams: seams, ownBundleIdentifier: "com.driptothebone.snippetbar", observeWorkspace: false)
    }

    func testWindowCapturesTargetBeforeActivationAndKeepsItWhileEditing() async {
        let recorder = Recorder()
        let front = Front("com.example.editor")
        let subject = actions(recorder, frontmost: { front.value })
        subject.windowOpened()
        front.value = "com.driptothebone.snippetbar"
        subject.noteFrontmost(front.value, at: Date().addingTimeInterval(-30))
        subject.windowOpened() // Settings, edit sheets and refocusing must not replace the target.
        XCTAssertEqual(subject.windowTarget, "com.example.editor")
        let outcome = await subject.perform(.init(name: "p", body: "paste", action: .paste), from: .window)
        XCTAssertEqual(recorder.activated, ["com.example.editor"])
        XCTAssertTrue(recorder.pastedTo.isEmpty, "activation failure must not paste into Snippet Bar")
        if case .failed = outcome {} else { XCTFail("focus guard must refuse") }
        front.value = "com.example.mail"
        subject.windowOpened()
        XCTAssertEqual(subject.windowTarget, "com.example.mail")
        subject.windowClosed()
        XCTAssertNil(subject.windowTarget)
    }

    func testWindowPastesOnlyAfterCapturedAppReallyBecomesFrontmost() async {
        let recorder = Recorder()
        let front = Front("com.example.editor")
        let subject = actions(recorder, frontmost: { front.value }, activate: { front.value = $0 })
        subject.windowOpened()
        front.value = "com.driptothebone.snippetbar"
        subject.noteFrontmost(front.value)
        let result = await subject.perform(.init(name: "p", body: "paste", action: .paste), from: .window)
        XCTAssertEqual(result, .pasted)
        XCTAssertEqual(recorder.pastedTo, ["com.example.editor"])
        XCTAssertEqual(recorder.activated, ["com.example.editor"])
    }

    func testWindowOpenedFromJustFocusedPanelUsesSameGuard() {
        let recorder = Recorder()
        let front = Front("com.example.editor")
        let subject = actions(recorder, frontmost: { front.value })
        front.value = "com.driptothebone.snippetbar"
        let now = Date()
        subject.noteFrontmost(front.value, at: now)
        subject.windowOpened(at: now.addingTimeInterval(0.2))
        XCTAssertEqual(subject.windowTarget, "com.example.editor")
        subject.windowClosed()
        subject.windowOpened(at: now.addingTimeInterval(30))
        XCTAssertNil(subject.windowTarget, "a new window session must not inherit an old app")
    }

    func testWindowCopyAndExecuteUseTheSameConfirmation() async {
        let recorder = Recorder()
        let subject = actions(recorder, confirm: false)
        let copied = await subject.perform(.init(name: "c", body: "copied"), from: .window)
        XCTAssertEqual(copied, .copied)
        let run = SnippetDocument.Snippet(name: "run", body: "b", action: .execute(executable: "/usr/bin/true", arguments: []))
        let outcome = await subject.perform(run, from: .window)
        XCTAssertEqual(outcome, .cancelled)
        XCTAssertTrue(recorder.launched.isEmpty)
    }

    func testShortcutCopiesWithoutAnyPrompt() async {
        let recorder = Recorder()
        let outcome = await actions(recorder).perform(.init(name: "c", body: "copied text"), from: .shortcut)
        XCTAssertEqual(outcome, .copied)
        XCTAssertEqual(recorder.copied, ["copied text"])
        XCTAssertTrue(recorder.reports.isEmpty)
    }

    func testExecuteAlwaysAsksAndRunsOnlyWhenConfirmed() async {
        let recorder = Recorder()
        let snippet = SnippetDocument.Snippet(name: "run", body: "b", action: .execute(executable: "/usr/bin/true", arguments: ["x"]))
        let declined = await actions(recorder, confirm: false).perform(snippet, from: .shortcut)
        XCTAssertEqual(declined, .cancelled)
        XCTAssertTrue(recorder.launched.isEmpty)
        let confirmed = await actions(recorder, confirm: true).perform(snippet, from: .shortcut)
        XCTAssertEqual(confirmed, .started)
        XCTAssertEqual(recorder.launched.map(\.0), ["/usr/bin/true"])
    }

    func testShortcutPastesIntoTheFrontmostAppAndRefusesSnippetBarItself() async {
        let recorder = Recorder()
        let paste = SnippetDocument.Snippet(name: "p", body: "pasted", action: .paste)
        let pasted = await actions(recorder).perform(paste, from: .shortcut)
        XCTAssertEqual(pasted, .pasted)
        XCTAssertEqual(recorder.pastedTo, ["com.example.editor"])
        let outcome = await actions(recorder, frontmost: { "com.driptothebone.snippetbar" }).perform(paste, from: .shortcut)
        XCTAssertEqual(outcome, .failed(SnippetMacroError.noFocusedTarget.localizedDescription))
        XCTAssertEqual(recorder.reports.count, 1, "a failure is shown, never swallowed")
    }

    func testPanelPasteGoesBackToTheAppYouWereIn() async {
        let recorder = Recorder()
        let front = Front("com.example.editor")
        let subject = actions(recorder, frontmost: { front.value })
        let now = Date()
        // Opening the panel brings Snippet Bar forward.
        front.value = "com.driptothebone.snippetbar"
        subject.noteFrontmost(front.value, at: now)
        subject.panelOpened(at: now.addingTimeInterval(0.2))
        XCTAssertEqual(subject.panelTarget, "com.example.editor")
        let paste = SnippetDocument.Snippet(name: "p", body: "pasted", action: .paste)
        _ = await subject.perform(paste, from: .panel)
        XCTAssertEqual(recorder.activated, ["com.example.editor"])
    }

    func testPanelPasteRefusesWhenASnippetBarWindowWasAlreadyInFront() async {
        let recorder = Recorder()
        let front = Front("com.example.editor")
        let subject = actions(recorder, frontmost: { front.value })
        let then = Date()
        subject.noteFrontmost("com.example.editor", at: then)
        // Manage Snippets was in front for a while, then the panel opened.
        front.value = "com.driptothebone.snippetbar"
        subject.noteFrontmost(front.value, at: then.addingTimeInterval(1))
        subject.panelOpened(at: then.addingTimeInterval(30))
        XCTAssertNil(subject.panelTarget, "never an app you left long ago")
        let paste = SnippetDocument.Snippet(name: "p", body: "pasted", action: .paste)
        let outcome = await subject.perform(paste, from: .panel)
        XCTAssertEqual(outcome, .failed(SnippetMacroError.noFocusedTarget.localizedDescription))
        XCTAssertTrue(recorder.activated.isEmpty)
        XCTAssertTrue(recorder.pastedTo.isEmpty)
        // With another app in front, the panel takes that one.
        front.value = "com.example.mail"
        subject.panelOpened()
        XCTAssertEqual(subject.panelTarget, "com.example.mail")
    }
}

@MainActor
final class AppModelMacroTests: XCTestCase {
    func testAnotherProcesssSaveIsPickedUpAndItsMacrosRegistered() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SnippetBarModel-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appending(path: "data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let defaultsURL = root.appending(path: "defaults.json")
        try Data(#"{"General": {"hello": "world"}}"#.utf8).write(to: defaultsURL)
        let registrar = FakeRegistrar()
        let model = AppModel(environment: ["SNIPPETBAR_DATA_DIRECTORY": data.path], defaultsURL: defaultsURL,
                             registrar: registrar, actions: SnippetActions(observeWorkspace: false), panelCloser: .inertForTests())
        model.start()
        model.start() // idempotent
        XCTAssertTrue(registrar.registered.isEmpty)

        // The CLI's write path, as another process would do it.
        let repository = SnippetRepository(userURL: data.appending(path: "snippets.json"), defaultsURL: defaultsURL)
        var cli = SnippetCLI(storage: RepositoryCLIStorage(repository: repository))
        cli.version = "test"
        XCTAssertEqual(cli.run(["macro", "set", "General", "hello", "ctrl+opt+h"]).exit, .ok)

        let deadline = Date().addingTimeInterval(3)
        while registrar.registered.isEmpty && Date() < deadline {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(Array(registrar.registered.values), [try SnippetShortcut(parsing: "ctrl+opt+h")])
        XCTAssertEqual(model.store?.document.snippet(category: "General", name: "hello")?.shortcut?.canonical, "ctrl+opt+h")

        // An editor that writes the file in place (no rename) is picked up too.
        let file = data.appending(path: "snippets.json")
        let handle = try FileHandle(forWritingTo: file)
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(#"{"General": {"hello": "edited in place"}}"#.utf8))
        try handle.close()
        let second = Date().addingTimeInterval(3)
        while model.store?.document.snippet(category: "General", name: "hello")?.body != "edited in place" && Date() < second {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(model.store?.document.snippet(category: "General", name: "hello")?.body, "edited in place")
        XCTAssertTrue(registrar.registered.isEmpty, "its macro is gone with it")
    }
}

@MainActor
final class SettingsPagesTests: XCTestCase {
    func testAnEditorWhoseSnippetChangedElsewhereIsDetected() throws {
        let snippet = SnippetDocument.Snippet(name: "one", body: "1", shortcut: try SnippetShortcut(parsing: "ctrl+opt+1"))
        let state = SnippetEditorState.edit(category: "A", snippet: snippet)
        let same = SnippetDocument(categories: [.init(name: "A", snippets: [snippet])])
        XCTAssertFalse(state.changedElsewhere(in: same))
        var changedBody = same
        try changedBody.updateSnippet(category: "A", originalName: "one", newCategory: "A", newName: "one", body: "CLI edit")
        XCTAssertTrue(state.changedElsewhere(in: changedBody))
        var changedShortcut = same
        try changedShortcut.setShortcut(category: "A", name: "one", shortcut: nil)
        XCTAssertTrue(state.changedElsewhere(in: changedShortcut))
        XCTAssertTrue(state.changedElsewhere(in: SnippetDocument(categories: [])), "removed elsewhere")
        XCTAssertFalse(SnippetEditorState.add(defaultCategory: "A").changedElsewhere(in: changedBody))
    }

    func testAgentInstructionQuotesThePathAndPointsAtHelp() {
        let path = "/Applications/Snippet Bar.app/Contents/Helpers/snippet-bar"
        let line = SnippetCLILocation.agentInstruction(path: path)
        XCTAssertTrue(line.contains("'\(path)' --help"))
        XCTAssertTrue(line.contains("--json"))
        XCTAssertEqual(SnippetShellQuote.quote("/usr/local/bin/snippet-bar"), "/usr/local/bin/snippet-bar")
        XCTAssertEqual(SnippetShellQuote.quote("/tmp/it's here"), "'/tmp/it'\\''s here'")
        XCTAssertTrue(SnippetCLILocation.path(bundle: .main).hasSuffix("/Contents/Helpers/snippet-bar"))
    }
}
