import XCTest
@testable import SnippetBar

@MainActor
final class SnippetStoreTests: XCTestCase {
    private func repository() -> (URL, SnippetRepository) {
        let root = FileManager.default.temporaryDirectory.appending(path: "SnippetStoreTests-\(UUID().uuidString)")
        return (root, SnippetRepository(userURL: root.appending(path: "snippets.json"), defaultsURL: root.appending(path: "unused.json")))
    }

    func testStaleStoreCannotOverwriteAnotherWritersSnippets() throws {
        let (root, repository) = repository()
        defer { try? FileManager.default.removeItem(at: root) }
        try repository.save(SnippetDocument(categories: []))
        let first = try SnippetStore(persistence: repository)
        let stale = try SnippetStore(persistence: repository)
        try first.addSnippet(category: "General", name: "first", body: "keep me")
        XCTAssertTrue(first.flushPendingWrites())
        try stale.addSnippet(category: "General", name: "second", body: "stale edit")
        XCTAssertTrue(stale.flushPendingWrites())
        XCTAssertEqual(stale.saveError as? SnippetRepositoryError, .documentChanged)
        XCTAssertEqual(try repository.load(), first.document)
        XCTAssertEqual(stale.document, first.document)
        XCTAssertNil(stale.document.snippet(category: "General", name: "second"))
        stale.clearSaveError()
        try stale.addSnippet(category: "General", name: "retry", body: "new edit")
        XCTAssertTrue(stale.flushPendingWrites())
        XCTAssertNil(stale.saveError)
        XCTAssertEqual(try repository.load(), stale.document)
    }

    func testReloadPicksUpAnotherProcesssSaveAndReportsTheChange() throws {
        let (root, repository) = repository()
        defer { try? FileManager.default.removeItem(at: root) }
        try repository.save(SnippetDocument(categories: []))
        let store = try SnippetStore(persistence: repository)
        var changes: [SnippetDocument] = []
        store.onChange = { changes.append($0) }
        store.reload()
        XCTAssertTrue(store.flushPendingWrites())
        XCTAssertTrue(changes.isEmpty)
        var external = try repository.load()
        try external.addSnippet(category: "CLI", name: "added", body: "from the command line",
                                shortcut: try SnippetShortcut(parsing: "ctrl+opt+9"))
        try repository.save(external)
        store.reload()
        XCTAssertTrue(store.flushPendingWrites())
        XCTAssertEqual(store.document, external)
        XCTAssertEqual(changes, [external])
        try store.addSnippet(category: "CLI", name: "app", body: "from the app")
        XCTAssertTrue(store.flushPendingWrites())
        XCTAssertEqual(try repository.load().categories[0].snippets.map(\.name), ["added", "app"])
    }

    func testCorruptionAfterLoadIsNotOverwrittenByAnOpenStore() throws {
        let (root, repository) = repository()
        defer { try? FileManager.default.removeItem(at: root) }
        let initial = SnippetDocument(categories: [])
        try repository.save(initial)
        let store = try SnippetStore(persistence: repository)
        let damaged = Data("{partial external edit".utf8)
        try damaged.write(to: repository.userURL)
        try store.addSnippet(category: "General", name: "new", body: "body")
        XCTAssertTrue(store.flushPendingWrites())
        XCTAssertNotNil(store.saveError)
        XCTAssertEqual(try Data(contentsOf: repository.userURL), damaged)
        XCTAssertEqual(store.document, initial)
    }

    func testFailedSaveRollsBackOptimisticMutationAndSurfacesError() throws {
        let initial = SnippetDocument(categories: [
            .init(name: "Git", snippets: [.init(name: "status", body: "git status")]),
        ])
        let persistence = RecordingPersistence(document: initial, saveError: TestError.cannotSave)
        let store = SnippetStore(persistence: persistence, initialDocument: initial)
        try store.addSnippet(category: "Git", name: "log", body: "git log")
        XCTAssertNotNil(store.document.snippet(category: "Git", name: "log"))
        XCTAssertTrue(store.flushPendingWrites())
        XCTAssertEqual(store.saveError as? TestError, .cannotSave)
        XCTAssertEqual(store.document, initial)
        XCTAssertEqual(persistence.savedDocuments.count, 1)
    }

