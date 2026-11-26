import AppKit
import Darwin
import XCTest
@testable import SnippetBar

/// macOS only (needs AppKit): the running app's side of `snippet-bar paste`
/// (#21), against a private temp folder, an inert pasteboard and a fake
/// frontmost app. The command's side runs everywhere (CLIParityTests).
@MainActor
final class CLIAppRequestTests: XCTestCase {
    private final class Recorder {
        var copied: [String] = []
        var pastedTo: [String] = []
        var activated: [String] = []
        var reports: [String] = []
    }

    private final class Front {
        var value: String?
        init(_ value: String?) { self.value = value }
    }

    private func actions(_ recorder: Recorder, front: Front, trusted: Bool = true, secure: Bool = false,
                         activatesTarget: Bool = true) -> SnippetActions {
        var seams = SnippetActions.Seams()
        seams.executor = {
            SnippetMacroExecutor(writeToPasteboard: { recorder.copied.append($0) },
                                 temporaryPaste: { _, post in try post() },
                                 isAccessibilityTrusted: { trusted }, isSecureInput: { secure },
                                 frontmostBundleIdentifier: { front.value },
                                 postPasteEvent: { recorder.pastedTo.append(front.value ?? "") },
                                 launchProcess: { _, _ in },
                                 snippetBarBundleIdentifier: "com.driptothebone.snippetbar")
        }
        seams.frontmostBundleIdentifier = { front.value }
        seams.report = { recorder.reports.append($0) }
        seams.activate = { target in
            recorder.activated.append(target)
            if activatesTarget { front.value = target }
        }
        return SnippetActions(seams: seams, ownBundleIdentifier: "com.driptothebone.snippetbar", observeWorkspace: false)
    }

    private let paste = SnippetDocument.Snippet(name: "Signature", body: "Best, Alex", action: .paste)

    func testPasteGoesToTheNamedAppAfterBringingItForward() async {
        let recorder = Recorder()
        let front = Front("com.example.terminal")
        let outcome = await actions(recorder, front: front).pasteRequested(paste, into: "com.example.editor")
        XCTAssertEqual(outcome, .pasted)
        XCTAssertEqual(recorder.activated, ["com.example.editor"])
        XCTAssertEqual(recorder.pastedTo, ["com.example.editor"], "never into the app the command ran in")
        XCTAssertTrue(recorder.reports.isEmpty, "the command prints a refusal; the app shows no alert")
    }

    func testPasteKeepsEveryGuard() async {
        // The named app never comes to the front: nothing is pasted.
        var recorder = Recorder()
        var outcome = await actions(recorder, front: Front("com.example.terminal"), activatesTarget: false)
            .pasteRequested(paste, into: "com.example.editor")
        XCTAssertEqual(outcome, .failed(SnippetMacroError.noFocusedTarget.localizedDescription))
        XCTAssertTrue(recorder.pastedTo.isEmpty)
        // Accessibility off, Secure Input on: refused, with the app's own reason.
        recorder = Recorder()
        outcome = await actions(recorder, front: Front("com.example.editor"), trusted: false).pasteRequested(paste, into: "com.example.editor")
        XCTAssertEqual(outcome, .failed(SnippetMacroError.accessibilityRequired.localizedDescription))
        outcome = await actions(recorder, front: Front("com.example.editor"), secure: true).pasteRequested(paste, into: "com.example.editor")
        XCTAssertEqual(outcome, .failed(SnippetMacroError.secureInput.localizedDescription))
        // Snippet Bar itself is never a target.
        outcome = await actions(recorder, front: Front("com.driptothebone.snippetbar")).pasteRequested(paste, into: "com.driptothebone.snippetbar")
        XCTAssertEqual(outcome, .failed(SnippetMacroError.noFocusedTarget.localizedDescription))
        XCTAssertTrue(recorder.pastedTo.isEmpty)
        // Only a Paste snippet.
        outcome = await actions(recorder, front: Front("com.example.editor"))
            .pasteRequested(.init(name: "c", body: "x", action: .copy), into: "com.example.editor")
        XCTAssertEqual(outcome, .failed("That is not a Paste snippet."))
        XCTAssertTrue(recorder.pastedTo.isEmpty)
    }

