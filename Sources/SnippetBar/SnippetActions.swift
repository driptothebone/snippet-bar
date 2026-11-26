import AppKit
import Foundation

/// Runs a snippet's own action for a global shortcut or a click in the Retro
/// menu-bar panel: Copy writes the clipboard, Paste types it into the app you
/// were using, Execute asks first every time (exactly as the menu does). The
/// native Standard menu keeps its own flow in `SnippetMenu`.
@MainActor
final class SnippetActions {
    enum Source: Equatable {
        /// A global shortcut: the app you are in stays in front.
        case shortcut
        /// The Retro menu-bar panel, which takes focus while it is open.
        case panel
        /// The desktop Dashboard, with a separately captured paste target.
        case window
    }

    enum Outcome: Equatable {
        case copied, pasted, started, cancelled
        case failed(String)
    }

    @MainActor
    struct Seams {
        var executor: @MainActor () -> SnippetMacroExecutor = { SnippetMacroExecutor() }
        var frontmostBundleIdentifier: @MainActor () -> String? = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier }
        /// Asks before running a command; true runs it.
        var confirmExecute: @MainActor (_ name: String, _ executable: String, _ arguments: [String]) -> Bool = SnippetActions.askToExecute
        /// Shows a failure.
        var report: @MainActor (String) -> Void = SnippetActions.showAlert
        /// Brings an app to the front and waits until it is frontmost.
        var activate: @MainActor (String) async -> Void = SnippetActions.activateApp
    }

    private let seams: Seams
    private let ownBundleIdentifier: String
    /// The last app in front other than Snippet Bar.
    private(set) var lastOtherApp: String?
    /// When Snippet Bar itself last became the active app.
    private(set) var ownActivation: Date?
    /// The Retro panel's paste target, fixed when the panel opens: the app you
    /// were in, never one you left long ago.
    private(set) var panelTarget: String?
    private(set) var windowTarget: String?
    private var windowSession = false
    private var observer: NSObjectProtocol?

    init(seams: Seams = Seams(), ownBundleIdentifier: String = Bundle.main.bundleIdentifier ?? "com.driptothebone.snippetbar",
         observeWorkspace: Bool = true) {
        self.seams = seams
        self.ownBundleIdentifier = ownBundleIdentifier
        noteFrontmost(seams.frontmostBundleIdentifier())
        if observeWorkspace {
            observer = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
            ) { [weak self] notification in
                let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let identifier = app?.bundleIdentifier
                MainActor.assumeIsolated { self?.noteFrontmost(identifier) }
            }
        }
    }

    func noteFrontmost(_ bundleIdentifier: String?, at date: Date = Date()) {
        guard let bundleIdentifier else { return }
        if bundleIdentifier == ownBundleIdentifier {
            ownActivation = date
            if windowSession { windowTarget = lastOtherApp }
        } else { lastOtherApp = bundleIdentifier }
    }

    /// The panel just opened. If another app is in front, that is the target.
    /// If Snippet Bar is, it is the target's app only when opening the panel is
    /// what brought Snippet Bar forward (just now); if a Snippet Bar window was
    /// already in front, there is no target and Paste refuses, as the menu does.
    func panelOpened(at date: Date = Date()) {
        if let front = seams.frontmostBundleIdentifier(), front != ownBundleIdentifier {
            panelTarget = front
        } else if let ownActivation, date.timeIntervalSince(ownActivation) < 1.0 {
            panelTarget = lastOtherApp
        } else {
            panelTarget = nil
        }
    }

    /// Capture before activating the window; reopening it while already in
    /// Snippet Bar (gear, sheets, theme changes) retains its original target.
    func windowOpened(at date: Date = Date()) {
        if let front = seams.frontmostBundleIdentifier(), front != ownBundleIdentifier {
            windowTarget = front
        } else if !windowSession, let ownActivation, date.timeIntervalSince(ownActivation) < 1.0 {
            // Dashboard opened from the just-focused panel, using its guard.
            windowTarget = lastOtherApp
        }
        windowSession = true
    }

    func windowClosed() { windowTarget = nil; windowSession = false }

    @discardableResult
    func perform(_ snippet: SnippetDocument.Snippet, from source: Source) async -> Outcome {
        let outcome = await run(snippet, from: source)
        if case let .failed(message) = outcome { seams.report(message) }
        return outcome
    }

    private func run(_ snippet: SnippetDocument.Snippet, from source: Source) async -> Outcome {
        let executor = seams.executor()
        switch snippet.action {
        case .copy:
            executor.copy(snippet.body)
            return .copied
        case .paste:
            let target: String?
            switch source {
            case .shortcut: target = seams.frontmostBundleIdentifier()
            case .panel:
                target = panelTarget
                if let target, seams.frontmostBundleIdentifier() != target { await seams.activate(target) }
            case .window:
                target = windowTarget
                if let target, seams.frontmostBundleIdentifier() != target { await seams.activate(target) }
            }
            guard let target else { return .failed(SnippetMacroError.noFocusedTarget.localizedDescription) }
            do {
                try await executor.paste(snippet.body, targetBundleIdentifier: target)
                return .pasted
            } catch {
                return .failed(error.localizedDescription)
            }
        case let .execute(executable, arguments):
            guard seams.confirmExecute(snippet.name, executable, arguments) else { return .cancelled }
            do {
                try executor.execute(executable: executable, arguments: arguments)
                return .started
            } catch {
                return .failed(error.localizedDescription)
            }
        }
    }

    /// `snippet-bar paste` (#21): types a Paste snippet into the app the command
    /// named (never "whatever is in front"). The target is brought forward and
    /// then the same guarded paste as everywhere runs: Accessibility, no Secure
    /// Input, the target frontmost and neither Snippet Bar nor tic-tools. The
    /// reason of a refusal is returned, not shown: the command prints it.
    func pasteRequested(_ snippet: SnippetDocument.Snippet, into target: String) async -> Outcome {
        guard snippet.kind == .text, case .paste = snippet.action else {
            return .failed("That is not a Paste snippet.")
        }
        let executor = seams.executor()
        if seams.frontmostBundleIdentifier() != target { await seams.activate(target) }
        do {
            try await executor.paste(snippet.body, targetBundleIdentifier: target)
            return .pasted
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    // MARK: - Production seams

    /// The same question and wording as the menu's confirmation dialog.
    static func askToExecute(name: String, executable: String, arguments: [String]) -> Bool {
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = L("Execute “%@”?", String(describing: name))
        alert.informativeText = L("Executable: %@\nArguments: %@\n\nRuns with your account's permissions. Shells and interpreters can execute code. Only run trusted commands.", String(describing: String(reflecting: executable)), String(describing: String(reflecting: arguments)))
        alert.alertStyle = .warning
        // Cancel is the default (Return and Esc): a shortcut pressed while
        // typing must not let the next Return run the command.
        alert.addButton(withTitle: L("Cancel"))
        let execute = alert.addButton(withTitle: L("Execute"))
        execute.hasDestructiveAction = true
        execute.keyEquivalent = ""
        alert.buttons[0].keyEquivalent = "\r"
        let confirmed = alert.runModal() == .alertSecondButtonReturn
        if let previous, previous != NSRunningApplication.current { previous.activate() }
        return confirmed
    }

    static func showAlert(_ message: String) {
        let previous = NSWorkspace.shared.frontmostApplication
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Snippet Bar"
        alert.informativeText = message
        alert.runModal()
        if let previous, previous != NSRunningApplication.current { previous.activate() }
    }

    static func activateApp(_ bundleIdentifier: String) async {
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).first else { return }
        app.activate()
        // Wait (briefly) until it is really in front; the paste rechecks focus.
        for _ in 0..<20 where NSWorkspace.shared.frontmostApplication?.bundleIdentifier != bundleIdentifier {
            try? await Task.sleep(for: .milliseconds(25))
        }
    }
}