    func testSaveDoesNotPerformPersistenceOnMainThread() throws {
        let persistence = RecordingPersistence(document: SnippetDocument(categories: []))
        let store = SnippetStore(persistence: persistence, initialDocument: persistence.loadedDocument)
        try store.addSnippet(category: "General", name: "hello", body: "world")
        XCTAssertTrue(store.flushPendingWrites())
        XCTAssertEqual(persistence.saveThreads, [false])
        XCTAssertEqual(persistence.savedDocuments.last, store.document)
    }

    func testAsyncSaveFailureIsDeliveredWithoutExplicitFlush() async throws {
        let initial = SnippetDocument(categories: [])
        let persistence = RecordingPersistence(document: initial, saveError: TestError.cannotSave)
        let store = SnippetStore(persistence: persistence, initialDocument: initial)
        try store.addSnippet(category: "General", name: "hello", body: "world")
        let deadline = ProcessInfo.processInfo.systemUptime + 2
        while store.saveError == nil && ProcessInfo.processInfo.systemUptime < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        XCTAssertEqual(store.saveError as? TestError, .cannotSave)
        XCTAssertEqual(store.document, initial)
        XCTAssertEqual(persistence.saveThreads, [false])
    }

    func testConflictRecoveryDoesNotReadPersistenceOnMainThread() throws {
        let initial = SnippetDocument(categories: [])
        let persistence = RecordingPersistence(document: initial, saveError: SnippetRepositoryError.documentChanged)
        let store = SnippetStore(persistence: persistence, initialDocument: initial)
        try store.addSnippet(category: "General", name: "hello", body: "world")
        XCTAssertTrue(store.flushPendingWrites())
        XCTAssertEqual(persistence.readThreads, [false])
        XCTAssertEqual(store.saveError as? SnippetRepositoryError, .documentChanged)
    }

    func testRapidSavesStayOrderedAndPublishImmediatelyWhileWriterIsBlocked() throws {
        let (root, repository) = repository()
        defer { try? FileManager.default.removeItem(at: root) }
        let initial = SnippetDocument(categories: [])
        try repository.save(initial)
        let gate = GatedPersistence(repository: repository)
        defer { gate.release.signal() }
        let store = SnippetStore(persistence: gate, initialDocument: initial)
        try store.addSnippet(category: "General", name: "value", body: "0")
        XCTAssertEqual(gate.entered.wait(timeout: .now() + 5), .success)
        for value in 1...30 {
            try store.updateSnippet(category: "General", originalName: "value", newCategory: "General", newName: "value", body: String(value))
            XCTAssertEqual(store.document.snippet(category: "General", name: "value")?.body, String(value))
        }
        let last = store.document
        XCTAssertEqual(try repository.load(), initial)
        gate.release.signal()
        XCTAssertTrue(store.flushPendingWrites())
        XCTAssertEqual(gate.savedBodies, (0...30).map(String.init))
        XCTAssertEqual(try repository.load(), last)
        XCTAssertNil(store.saveError)
    }

