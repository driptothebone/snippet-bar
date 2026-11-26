import Foundation
import Observation

protocol SnippetPersistence: Sendable {
    func load() throws -> SnippetDocument
    func save(_ document: SnippetDocument, replacing expected: SnippetDocument) throws
    /// The document as it is now, without seeding anything (a reload after
    /// another process, such as the `snippet-bar` CLI, saved).
    func loadCurrent() throws -> SnippetDocument
}

extension SnippetPersistence {
    func loadCurrent() throws -> SnippetDocument { try load() }
}

@MainActor
@Observable
final class SnippetStore {
    @ObservationIgnored private let persistenceQueue: SnippetPersistenceQueue
    @ObservationIgnored private var request = 0
    @ObservationIgnored private var generation = 0
    /// Asynchronous disk failures use the manager's existing save-error alert.
    private(set) var saveError: (any Error)?

    func clearSaveError() { saveError = nil }
    func reportSaveError(_ error: any Error) { saveError = error }

    private(set) var document: SnippetDocument {
        willSet { if newValue != document { willChange?(document, newValue) } }
        didSet { if document != oldValue { onChange?(document) } }
    }
    /// Called after every change: an edit here or a reload of another
    /// process's save (the macros re-register from it).
    @ObservationIgnored var onChange: ((SnippetDocument) -> Void)?
    @ObservationIgnored var willChange: ((SnippetDocument, SnippetDocument) -> Void)?

    init(persistence: any SnippetPersistence, initialDocument: SnippetDocument) {
        persistenceQueue = SnippetPersistenceQueue(persistence: persistence, initialDocument: initialDocument)
        document = initialDocument
    }

    convenience init(persistence: any SnippetPersistence) throws {
        try self.init(persistence: persistence, initialDocument: persistence.load())
    }

    func addSnippet(category: String, name: String, body: String, action: SnippetDocument.Action = .copy,
                    shortcut: SnippetShortcut? = nil, kind: SnippetDocument.Kind = .text) throws {
        try commit { try $0.addSnippet(category: category, name: name, body: body, action: action, shortcut: shortcut, kind: kind) }
    }

    func updateSnippet(
        category: String,
        originalName: String,
        newCategory: String,
        newName: String,
        body: String,
        action: SnippetDocument.Action = .copy,
        shortcut: SnippetDocument.ShortcutEdit = .keep,
        kind: SnippetDocument.Kind? = nil
    ) throws {
        try commit {
            try $0.updateSnippet(
                category: category,
                originalName: originalName,
                newCategory: newCategory,
                newName: newName,
                body: body,
                action: action,
                shortcut: shortcut, kind: kind
            )
        }
    }

    /// The flag travels with the document through the usual queued, stale-checked save.
    /// A deletion after migration therefore remains a deletion on every launch.
    func migrateSwitchesIfNeeded() throws {
        guard !document.switchMigrationCompleted else { return }
        try commit { document in
            if document.switchCount == 0 {
                var category = "Mac"
                var suffix = 2
                while document.snippet(category: category, name: "Keep Mac Awake") != nil {
                    category = "Mac \(suffix)"
                    suffix += 1
                }
                try document.addSnippet(category: category, name: "Keep Mac Awake", body: "caffeinate", kind: .switch)
            }
            document.switchMigrationCompleted = true
        }
    }

    func setShortcut(category: String, name: String, shortcut: SnippetShortcut?) throws {
        try commit { try $0.setShortcut(category: category, name: name, shortcut: shortcut) }
    }

    /// Serialized with saves so a watcher event cannot read an intermediate
    /// app save over pending optimistic edits. Unreadable files keep the UI.
    func reload() {
        processCompletions()
        request += 1
        persistenceQueue.reload(request: request, generation: generation) { [weak self] in
            self?.processCompletions()
        }
    }

    /// Used by applicationWillTerminate. The barrier waits for disk work, not
    /// main-actor callbacks; drain those locally even when the deadline expires.
    @discardableResult
    func flushPendingWrites(timeout: TimeInterval = 5) -> Bool {
        let flushed = persistenceQueue.flush(timeout: timeout)
        processCompletions()
        return flushed
    }

    func deleteSnippet(category: String, name: String) throws {
        try commit { try $0.deleteSnippet(category: category, name: name) }
    }

    private func commit(_ mutation: (inout SnippetDocument) throws -> Void) throws {
        processCompletions()
        let expected = document
        var candidate = expected
        try mutation(&candidate)
        request += 1
        persistenceQueue.save(candidate, replacing: expected, request: request, generation: generation) { [weak self] in
            self?.processCompletions()
        }
        document = candidate
    }

    private func processCompletions() {
        for completion in persistenceQueue.takeCompletions() {
            switch completion.outcome {
            case .saved, .ignored: break
            case let .failed(error, recovered):
                guard completion.generation == generation else { continue }
                // Every pending edit in this generation depended on the failed
                // edit. The queue discards them; future edits use recovered state.
                generation += 1
                document = recovered
                saveError = error
            case let .reloaded(current):
                // A later optimistic edit must never be replaced by an older read.
                if completion.request == request { document = current }
            }
        }
    }
}
