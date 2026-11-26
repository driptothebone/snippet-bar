import AppKit
import SwiftUI
import TicToolsTheme

/// The Dashboard window. Snippet Bar creates it itself (it used to be
/// SwiftUI's Settings scene, which dresses its window on its own schedule):
/// the chrome is applied to the window before it is ever shown, so Retro's
/// title bar is Visualizer's from the first frame: transparent and dark over
/// the CRT floor, title hidden, no separator. The content's
/// `SnippetWindowChrome` keeps it right when the theme changes. Standard keeps
/// the system title bar. Tests build the window with this same code.
/// NSHostingController can reset NSWindow's minimum after its first layout.
/// Keep the app-owned minimum authoritative even when that happens.
@MainActor
final class SnippetDashboardWindow: NSWindow {
    override var contentMinSize: NSSize {
        get { super.contentMinSize }
        set {
            let minimum = SnippetManagerWindowController.minimumContentSize
            super.contentMinSize = NSSize(width: max(newValue.width, minimum.width),
                                          height: max(newValue.height, minimum.height))
        }
    }
}

@MainActor
final class SnippetManagerWindowController: NSObject, NSWindowDelegate {
    static let title = "Snippet Bar"
    /// The same window kind as Visualizer's: titled, closable, minimizable,
    /// resizable, content below the title bar.
    static let styleMask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable, .resizable]
    static let contentSize = NSSize(width: 520, height: 500)
    static let minimumContentSize = NSSize(width: 520, height: 400)

    private let model: AppModel
    private let defaults: UserDefaults
    private let frameAutosaveName: String?
    /// nil: the app's own version (renders pass the source plist's).
    private let version: String?
    private(set) var window: NSWindow?

    init(model: AppModel, defaults: UserDefaults = .standard, frameAutosaveName: String? = "SnippetBarManagerWindow",
         version: String? = nil) {
        self.version = version
        self.model = model
        self.defaults = defaults
        self.frameAutosaveName = frameAutosaveName
        super.init()
    }

    /// Brings the window forward as the key window (a menu-bar app's window
    /// otherwise opens behind the app you were in, with grey traffic lights).
    func show() {
        let window = self.window ?? makeWindow()
        self.window = window
        model.actions.windowOpened()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func makeWindow() -> NSWindow {
        let model = self.model
        let version = self.version
        let root = SnippetWindowRoot {
            if let store = model.store {
                if let version { SnippetSettingsView(store: store, model: model, version: version) }
                else { SnippetSettingsView(store: store, model: model) }
            }
            else { LoadFailureView(message: model.loadError ?? L("Snippet Bar could not load your snippets.")) }
        }
        .defaultAppStorage(defaults)
        let hosting = NSHostingController(rootView: root)
        // The window keeps its own size; the content fills it.
        hosting.sizingOptions = []
        let window = SnippetDashboardWindow(contentRect: NSRect(origin: .zero, size: Self.contentSize), styleMask: Self.styleMask,
                              backing: .buffered, defer: false)
        window.delegate = self
        window.contentViewController = hosting
        window.setContentSize(Self.contentSize)
        window.contentMinSize = Self.minimumContentSize
        window.title = Self.title
        window.isReleasedWhenClosed = false
        window.tabbingMode = .disallowed
        SnippetWindowChrome.apply(SnippetTheme.preferences(defaults: defaults).theme, to: window)
        if let frameAutosaveName, window.setFrameUsingName(frameAutosaveName) {
            window.setFrameAutosaveName(frameAutosaveName)
        } else {
            window.center()
            if let frameAutosaveName { window.setFrameAutosaveName(frameAutosaveName) }
        }
        // Old saved frames must not defeat the new minimum.
        let size = window.contentLayoutRect.size
        window.setContentSize(NSSize(width: max(size.width, Self.minimumContentSize.width),
                                     height: max(size.height, Self.minimumContentSize.height)))
        return window
    }

    func windowDidBecomeKey(_ notification: Notification) { model.actions.windowOpened() }
    func windowWillClose(_ notification: Notification) { model.actions.windowClosed() }
}