    func testExternalEditBetweenQueuedSavesInvalidatesAllDependentEdits() throws {
        let (root, repository) = repository()
        defer { try? FileManager.default.removeItem(at: root) }
        let initial = SnippetDocument(categories: [])
        try repository.save(initial)
        let gate = GatedPersistence(repository: repository)
        defer { gate.release.signal() }
        let store = SnippetStore(persistence: gate, initialDocument: initial)
        try store.addSnippet(category: "General", name: "value", body: "first")
        XCTAssertEqual(gate.entered.wait(timeout: .now() + 5), .success)
        try store.updateSnippet(category: "General", originalName: "value", newCategory: "General", newName: "value", body: "last")
        var external = initial
        try external.addSnippet(category: "CLI", name: "external", body: "keep me")
        try repository.save(external)
        gate.release.signal()
        XCTAssertTrue(store.flushPendingWrites())
        XCTAssertEqual(store.saveError as? SnippetRepositoryError, .documentChanged)
        XCTAssertEqual(gate.savedBodies, ["first"])
        XCTAssertEqual(try repository.load(), external)
        XCTAssertEqual(store.document, external)
    }

    func testExternalEditAfterFirstSaveRejectsLaterQueuedSnapshots() throws {
        let (root, repository) = repository()
        defer { try? FileManager.default.removeItem(at: root) }
        let initial = SnippetDocument(categories: [])
        try repository.save(initial)
        let gate = GatedPersistence(repository: repository, blockSave: 2)
        defer { gate.release.signal() }
        let store = SnippetStore(persistence: gate, initialDocument: initial)
        try store.addSnippet(category: "General", name: "value", body: "first")
        XCTAssertTrue(store.flushPendingWrites())
        try store.updateSnippet(category: "General", originalName: "value", newCategory: "General", newName: "value", body: "second")
        XCTAssertEqual(gate.entered.wait(timeout: .now() + 5), .success)
        try store.updateSnippet(category: "General", originalName: "value", newCategory: "General", newName: "value", body: "last")
        var external = try repository.load()
        try external.addSnippet(category: "CLI", name: "external", body: "keep me")
        try repository.save(external)
        gate.release.signal()
        XCTAssertTrue(store.flushPendingWrites())
        XCTAssertEqual(store.saveError as? SnippetRepositoryError, .documentChanged)
        XCTAssertEqual(gate.savedBodies, ["first", "second"])
        XCTAssertEqual(try repository.load(), external)
        XCTAssertEqual(store.document, external)
    }

    func testWatcherReloadCannotPublishAnIntermediateSaveOverLatestOptimisticEdit() throws {
        let (root, repository) = repository()
        defer { try? FileManager.default.removeItem(at: root) }
        let initial = SnippetDocument(categories: [])
        try repository.save(initial)
        let gate = GatedPersistence(repository: repository)
        defer { gate.release.signal() }
        let store = SnippetStore(persistence: gate, initialDocument: initial)
        try store.addSnippet(category: "General", name: "value", body: "first")
        XCTAssertEqual(gate.entered.wait(timeout: .now() + 5), .success)
        store.reload()
        try store.updateSnippet(category: "General", originalName: "value", newCategory: "General", newName: "value", body: "last")
        var published: [String] = []
        store.onChange = { published.append($0.snippet(category: "General", name: "value")?.body ?? "missing") }
        gate.release.signal()
        XCTAssertTrue(store.flushPendingWrites())
        XCTAssertTrue(published.isEmpty)
        XCTAssertEqual(store.document.snippet(category: "General", name: "value")?.body, "last")
        XCTAssertEqual(try repository.load(), store.document)
    }

    func testFlushHasBoundedDeadlineAndCanThenDrainLastStateWithoutMainCallbacks() throws {
        let (root, repository) = repository()
        defer { try? FileManager.default.removeItem(at: root) }
        let initial = SnippetDocument(categories: [])
        try repository.save(initial)
        let gate = GatedPersistence(repository: repository)
        defer { gate.release.signal() }
        let store = SnippetStore(persistence: gate, initialDocument: initial)
        try store.addSnippet(category: "General", name: "value", body: "first")
        XCTAssertEqual(gate.entered.wait(timeout: .now() + 5), .success)
        try store.updateSnippet(category: "General", originalName: "value", newCategory: "General", newName: "value", body: "last")
        let start = ProcessInfo.processInfo.systemUptime
        XCTAssertFalse(store.flushPendingWrites(timeout: 0.02))
        XCTAssertLessThan(ProcessInfo.processInfo.systemUptime - start, 1)
        gate.release.signal()
        // This synchronous wait keeps the main actor blocked just like termination.
        XCTAssertTrue(store.flushPendingWrites(timeout: 5))
        XCTAssertEqual(try repository.load(), store.document)
        XCTAssertEqual(store.document.snippet(category: "General", name: "value")?.body, "last")
    }

