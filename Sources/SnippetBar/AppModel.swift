import AppKit
import Darwin
import Foundation
import Observation

@MainActor
@Observable
final class AppModel {
    /// The app's one model. SwiftUI may evaluate an App's `@State` initial
    /// values more than once; hot keys and the file watcher must exist once.
    static let shared = AppModel()

    let store: SnippetStore?
    let loadError: String?
    /// The folder holding snippets.json (shown in Settings › About).
    let dataDirectory: URL?
    @ObservationIgnored let macros: MacroController
    @ObservationIgnored let actions: SnippetActions
    /// Closes the Retro panel on outside clicks and other tic-tools panels.
    @ObservationIgnored let panelCloser: MenuBarPanelCloser
    let switches: SwitchController
    @ObservationIgnored private var watcher: SnippetFileWatcher?
    @ObservationIgnored private var manager: SnippetManagerWindowController?
    @ObservationIgnored private var started = false
    /// Switch and paste requests from `snippet-bar` (#21) are taken only once
    /// this copy is the one that stays (after the single-instance hand-off).
    @ObservationIgnored private var takesSwitchRequests = false
    /// `~/.local/bin/snippet-bar` for this copy (#21).
    @ObservationIgnored let cliLink: CLILink

    init(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        fileManager: FileManager = .default,
        defaultsURL: URL? = nil,
        registrar: (any HotKeyRegistering)? = nil,
        actions: SnippetActions? = nil,
        panelCloser: MenuBarPanelCloser? = nil,
        switches: SwitchController? = nil
    ) {
        self.panelCloser = panelCloser ?? MenuBarPanelCloser()
        cliLink = CLILink.forThisApp(environment: environment)
        macros = MacroController(registrar: registrar ?? CarbonHotKeyRegistrar())
        self.actions = actions ?? SnippetActions()
        var directory: URL?
        var resumeStore: SwitchResumeStore?
        do {
            let supportRoot = try SnippetDataLocation.directory(
                environment: environment,
                fileManager: fileManager
            )
            directory = supportRoot
            guard let defaultsURL = defaultsURL ?? Bundle.main.url(forResource: "snippets", withExtension: "json") else {
                throw AppModelError.missingDefaults
            }
            let repository = SnippetRepository(
                userURL: supportRoot.appending(path: "snippets.json"),
                defaultsURL: defaultsURL
            )
            store = try SnippetStore(persistence: repository)
            loadError = nil
            // Which switches are on is saved next to snippets.json (#11), so
            // a test copy with its own SNIPPETBAR_DATA_DIRECTORY never resumes
            // the user's switches. No snippets: nothing is saved or resumed.
            resumeStore = SwitchResumeStore(directory: supportRoot)
        } catch {
            store = nil
            loadError = error.localizedDescription
        }
        dataDirectory = directory
        self.switches = switches ?? SwitchController(resumeStore: resumeStore)
        macros.onTrigger = { [weak self] selection in self?.runMacro(selection) }
        store?.willChange = { [weak self] old, new in
            for category in old.categories {
                for snippet in category.snippets where snippet.kind == .switch {
                    if new.snippet(category: category.name, name: snippet.name) != snippet {
                        self?.switches.runners[Selection(category: category.name, name: snippet.name)]?.stop()
                    }
                }
            }
        }
        do { try store?.migrateSwitchesIfNeeded() } catch { store?.reportSaveError(error) }
    }

    /// Registers the macros and starts watching snippets.json for saves by
    /// other processes (the `snippet-bar` command, the dashboard bridge).
    /// Idempotent.
    func start() {
        guard !started, let store else { return }
        started = true
        store.onChange = { [weak self] document in
            self?.macros.apply(document)
            // A request may name a switch or snippet saved just before it.
            self?.takeRequests()
        }
        macros.apply(store.document)
        if let dataDirectory {
            watcher = SnippetFileWatcher(directory: dataDirectory) { [weak self] in
                // An unreadable file mid-save keeps the current snippets; the
                // next change event tries again.
                self?.store?.reload()
                self?.takeRequests()
            }
        }
    }

    /// Turns back on the switches that were on when Snippet Bar last quit,
    /// crashed or was updated (#11). Called once from
    /// applicationDidFinishLaunching, after the single-instance hand-off, so a
    /// second copy that is about to quit never starts a command.
    func resumeSwitches() {
        guard let store else { return }
        switches.resume(in: store.document)
        takesSwitchRequests = true
        takeRequests()
    }

    /// Requests from the `snippet-bar` command (#21): switches and paste.
    func takeRequests(now: Date = Date()) {
        takeSwitchRequests(now: now)
        takePasteRequests(now: now)
    }

