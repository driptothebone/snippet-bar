import Foundation

/// All post-startup persistence runs FIFO here, including conflict recovery and
/// watcher reads. No work on this queue waits for the main actor: termination
/// can block it while draining writes (including encode, lock, rename and fsync).
final class SnippetPersistenceQueue: @unchecked Sendable {
    enum Outcome: Sendable {
        case saved
        case failed(any Error, recovered: SnippetDocument)
        case reloaded(SnippetDocument)
        case ignored
    }

    struct Completion: Sendable {
        let request: Int
        let generation: Int
        let outcome: Outcome
    }

    private let persistence: any SnippetPersistence
    private let queue = DispatchQueue(label: "SnippetBar.persistence", qos: .utility)
    private let pending = DispatchGroup()
    // These two fields are confined to queue.
    private var lastKnownDocument: SnippetDocument
    private var failedGeneration: Int?
    // Only the completion mailbox crosses queues; protect it independently of IO.
    private let mailboxLock = NSLock()
    private var completions: [Completion] = []

    init(persistence: any SnippetPersistence, initialDocument: SnippetDocument) {
        self.persistence = persistence
        lastKnownDocument = initialDocument
    }

    func save(_ document: SnippetDocument, replacing expected: SnippetDocument,
              request: Int, generation: Int, notify: @escaping @MainActor @Sendable () -> Void) {
        enqueue(request: request, generation: generation, notify: notify) {
            // A failed optimistic edit invalidates every edit based on it, even
            // if an external writer later happens to publish matching content.
            guard self.failedGeneration != generation else { return .ignored }
            do {
                try self.persistence.save(document, replacing: expected)
                self.lastKnownDocument = document
                return .saved
            } catch {
                self.failedGeneration = generation
                // Preserve the last successful state when the file is unreadable.
                // Otherwise show the external writer's state, just as before.
                if let current = try? self.persistence.loadCurrent() {
                    self.lastKnownDocument = current
                }
                return .failed(error, recovered: self.lastKnownDocument)
            }
        }
    }

    func reload(request: Int, generation: Int, notify: @escaping @MainActor @Sendable () -> Void) {
        enqueue(request: request, generation: generation, notify: notify) {
            guard let current = try? self.persistence.loadCurrent() else { return .ignored }
            self.lastKnownDocument = current
            return .reloaded(current)
        }
    }

    private func enqueue(request: Int, generation: Int, notify: @escaping @MainActor @Sendable () -> Void,
                         operation: @escaping @Sendable () -> Outcome) {
        pending.enter()
        queue.async {
            let result = Completion(request: request, generation: generation, outcome: operation())
            self.mailboxLock.withLock { self.completions.append(result) }
            // Completion delivery is not part of the flush barrier. Waiting on
            // the main actor therefore cannot deadlock a successful disk write.
            self.pending.leave()
            DispatchQueue.main.async { notify() }
        }
    }

    func takeCompletions() -> [Completion] {
        mailboxLock.withLock {
            let results = completions
            completions.removeAll(keepingCapacity: true)
            return results
        }
    }

    /// A slow/stuck disk must not hold application termination indefinitely.
    func flush(timeout: TimeInterval) -> Bool {
        pending.wait(timeout: .now() + max(0, timeout)) == .success
    }
}