    func testOversizedMutationPreservesDiskAndRollsBackPublishedDocument() throws {
        let (root, repository) = repository()
        defer { try? FileManager.default.removeItem(at: root) }
        let initial = SnippetDocument(categories: [
            .init(name: "General", snippets: [.init(name: "hello", body: "world")]),
        ])
        try repository.save(initial)
        let originalBytes = try Data(contentsOf: repository.userURL)
        let store = SnippetStore(persistence: repository, initialDocument: initial)
        try store.addSnippet(category: "General", name: "oversized", body: String(repeating: "x", count: SnippetRepository.maximumDocumentBytes))
        XCTAssertTrue(store.flushPendingWrites())
        XCTAssertEqual(store.saveError as? SnippetRepositoryError, .userFileIsTooLarge)
        XCTAssertEqual(store.document, initial)
        XCTAssertEqual(try Data(contentsOf: repository.userURL), originalBytes)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["snippets.json"])
    }
}

private enum TestError: Error { case cannotSave }

private final class RecordingPersistence: SnippetPersistence, @unchecked Sendable {
    let loadedDocument: SnippetDocument
    let saveError: (any Error)?
    private let lock = NSLock()
    private var documents: [SnippetDocument] = []
    private var savesOnMain: [Bool] = []
    private var readsOnMain: [Bool] = []
    var savedDocuments: [SnippetDocument] { lock.withLock { documents } }
    var saveThreads: [Bool] { lock.withLock { savesOnMain } }
    var readThreads: [Bool] { lock.withLock { readsOnMain } }

    init(document: SnippetDocument, saveError: (any Error)? = nil) {
        loadedDocument = document
        self.saveError = saveError
    }

    func load() throws -> SnippetDocument { loadedDocument }
    func loadCurrent() throws -> SnippetDocument {
        lock.withLock { readsOnMain.append(Thread.isMainThread) }
        return loadedDocument
    }
    func save(_ document: SnippetDocument, replacing expected: SnippetDocument) throws {
        lock.withLock {
            savesOnMain.append(Thread.isMainThread)
            documents.append(document)
        }
        if let saveError { throw saveError }
    }
}

/// Blocks a selected real repository save before encoding/locking, with a
/// deadline so a failing test cannot strand a worker or hang the suite.
private final class GatedPersistence: SnippetPersistence, @unchecked Sendable {
    let repository: SnippetRepository
    private let blockSave: Int
    let entered = DispatchSemaphore(value: 0)
    let release = DispatchSemaphore(value: 0)
    private let lock = NSLock()
    private var bodies: [String] = []
    var savedBodies: [String] { lock.withLock { bodies } }

    init(repository: SnippetRepository, blockSave: Int = 1) {
        self.repository = repository
        self.blockSave = blockSave
    }
    func load() throws -> SnippetDocument { try repository.load() }
    func loadCurrent() throws -> SnippetDocument { try repository.loadCurrent() }
    func save(_ document: SnippetDocument, replacing expected: SnippetDocument) throws {
        let shouldBlock = lock.withLock {
            bodies.append(document.snippet(category: "General", name: "value")?.body ?? "missing")
            return bodies.count == blockSave
        }
        if shouldBlock {
            entered.signal()
            guard release.wait(timeout: .now() + 10) == .success else { throw TestError.cannotSave }
        }
        try repository.save(document, replacing: expected)
    }
}