    /// `snippet-bar switch on|off` (#21): each request file in the snippets
    /// folder that names a switch saved exactly as is (category, name and
    /// command) is taken once and applied like its toggle. A request that
    /// matches nothing yet stays for a later change (the command withdraws it
    /// when it gives up); an old one is dropped.
    func takeSwitchRequests(now: Date = Date()) {
        guard takesSwitchRequests, let store, let dataDirectory else { return }
        for (url, request) in SwitchRequestBox.pending(in: dataDirectory) {
            if SwitchRequestBox.isStale(request, now: now) {
                _ = SwitchRequestBox.remove(url)
                continue
            }
            guard let match = SwitchRequestBox.match(request, in: store.document),
                  SwitchRequestBox.remove(url) else { continue }
            switches.runner(for: match.selection).set(request.on, command: match.command)
        }
    }

    /// `snippet-bar paste` (#21): each request file that names a Paste snippet
    /// saved exactly as is is taken once; the app activates the named target and
    /// pastes with the same guards as the menu (Accessibility, Secure Input, the
    /// target in front and not Snippet Bar), then writes the result the command
    /// is waiting for. A request that matches nothing yet stays for a later
    /// change (the command withdraws it when it gives up); an old one is dropped.
    func takePasteRequests(now: Date = Date()) {
        guard takesSwitchRequests, let store, let dataDirectory else { return }
        PasteRequestBox.removeOldFiles(in: dataDirectory, now: now)
        for (url, request) in PasteRequestBox.pending(in: dataDirectory) {
            if PasteRequestBox.isStale(request, now: now) {
                _ = PasteRequestBox.remove(url)
                continue
            }
            guard PasteRequestBox.isValidTarget(request.target),
                  let match = PasteRequestBox.match(request, in: store.document),
                  PasteRequestBox.remove(url) else { continue }
            let pasteActions = self.actions
            Task { @MainActor in
                let outcome = await pasteActions.pasteRequested(match.snippet, into: request.target)
                var result = PasteResult(id: request.id, ok: true, message: "")
                if case let .failed(message) = outcome {
                    result = PasteResult(id: request.id, ok: false, message: message)
                } else if outcome != .pasted {
                    result = PasteResult(id: request.id, ok: false, message: "It was not pasted.")
                }
                try? PasteRequestBox.writeResult(result, in: dataDirectory)
            }
        }
    }

    /// Bounded synchronous drain for orderly termination; startup still loads
    /// before first paint, but all subsequent persistence is off the main actor.
    @discardableResult
    func flushPendingWrites(timeout: TimeInterval = 5) -> Bool {
        store?.flushPendingWrites(timeout: timeout) ?? true
    }

    /// The last request to show the window at the snippets or at Settings;
    /// the open window follows it (a new id each time, so asking again moves it back).
    private(set) var managerRequest: ManagerRequest?

    /// Opens Manage Snippets at the snippet list (the menu's and the panel's item).
    func openManager() { showManager(.snippets) }

    /// Opens Settings (Display: appearance, Dock and menu bar): the panel's
    /// gear, ⌘, and reopening the app.
    func openSettings() { showManager(.settings) }

    /// Whether the Settings window is on screen.
    var managerVisible: Bool { manager?.window?.isVisible == true }

    /// Brings the open window forward as it is, if there is one.
    func frontManager() {
        guard managerVisible else { return }
        manager?.show()
    }

    private func showManager(_ destination: ManagerRequest.Destination) {
        managerRequest = ManagerRequest(destination: destination)
        let manager = self.manager ?? SnippetManagerWindowController(model: self)
        self.manager = manager
        manager.show()
    }

    func copy(_ snippet: SnippetDocument.Snippet) {
        PasteboardWriter.write(snippet.body, to: .general)
    }

    /// A global shortcut was pressed.
    func runMacro(_ selection: Selection) {
        guard let snippet = store?.document.snippet(category: selection.category, name: selection.name) else { return }
        Task { await actions.perform(snippet, from: .shortcut) }
    }
}

/// Watches the data folder (atomic saves replace the file, so the folder
/// changes) and the file itself (an editor that writes in place), and calls
/// `onChange` shortly after a burst of changes. The file watch is re-armed
/// after every change; if the folder itself goes away, it is reopened once it
/// is back.
@MainActor
final class SnippetFileWatcher {
    private let directory: URL
    private let fileName: String
    private let onChange: @MainActor () -> Void
    private var directorySource: DispatchSourceFileSystemObject?
    private var fileSource: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    init?(directory: URL, fileName: String = "snippets.json", onChange: @escaping @MainActor () -> Void) {
        self.directory = directory
        self.fileName = fileName
        self.onChange = onChange
        guard watchDirectory() else { return nil }
        watchFile()
    }

    deinit {
        directorySource?.cancel()
        fileSource?.cancel()
    }

