import AppKit
import Foundation

/// Closes the Retro menu-bar panel the way a native menu extra closes (suite
/// fix, MENUBAR-CLOSE): on any click outside Snippet Bar, including another
/// app's menu-bar item or the desktop, and when another tic-tools app opens
/// its own panel. Snippet Bar's panel never detaches, so there is no pin to
/// keep. The native Standard menu already closes by itself.
///
/// - While the panel is open, a global mouse-down monitor is installed (it
///   needs no Accessibility permission and only sees clicks in other apps, so
///   clicks inside the panel and Snippet Bar's own windows are untouched). It
///   is removed when the panel closes.
/// - Opening the panel posts `com.tictools.menubar.panelDidOpen` with Snippet
///   Bar's bundle id; the same notification from any other app closes it.
@MainActor
final class MenuBarPanelCloser {
    nonisolated static let panelDidOpen = Notification.Name("com.tictools.menubar.panelDidOpen")
    nonisolated static let mouseDownEvents: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]

    @MainActor
    struct Seams {
        var addGlobalMonitor: @MainActor (@escaping @MainActor () -> Void) -> Any? = { handler in
            NSEvent.addGlobalMonitorForEvents(matching: MenuBarPanelCloser.mouseDownEvents) { _ in
                MainActor.assumeIsolated { handler() }
            }
        }
        var removeMonitor: @MainActor (Any) -> Void = { NSEvent.removeMonitor($0) }
        var center: NotificationCenter = DistributedNotificationCenter.default()
        var post: @MainActor (String) -> Void = { identifier in
            DistributedNotificationCenter.default().postNotificationName(
                MenuBarPanelCloser.panelDidOpen, object: identifier, userInfo: nil, deliverImmediately: true)
        }
    }

    let ownBundleIdentifier: String
    private let seams: Seams
    private(set) var isOpen = false
    private var monitor: Any?
    private var closePanel: (@MainActor () -> Void)?
    private var observer: NSObjectProtocol?
    private var lifecycleObservers: [(NotificationCenter, NSObjectProtocol)] = []

    var hasMonitor: Bool { monitor != nil }

    init(ownBundleIdentifier: String = Bundle.main.bundleIdentifier ?? "com.driptothebone.snippetbar", seams: Seams = Seams()) {
        self.ownBundleIdentifier = ownBundleIdentifier
        self.seams = seams
        observer = seams.center.addObserver(forName: Self.panelDidOpen, object: nil, queue: .main) { [weak self] note in
            let sender = note.object as? String
            MainActor.assumeIsolated { self?.otherPanelOpened(sender: sender) }
        }
        // 1.3.10 (owner report: the dropdown stayed open after switching apps
        // or after wake, and Dashboard/Settings then did nothing): the click
        // monitor misses ⌘-Tab, focus taken by another app and sleep, so the
        // panel also closes when Snippet Bar stops being active and on wake.
        let local = NotificationCenter.default
        let workspace = NSWorkspace.shared.notificationCenter
        lifecycleObservers = [
            (local, local.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.requestClose() }
            }),
            (workspace, workspace.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.requestClose() }
            }),
            // MenuBarExtra panels open without making Snippet Bar active, so
            // "resign active" alone misses a switch: any other app activating
            // closes it too.
            (workspace, workspace.addObserver(forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main) { [weak self] note in
                let activated = (note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier
                MainActor.assumeIsolated {
                    guard let self, activated != self.ownBundleIdentifier else { return }
                    self.requestClose()
                }
            }),
        ]
    }

    /// The panel became visible. `close` hides it the way MenuBarExtra expects.
    func panelOpened(close: @escaping @MainActor () -> Void) {
        closePanel = close
        guard !isOpen else { return }
        isOpen = true
        monitor = seams.addGlobalMonitor { [weak self] in self?.requestClose() }
        seams.post(ownBundleIdentifier)
    }

    /// The panel went away (closed by us, by MenuBarExtra or by an action).
    func panelClosed() {
        isOpen = false
        closePanel = nil
        if let monitor { seams.removeMonitor(monitor) }
        monitor = nil
    }

    func otherPanelOpened(sender: String?) {
        guard sender != ownBundleIdentifier else { return }
        requestClose()
    }

    func requestClose() {
        guard isOpen else { return }
        let close = closePanel
        panelClosed()
        close?()
    }
}
