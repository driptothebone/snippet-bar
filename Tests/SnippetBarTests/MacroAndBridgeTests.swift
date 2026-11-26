import XCTest
import Darwin
@testable import SnippetBar

@MainActor
final class MacroAndBridgeTests: XCTestCase {
    private let document = SnippetDocument(categories: [
        .init(name: "General", snippets: [
            .init(name: "copy", body: "copy body", action: .copy),
            .init(name: "paste", body: "paste body", action: .paste),
            .init(name: "execute", body: "execute body", action: .execute(executable: "/usr/bin/true", arguments: ["--flag"]))
        ])
    ])

    func testLegacyStringCopyDecodesAndNormalizedCodecIncludesOnlyExecuteFields() throws {
        let legacy = try SnippetDocument.decode(Data(#"{"General":{"hello":"world"}}"#.utf8))
        XCTAssertEqual(legacy.categories[0].snippets[0].action, .copy)

        let encoded = try SnippetBridgeResponse(action: "list", snippets: document.allSnippets).encode()
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        let snippets = try XCTUnwrap(object["snippets"] as? [[String: Any]])
        XCTAssertEqual(snippets.count, 3)
        XCTAssertNil(snippets[0]["executable"])
        XCTAssertNil(snippets[1]["arguments"])
        XCTAssertEqual(snippets[2]["executable"] as? String, "/usr/bin/true")
        XCTAssertEqual(snippets[2]["arguments"] as? [String], ["--flag"])
    }

    func testBridgeRejectsUnknownFieldsTypesActionsAndOversizedRequest() throws {
        for request in [
            #"{"schemaVersion":1,"product":"snippet-bar","action":"arbitraryShell"}"#,
            #"{"schemaVersion":1,"product":"snippet-bar","action":"list","extra":true}"#,
            #"{"schemaVersion":true,"product":"snippet-bar","action":"list"}"#,
            #"{"schemaVersion":1,"product":"snippet-bar","action":1}"#,
            #"{"schemaVersion":1,"product":"snippet-bar","action":"copy","category":"General","name":"copy","confirmed":1}"#
        ] {
            XCTAssertThrowsError(try SnippetBridgeRequest.decode(Data(request.utf8)))
        }
        XCTAssertThrowsError(try SnippetBridgeRequest.decode(Data(repeating: 0x20, count: SnippetBridgeProtocol.maximumRequestBytes + 1)))
    }

    func testListAndMutationsReturnNormalizedSnippetsAndLookupUsesCategoryAndName() async throws {
        var service = SnippetBridgeService(document: document, executor: .test())
        let list = try await service.handle(request(#"{"action":"list"}"#))
        XCTAssertEqual(list.snippets.count, 3)

        let update = try await service.handle(request(#"{"action":"update","category":"General","name":"copy","newCategory":"General","newName":"renamed","body":"new","macroAction":"paste"}"#))
        XCTAssertEqual(update.snippets.first(where: { $0.name == "renamed" })?.macroAction, "paste")
        await assertThrowsAsync(try await service.handle(request(#"{"action":"copy","category":"Missing","name":"renamed","confirmed":true}"#)))
    }

    func testCopyRequiresConfirmationAndOnlyRunsStoredCopyAction() async throws {
        var copied: [String] = []
        var service = SnippetBridgeService(document: document, executor: .test(write: { copied.append($0) }))
        await assertThrowsAsync(try await service.handle(request(#"{"action":"copy","category":"General","name":"copy"}"#)))
        await assertNoThrowAsync(try await service.handle(request(#"{"action":"copy","category":"General","name":"copy","confirmed":true}"#)))
        XCTAssertEqual(copied, ["copy body"])
        await assertThrowsAsync(try await service.handle(request(#"{"action":"copy","category":"General","name":"paste","confirmed":true}"#)))
        XCTAssertEqual(copied, ["copy body"])
    }

    func testExecuteRequiresConfirmationStoredActionAndSafeExecutable() async throws {
        var launches: [(String, [String])] = []
        var service = SnippetBridgeService(document: document, executor: .test(launch: { launches.append(($0, $1)) }))
        await assertThrowsAsync(try await service.handle(request(#"{"action":"execute","category":"General","name":"execute"}"#)))
        await assertNoThrowAsync(try await service.handle(request(#"{"action":"execute","category":"General","name":"execute","confirmed":true}"#)))
        XCTAssertEqual(launches.map { $0.0 }, ["/usr/bin/true"])
        await assertThrowsAsync(try await service.handle(request(#"{"action":"execute","category":"General","name":"copy","confirmed":true}"#)))
        XCTAssertThrowsError(try SnippetMacroExecutor.test(launch: { _, _ in }).execute(executable: "relative", arguments: []))
        let unsafeDocument = SnippetDocument(categories: [.init(name: "Unsafe", snippets: [.init(name: "relative", body: "ignored", action: .execute(executable: "relative", arguments: []))])])
        var unsafeService = SnippetBridgeService(document: unsafeDocument, executor: .test(launch: { launches.append(($0, $1)) }))
        await assertThrowsAsync(try await unsafeService.handle(request(#"{"action":"execute","category":"Unsafe","name":"relative","confirmed":true}"#)))
        XCTAssertEqual(launches.count, 1)
    }

    func testPasteFailsClosedUnlessAccessibilityAndExactTargetMatch() async throws {
        var pasted: [String] = []
        var postCount = 0
        var service = SnippetBridgeService(document: document, executor: .test(write: { pasted.append($0) }, trusted: { true }, frontmost: { "com.example.other" }, post: { postCount += 1 }))
        await assertThrowsAsync(try await service.handle(request(#"{"action":"paste","category":"General","name":"paste","confirmed":true,"targetBundleIdentifier":"com.example.expected"}"#)))
        XCTAssertEqual(pasted, [])
        XCTAssertEqual(postCount, 0)

        service = SnippetBridgeService(document: document, executor: .test(write: { pasted.append($0) }, trusted: { false }, frontmost: { "com.example.expected" }, post: { postCount += 1 }))
        await assertThrowsAsync(try await service.handle(request(#"{"action":"paste","category":"General","name":"paste","confirmed":true,"targetBundleIdentifier":"com.example.expected"}"#)))
        XCTAssertEqual(pasted, [])

        service = SnippetBridgeService(document: document, executor: .test(write: { pasted.append($0) }, trusted: { true }, frontmost: { "com.example.expected" }, post: { postCount += 1 }))
        await assertNoThrowAsync(try await service.handle(request(#"{"action":"paste","category":"General","name":"paste","confirmed":true,"targetBundleIdentifier":"com.example.expected"}"#)))
        XCTAssertEqual(pasted, ["paste body"])
        XCTAssertEqual(postCount, 1)
    }

    func testPasteRefusesSecureInputBeforeClipboardAccessAndRechecksBeforeEvent() async throws {
        var secure = true
        var clipboardAccesses = 0
        var events = 0
        let executor = SnippetMacroExecutor(
            temporaryPaste: { _, post in clipboardAccesses += 1; secure = true; try post() },
            isAccessibilityTrusted: { true },
            isSecureInput: { secure },
            frontmostBundleIdentifier: { "com.example.target" },
            postPasteEvent: { events += 1 }
        )
        await assertThrowsAsync(try await executor.paste("body", targetBundleIdentifier: "com.example.target"))
        XCTAssertEqual(clipboardAccesses, 0)
        secure = false
        await assertThrowsAsync(try await executor.paste("body", targetBundleIdentifier: "com.example.target"))
        XCTAssertEqual(clipboardAccesses, 1)
        XCTAssertEqual(events, 0)
    }

    func testAccessibilityErrorExplainsWhereToGrantPermission() {
        XCTAssertTrue(SnippetMacroError.accessibilityRequired.localizedDescription.contains("System Settings"))
        XCTAssertTrue(SnippetMacroError.accessibilityRequired.localizedDescription.contains("Privacy & Security"))
    }

    func testPasteWithNoFrontmostApplicationDoesNotTouchClipboard() async throws {
        let executor = SnippetMacroExecutor.test(write: { _ in XCTFail("No clipboard access") }, frontmost: { nil }, post: { XCTFail("No event") })
        await assertThrowsAsync(try await executor.paste("body", targetBundleIdentifier: "com.example.target"))
    }

    func testPasteRechecksFocusImmediatelyBeforePostingEvent() async throws {
        var target = "com.example.target"
        var posted = false
        let executor = SnippetMacroExecutor(
            writeToPasteboard: { _ in XCTFail("No copy") },
            temporaryPaste: { _, event in target = "com.example.other"; try event() },
            isAccessibilityTrusted: { true },
            isSecureInput: { false },
            frontmostBundleIdentifier: { target },
            postPasteEvent: { posted = true },
            launchProcess: { _, _ in XCTFail("No launch") }
        )
        await assertThrowsAsync(try await executor.paste("body", targetBundleIdentifier: "com.example.target"))
        XCTAssertFalse(posted)
    }

    func testPreviewExecuteReturnsOnlyStoredStructuredCommandAndResponseIsBounded() async throws {
        var service = SnippetBridgeService(document: document, executor: .test())
        let response = try await service.handle(request(#"{"action":"preview-execute","category":"General","name":"execute"}"#))
        XCTAssertEqual(response.executable, "/usr/bin/true")
        XCTAssertEqual(response.arguments, ["--flag"])
        await assertThrowsAsync(try await service.handle(request(#"{"action":"preview-execute","category":"General","name":"copy"}"#)))
        XCTAssertThrowsError(try SnippetBridgeResponse(action: "list", snippets: [.init(category: "a", name: "b", body: String(repeating: "x", count: SnippetBridgeProtocol.maximumResponseBytes))]).encode())
    }

    func testBridgeStopsReadingAtRequestLimitWithoutConsumingRestOfFile() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let inputURL = root.appending(path: "request.json")
        try Data(repeating: 0x20, count: SnippetBridgeProtocol.maximumRequestBytes * 2).write(to: inputURL)
        let input = try FileHandle(forReadingFrom: inputURL)
        defer { try? input.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: ".build/debug/SnippetBar")
        process.arguments = ["--dashboard-bridge"]
        process.environment = ["SNIPPETBAR_DATA_DIRECTORY": root.appending(path: "unused").path]
        process.standardInput = input
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 64)
        XCTAssertEqual(try input.offset(), UInt64(SnippetBridgeProtocol.maximumRequestBytes + 1))
    }

    func testBridgeMutationRefusesConcurrentWriterWithoutChangingData() throws {
        try withBridgeFixture { executable, root, userURL in
            let original = Data(#"{"General":{"original":"preserve"}}"#.utf8)
            try original.write(to: userURL)
            let lock = Darwin.open(root.path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            XCTAssertGreaterThanOrEqual(lock, 0)
            defer { _ = Darwin.close(lock) }
            XCTAssertEqual(flock(lock, LOCK_EX | LOCK_NB), 0)
            let blocked = try runBridge(executable, root: root, fields: #"{"action":"add","category":"General","name":"new","body":"text"}"#)
            XCTAssertEqual(blocked.status, 65)
            XCTAssertEqual(try Data(contentsOf: userURL), original)
            XCTAssertEqual(flock(lock, LOCK_UN), 0)
            let accepted = try runBridge(executable, root: root, fields: #"{"action":"add","category":"General","name":"new","body":"text"}"#)
            XCTAssertEqual(accepted.status, 0)
            XCTAssertEqual(try SnippetDocument.decode(Data(contentsOf: userURL)).allSnippets.count, 2)
        }
    }

    func testRejectedBridgeMutationDoesNotSeedMissingRepository() throws {
        try withBridgeFixture { executable, root, userURL in
            let result = try runBridge(executable, root: root, fields: #"{"action":"add","category":"General","body":"text"}"#)
            XCTAssertEqual(result.status, 64)
            XCTAssertFalse(FileManager.default.fileExists(atPath: userURL.path))
        }
    }

    func testOversizedBridgeResponseDoesNotCommitMutation() throws {
        try withBridgeFixture { executable, root, userURL in
            let original = SnippetDocument(categories: [.init(name: "General", snippets: [
                .init(name: "large", body: String(repeating: "x", count: SnippetBridgeProtocol.maximumResponseBytes))
            ])])
            let data = try original.encode()
            try data.write(to: userURL)
            let result = try runBridge(executable, root: root, fields: #"{"action":"add","category":"General","name":"new","body":"text"}"#)
            XCTAssertEqual(result.status, 64)
            XCTAssertEqual(try Data(contentsOf: userURL), data)
            XCTAssertTrue(result.output.isEmpty)
        }
    }

    func testExecutedProcessCannotWriteIntoBridgeProtocolStreams() throws {
        try withBridgeFixture { executable, root, userURL in
            let marker = root.appending(path: "child-finished")
            let command = SnippetDocument(categories: [.init(name: "General", snippets: [
                .init(name: "execute", body: "unused", action: .execute(executable: "/bin/sh", arguments: [
                    "-c", "printf 'macro stdout'; printf 'macro stderr' >&2; printf done > \"$1\"", "fixture", marker.path
                ]))
            ])])
            try command.encode().write(to: userURL)
            let result = try runBridge(executable, root: root, fields: #"{"action":"execute","category":"General","name":"execute","confirmed":true}"#)
            XCTAssertEqual(result.status, 0)
            let deadline = Date().addingTimeInterval(3)
            while !FileManager.default.fileExists(atPath: marker.path), Date() < deadline {
                Thread.sleep(forTimeInterval: 0.01)
            }
            XCTAssertTrue(FileManager.default.fileExists(atPath: marker.path))
            let output = try Data(contentsOf: root.appending(path: "output.json"))
            XCTAssertNoThrow(try JSONSerialization.jsonObject(with: output))
            XCTAssertEqual(try Data(contentsOf: root.appending(path: "error.txt")), Data())
        }
    }

    private func withBridgeFixture(_ body: (URL, URL, URL) throws -> Void) throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let contents = root.appending(path: "Fixture.app/Contents")
        try FileManager.default.createDirectory(at: contents.appending(path: "MacOS"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: contents.appending(path: "Resources"), withIntermediateDirectories: true)
        let source = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: ".build/debug/SnippetBar")
        let executable = contents.appending(path: "MacOS/SnippetBar")
        try FileManager.default.copyItem(at: source, to: executable)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleExecutable": "SnippetBar", "CFBundleIdentifier": "com.example.bridge-fixture"], format: .xml, options: 0).write(to: contents.appending(path: "Info.plist"))
        try Data(#"{"General":{"example":"text"}}"#.utf8).write(to: contents.appending(path: "Resources/snippets.json"))
        try body(executable, root, root.appending(path: "snippets.json"))
    }

    private func runBridge(_ executable: URL, root: URL, fields: String) throws -> (status: Int32, output: Data) {
        let inputURL = root.appending(path: "input.json")
        try Data("{\"schemaVersion\":1,\"product\":\"snippet-bar\",\(fields.dropFirst().dropLast())}".utf8).write(to: inputURL)
        let outputURL = root.appending(path: "output.json")
        let errorURL = root.appending(path: "error.txt")
        FileManager.default.createFile(atPath: outputURL.path, contents: nil)
        FileManager.default.createFile(atPath: errorURL.path, contents: nil)
        let input = try FileHandle(forReadingFrom: inputURL)
        let output = try FileHandle(forWritingTo: outputURL)
        let error = try FileHandle(forWritingTo: errorURL)
        defer { try? input.close(); try? output.close(); try? error.close() }
        let process = Process()
        process.executableURL = executable
        process.arguments = ["--dashboard-bridge"]
        process.environment = ["SNIPPETBAR_DATA_DIRECTORY": root.path]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = error
        try process.run()
        process.waitUntilExit()
        return (process.terminationStatus, try Data(contentsOf: outputURL))
    }

    private func assertThrowsAsync<T>(_ expression: @autoclosure @MainActor () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
        do { _ = try await expression(); XCTFail("Expected rejection", file: file, line: line) } catch {}
    }

    private func assertNoThrowAsync<T>(_ expression: @autoclosure @MainActor () async throws -> T, file: StaticString = #filePath, line: UInt = #line) async {
        do { _ = try await expression() } catch { XCTFail("Unexpected rejection: \(error)", file: file, line: line) }
    }

    private func request(_ fields: String) throws -> SnippetBridgeRequest {
        try SnippetBridgeRequest.decode(Data("{\"schemaVersion\":1,\"product\":\"snippet-bar\",\(fields.dropFirst().dropLast())}".utf8))
    }
}