    // MARK: AppModel

    private func makeModel(root: URL, recorder: Recorder, front: Front, trusted: Bool = true) throws -> AppModel {
        let defaults = root.appending(path: "defaults.json")
        let document = #"{"$snippetBar": {"switchMigration": true}, "Test": {"Signature": {"body": "Best, Alex", "action": "paste"}, "Plain": "copy me"}}"#
        try Data(document.utf8).write(to: defaults)
        let model = AppModel(environment: ["SNIPPETBAR_DATA_DIRECTORY": root.appending(path: "data").path], defaultsURL: defaults,
                             actions: actions(recorder, front: front, trusted: trusted), panelCloser: .inertForTests())
        model.resumeSwitches() // this copy stays: it takes requests from now on
        return model
    }

    private func waitForResult(_ id: String, in directory: URL) async -> PasteResult? {
        for _ in 0..<200 {
            if let result = PasteRequestBox.takeResult(id: id, in: directory) { return result }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return nil
    }

    private func post(_ model: AppModel, name: String = "Signature", body: String = "Best, Alex", target: String = "com.example.editor",
                      created: Date = Date()) throws -> (id: String, directory: URL) {
        let directory = try XCTUnwrap(model.dataDirectory)
        let id = UUID().uuidString
        _ = try PasteRequestBox.post(PasteRequest(id: id, fingerprint: PasteRequestBox.fingerprint(category: "Test", name: name, body: body),
                                                  target: target, created: created.timeIntervalSince1970), in: directory)
        return (id, directory)
    }

    func testTheAppTakesAPasteRequestPastesAndWritesTheResult() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "CLIAppRequestTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = Recorder()
        let model = try makeModel(root: root, recorder: recorder, front: Front("com.example.terminal"))
        let request = try post(model)
        model.takeRequests()
        let result = await waitForResult(request.id, in: request.directory)
        XCTAssertEqual(result, PasteResult(id: request.id, ok: true, message: ""))
        XCTAssertEqual(recorder.pastedTo, ["com.example.editor"])
        XCTAssertTrue(PasteRequestBox.pending(in: request.directory).isEmpty, "taken exactly once")
    }

    func testTheAppReportsARefusalAndDoesNotPaste() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "CLIAppRequestTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = Recorder()
        let model = try makeModel(root: root, recorder: recorder, front: Front("com.example.editor"), trusted: false)
        let request = try post(model)
        model.takeRequests()
        let result = await waitForResult(request.id, in: request.directory)
        XCTAssertEqual(result?.ok, false)
        XCTAssertEqual(result?.message, SnippetMacroError.accessibilityRequired.localizedDescription)
        XCTAssertTrue(recorder.pastedTo.isEmpty)
    }

    func testTheAppIgnoresRequestsThatNameNothingSavedOrAreOld() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "CLIAppRequestTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: root) }
        let recorder = Recorder()
        let model = try makeModel(root: root, recorder: recorder, front: Front("com.example.editor"))
        let changedText = try post(model, body: "something else")
        let copySnippet = try post(model, name: "Plain", body: "copy me")
        let old = try post(model, created: Date().addingTimeInterval(-3600))
        model.takeRequests()
        try? await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(recorder.pastedTo.isEmpty, "nothing pasted")
        XCTAssertNil(PasteRequestBox.takeResult(id: changedText.id, in: changedText.directory))
        XCTAssertNil(PasteRequestBox.takeResult(id: copySnippet.id, in: changedText.directory))
        XCTAssertNil(PasteRequestBox.takeResult(id: old.id, in: changedText.directory))
        XCTAssertEqual(PasteRequestBox.pending(in: changedText.directory).count, 2, "an unmatched request waits for a later change; the old one is dropped")
    }
}