    private func source(for path: String, mask: DispatchSource.FileSystemEvent,
                        handler: @escaping @MainActor (DispatchSource.FileSystemEvent) -> Void) -> DispatchSourceFileSystemObject? {
        let descriptor = Darwin.open(path, O_EVTONLY | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: mask, queue: .main)
        source.setEventHandler { [weak source] in
            let events = source?.data ?? []
            MainActor.assumeIsolated { handler(events) }
        }
        source.setCancelHandler { Darwin.close(descriptor) }
        source.resume()
        return source
    }

    @discardableResult
    private func watchDirectory() -> Bool {
        directorySource?.cancel()
        directorySource = source(for: directory.path, mask: [.write, .rename, .delete]) { [weak self] events in
            guard let self else { return }
            if !events.isDisjoint(with: [.rename, .delete]) {
                self.directorySource?.cancel()
                self.directorySource = nil
                self.reopenDirectoryLater()
            }
            self.changed()
        }
        return directorySource != nil
    }

    private func watchFile() {
        fileSource?.cancel()
        fileSource = source(for: directory.appending(path: fileName).path,
                            mask: [.write, .extend, .rename, .delete]) { [weak self] _ in self?.changed() }
    }

    private func reopenDirectoryLater() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.directorySource == nil else { return }
                if self.watchDirectory() { self.changed() } else { self.reopenDirectoryLater() }
            }
        }
    }

    private func changed() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated {
                guard let self else { return }
                self.watchFile() // the saved file is a new inode after an atomic save
                self.onChange()
            }
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15, execute: work)
    }
}

@MainActor
enum PasteboardWriter {
    private static var pendingRestorations: [UUID: () -> Void] = [:]

    /// Orderly application termination cannot wait for suspended paste tasks.
    static func restorePendingPastes() {
        let restorations = Array(pendingRestorations.values)
        pendingRestorations.removeAll()
        for restore in restorations { restore() }
    }

    /// Temporary paste is best effort: macOS has no paste-consumed acknowledgement.
    /// Never snapshot concealed data, and never overwrite a newer clipboard owner.
    static func paste(
        _ value: String,
        to pasteboard: NSPasteboard,
        post: @MainActor () throws -> Void,
        wait: @MainActor () async throws -> Void = { try await Task.sleep(for: .milliseconds(500)) }
    ) async throws {
        let originalCount = pasteboard.changeCount
        let originals = pasteboard.pasteboardItems ?? []
        let protectedTypes: Set<NSPasteboard.PasteboardType> = [
            .init("org.nspasteboard.ConcealedType"), .init("org.nspasteboard.TransientType"),
            .init("org.nspasteboard.AutoGeneratedType"), .init("com.agilebits.onepassword")
        ]
        guard originals.count <= 128,
              !originals.contains(where: { !protectedTypes.isDisjoint(with: $0.types) }) else {
            throw SnippetMacroError.clipboardUnavailable
        }
        var snapshots: [NSPasteboardItem] = []
        var remainingBytes = 4 * 1024 * 1024
        for original in originals {
            guard original.types.count <= 128 else { throw SnippetMacroError.clipboardUnavailable }
            let snapshot = NSPasteboardItem()
            for type in original.types {
                guard let data = original.data(forType: type), data.count <= remainingBytes else {
                    throw SnippetMacroError.clipboardUnavailable
                }
                remainingBytes -= data.count
                guard snapshot.setData(data, forType: type) else { throw SnippetMacroError.clipboardUnavailable }
            }
            snapshots.append(snapshot)
        }
        guard pasteboard.changeCount == originalCount else { throw SnippetMacroError.clipboardUnavailable }
        let temporary = NSPasteboardItem()
        guard temporary.setString(value, forType: .string),
              temporary.setData(Data(), forType: .init("org.nspasteboard.ConcealedType")),
              temporary.setData(Data(), forType: .init("org.nspasteboard.TransientType")) else {
            throw SnippetMacroError.clipboardUnavailable
        }
        pasteboard.clearContents()
        let written = pasteboard.writeObjects([temporary])
        let ownedCount = pasteboard.changeCount
        let restorationID = UUID()
        pendingRestorations[restorationID] = {
            if pasteboard.changeCount == ownedCount {
                pasteboard.clearContents()
                if !snapshots.isEmpty { _ = pasteboard.writeObjects(snapshots) }
            }
        }
        defer { pendingRestorations.removeValue(forKey: restorationID)?() }
        guard written else { throw SnippetMacroError.clipboardUnavailable }
        try post()
        try await wait()
    }

    static func write(_ value: String, to pasteboard: NSPasteboard) {
        pasteboard.clearContents()
        pasteboard.setString(value, forType: .string)
    }
}

enum AppModelError: LocalizedError {
    case missingDefaults

    var errorDescription: String? {
        switch self {
        case .missingDefaults: L("Bundled snippets.json is missing.")
        }
    }
}
