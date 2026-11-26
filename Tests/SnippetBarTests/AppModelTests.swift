import Foundation
import XCTest
@testable import SnippetBar

final class AppModelTests: XCTestCase {
    @MainActor
    func testTerminationFlushPersistsLastOptimisticStateInIsolatedDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SnippetBarTermination-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let defaults = root.appending(path: "defaults.json")
        try SnippetDocument(categories: []).encode().write(to: defaults)
        let model = AppModel(environment: ["SNIPPETBAR_DATA_DIRECTORY": root.path], defaultsURL: defaults)
        let store = try XCTUnwrap(model.store)
        try store.addSnippet(category: "General", name: "value", body: "first")
        try store.updateSnippet(category: "General", originalName: "value", newCategory: "General", newName: "value", body: "last")
        XCTAssertTrue(model.flushPendingWrites(timeout: 5))
        let onDisk = try SnippetDocument.decode(Data(contentsOf: root.appending(path: "snippets.json")))
        XCTAssertEqual(onDisk, store.document)
        XCTAssertEqual(onDisk.snippet(category: "General", name: "value")?.body, "last")
    }

    func testArgumentEditorRoundTripsExactStructuredArguments() throws {
        for arguments in [[], [""], ["line one\nline two", "", "👩🏽‍💻", "$(not-a-shell)"], ["two words", "\\", "\""]] {
            XCTAssertEqual(try SnippetArgumentEditor.decode(SnippetArgumentEditor.encode(arguments)), arguments)
        }
    }

    func testArgumentEditorRejectsNonStringArraysAndInvalidJSON() {
        for invalid in ["--flag", "{}", "[1]", "[null]", "[\"unfinished\""] {
            XCTAssertThrowsError(try SnippetArgumentEditor.decode(invalid))
        }
    }

    func testIsolatedDataDirectoryOverridesNormalApplicationSupportPath() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SnippetBarTests-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }

        let location = try SnippetDataLocation.directory(
            environment: ["SNIPPETBAR_DATA_DIRECTORY": root.path],
            fileManager: .default
        )

        XCTAssertTrue(location.path == root.path || location.path == root.path + "/")
        XCTAssertEqual(location.appending(path: "snippets.json").path, root.appending(path: "snippets.json").path)
    }
}
