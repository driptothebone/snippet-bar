import AppKit
import Darwin
import SwiftUI
import TicToolsTheme
import XCTest
@testable import SnippetBar

@MainActor
final class WindowChromeTests: XCTestCase {
    func testRetroChromeMatchesVisualizerAndStandardKeepsSystemDefaults() {
        XCTAssertEqual(SnippetWindowChrome.Values.for(.retro),
                       .init(titlebarAppearsTransparent: true, titleVisibility: .hidden, titlebarSeparatorStyle: .none, usesFloorBackground: true,
                             appearance: .darkAqua))
        XCTAssertEqual(SnippetWindowChrome.Values.for(.standard),
                       .init(titlebarAppearsTransparent: false, titleVisibility: .visible, titlebarSeparatorStyle: .automatic, usesFloorBackground: false,
                             appearance: nil))
    }

    func testChromeAppliesOnJoiningTheWindowAndAgainWhenTheWindowIsReDressed() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 200, height: 100),
                              styleMask: [.titled, .closable], backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        let chrome = SnippetWindowChrome.ChromeView()
        chrome.theme = .retro
        window.contentView?.addSubview(chrome)
        XCTAssertTrue(window.titlebarAppearsTransparent, "applied synchronously when the view joins the window")
        XCTAssertEqual(window.titleVisibility, .hidden)
        // Something (SwiftUI reopening a Settings window) puts the system bar back…
        window.titlebarAppearsTransparent = false
        window.titleVisibility = .visible
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        RunLoop.main.run(until: Date().addingTimeInterval(0.05))
        // …and the chrome restores the Retro bar.
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertEqual(window.titleVisibility, .hidden)
        chrome.removeFromSuperview()
    }
}

@MainActor
final class ChromeAppearanceTests: XCTestCase {
    func testStandardLeavesAnAppearanceItDidNotSetAlone() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 100, height: 100), styleMask: [.titled],
                              backing: .buffered, defer: true)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: .aqua)
        SnippetWindowChrome.apply(.standard, to: window)
        XCTAssertEqual(window.appearance?.name, .aqua, "Standard is untouched")
        SnippetWindowChrome.apply(.retro, to: window)
        XCTAssertEqual(window.appearance?.name, .darkAqua)
        SnippetWindowChrome.apply(.standard, to: window)
        XCTAssertNil(window.appearance, "Retro's dark is handed back to the system")
    }
}

/// The Manage Snippets window itself, built by the app's own
/// `SnippetManagerWindowController.makeWindow()` (the code `openManager()`
/// shows), with its real SwiftUI content, ordered in (never activated) far
/// off any screen. Checks the window's own properties and the pixels its
/// frame draws in the title bar.
@MainActor
final class ManagerWindowTests: XCTestCase {
    private var root: URL!
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "SnippetBarWindow-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        (defaults, suite) = ThrowawayDefaults.make("SnippetBarWindowTests")
    }

    override func tearDown() {
        ThrowawayDefaults.remove(suite)
        try? FileManager.default.removeItem(at: root)
    }

    private func makeWindow(theme: VisualTheme) throws -> NSWindow {
        _ = NSApplication.shared
        defaults.set(theme.rawValue, forKey: VisualTheme.defaultsKey)
        let defaultsURL = root.appending(path: "defaults.json")
        try Data(#"{"Git": {"Status": "git status"}}"#.utf8).write(to: defaultsURL)
        let model = AppModel(environment: ["SNIPPETBAR_DATA_DIRECTORY": root.appending(path: "data").path], defaultsURL: defaultsURL,
                             registrar: FakeRegistrar(), actions: SnippetActions(observeWorkspace: false), panelCloser: .inertForTests())
        let controller = SnippetManagerWindowController(model: model, defaults: defaults, frameAutosaveName: nil)
        let window = controller.makeWindow()
        window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.6))
        return window
    }

    /// The title bar band the frame draws, as sRGB (top-left origin, middle of the bar).
    private func titleBarPixel(_ window: NSWindow) throws -> (r: CGFloat, g: CGFloat, b: CGFloat) {
        let frameView = try XCTUnwrap(window.contentView?.superview)
        let rep = try XCTUnwrap(frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds))
        frameView.cacheDisplay(in: frameView.bounds, to: rep)
        let titleBarHeight = window.frame.height - window.contentLayoutRect.height
        XCTAssertGreaterThan(titleBarHeight, 20)
        let scale = CGFloat(rep.pixelsHigh) / frameView.bounds.height
        let color = try XCTUnwrap(rep.colorAt(x: Int(frameView.bounds.midX * scale), y: Int(titleBarHeight / 2 * scale))?
            .usingColorSpace(.sRGB))
        return (color.redComponent, color.greenComponent, color.blueComponent)
    }

    func testRetroWindowHasVisualizersTransparentDarkTitleBar() throws {
        let window = try makeWindow(theme: .retro)
        defer { window.orderOut(nil); window.close() }
        // The window kind Visualizer's Window scene makes: content below the bar.
        XCTAssertEqual(window.styleMask, [.titled, .closable, .miniaturizable, .resizable])
        XCTAssertFalse(window.styleMask.contains(.fullSizeContentView))
        XCTAssertNil(window.toolbar, "no toolbar to draw a bar of its own")
        // VisualizerWindowChrome's Retro values.
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertEqual(window.titleVisibility, .hidden)
        XCTAssertEqual(window.titlebarSeparatorStyle, .none)
        let floor = try XCTUnwrap(NSColor(CRTPalette.floor).usingColorSpace(.sRGB))
        let background = try XCTUnwrap(window.backgroundColor.usingColorSpace(.sRGB))
        XCTAssertEqual(background.redComponent, floor.redComponent, accuracy: 0.01)
        XCTAssertEqual(background.greenComponent, floor.greenComponent, accuracy: 0.01)
        XCTAssertEqual(background.blueComponent, floor.blueComponent, accuracy: 0.01)
        // Dark: the bar and the traffic lights draw their dark variants.
        XCTAssertEqual(window.appearance?.name, .darkAqua)
        XCTAssertEqual(window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]), .darkAqua)
        // The title stays for the Window menu, Mission Control and VoiceOver.
        XCTAssertEqual(window.title, "Snippet Bar")
        window.contentMinSize = .zero // simulate a late hosting-controller reset
        XCTAssertEqual(window.contentMinSize, NSSize(width: 520, height: 400))
        XCTAssertEqual(window.contentLayoutRect.size, NSSize(width: 520, height: 500))
        for button in [NSWindow.ButtonType.closeButton, .miniaturizeButton, .zoomButton] {
            XCTAssertEqual(window.standardWindowButton(button)?.isHidden, false)
        }
        // What the frame actually draws in the bar: the CRT floor, not a grey slab.
        let pixel = try titleBarPixel(window)
        XCTAssertEqual(pixel.r, floor.redComponent, accuracy: 0.03)
        XCTAssertEqual(pixel.g, floor.greenComponent, accuracy: 0.03)
        XCTAssertEqual(pixel.b, floor.blueComponent, accuracy: 0.03)
    }

    func testStandardWindowKeepsTheSystemTitleBar() throws {
        let window = try makeWindow(theme: .standard)
        defer { window.orderOut(nil); window.close() }
        XCTAssertEqual(window.styleMask, [.titled, .closable, .miniaturizable, .resizable])
        XCTAssertFalse(window.titlebarAppearsTransparent)
        XCTAssertEqual(window.titleVisibility, .visible)
        XCTAssertEqual(window.titlebarSeparatorStyle, .automatic)
        XCTAssertEqual(window.backgroundColor, .windowBackgroundColor)
        XCTAssertNil(window.appearance, "Standard follows the system appearance")
    }

    func testDashboardRowActsAndGearTogglesSettingsInBothThemesAtMinimumSize() throws {
        _ = NSApplication.shared
        let defaultsURL = root.appending(path: "defaults.json")
        try Data(#"{"Everyday": {"Greeting": "Hello!"}}"#.utf8).write(to: defaultsURL)
        let model = AppModel(environment: ["SNIPPETBAR_DATA_DIRECTORY": root.appending(path: "data").path], defaultsURL: defaultsURL,
                             registrar: FakeRegistrar(), actions: SnippetActions(observeWorkspace: false), panelCloser: .inertForTests())
        let store = try XCTUnwrap(model.store)
        for theme in [VisualTheme.retro, .standard] {
            defaults.set(theme.rawValue, forKey: VisualTheme.defaultsKey)
            var actions: [SnippetDocument.Snippet] = []
            var dashboard = SnippetSettingsView(store: store, pane: .snippet(Selection(category: "Everyday", name: "Greeting")))
            dashboard.onAction = { actions.append($0) }
            let size = SnippetManagerWindowController.minimumContentSize
            let host = NSHostingView(rootView: SnippetWindowRoot { dashboard }.defaultAppStorage(defaults))
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderFront(nil)
            defer { window.orderOut(nil); window.close() }
            func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.35)) }
            func click(_ x: CGFloat, _ top: CGFloat) {
                func event(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: size.height - top), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                }
                // A control's mouse-down runs its own tracking loop until it
                // dequeues a mouse-up, so the up must already be queued; a
                // control that does not track leaves it queued for us.
                NSApp.postEvent(event(.leftMouseUp), atStart: false)
                window.sendEvent(event(.leftMouseDown))
                if let up = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
                    window.sendEvent(up)
                }
                settle()
            }
            settle()
            click(70, 92)
            XCTAssertEqual(actions.map(\.body), ["Hello!"], "clicking the Dashboard row performs its action in \(theme)")
            click(209, 169)
            click(274, 169)
            XCTAssertEqual(actions.map(\.action), [.copy, .copy, .paste], "explicit Copy/Paste controls work in \(theme)")
            click(491, 24) // the same square gear enters Settings
            func scrollViews(_ view: NSView) -> [NSScrollView] {
                (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrollViews)
            }
            let mainScroll = try XCTUnwrap(scrollViews(host).first { $0.convert($0.bounds, to: host).minX > 160 })
            XCTAssertEqual(mainScroll.convert(mainScroll.bounds, to: host).minX, 167, accuracy: 1,
                           "Dashboard and Settings reserve the fixed 166pt sidebar plus divider")
            let document = try XCTUnwrap(mainScroll.documentView)
            XCTAssertGreaterThan(document.bounds.height, mainScroll.contentView.bounds.height, "long Settings content scrolls rather than forcing a clipped window")
            let bottom = max(0, document.bounds.height - mainScroll.contentView.bounds.height)
            mainScroll.contentView.scroll(to: NSPoint(x: 0, y: bottom))
            mainScroll.reflectScrolledClipView(mainScroll.contentView)
            settle()
            XCTAssertEqual(mainScroll.contentView.bounds.origin.y, bottom, accuracy: 1, "bottom settings controls remain reachable at minimum size")
            if let dir = ProcessInfo.processInfo.environment["SNIPPETBAR_RENDER_DIR"] {
                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: dir).appending(path: "minimum-settings-bottom-\(theme.rawValue).png"))
            }
            click(70, 92) // settings row must not run a snippet
            XCTAssertEqual(actions.count, 3)
            click(491, 24) // the lit gear returns to the Dashboard
            click(70, 92)
            XCTAssertEqual(actions.count, 4, "same gear returns, preserving the snippet list in \(theme)")
        }
    }

    func testDashboardSwitchTogglesShareRunnerAndSelectionNeverCopiesInBothThemes() async throws {
        _ = NSApplication.shared
        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let swiftPM = sourceRoot.appending(path: ".build/debug/SnippetBar")
        let helper = FileManager.default.isExecutableFile(atPath: swiftPM.path) ? swiftPM
            : sourceRoot.appending(path: ".build/out/Products/Debug/SnippetBar")
        XCTAssertTrue(FileManager.default.isExecutableFile(atPath: helper.path))
        let pidFile = root.appending(path: "dashboard-child.pid")
        let command = "echo $$ > '\(pidFile.path)'; exec /bin/sleep 30"
        var document = SnippetDocument(categories: [], switchMigrationCompleted: true)
        try document.addSnippet(category: "Mac", name: "Keep Mac Awake", body: command, kind: .switch)
        let defaultsURL = root.appending(path: "defaults.json")
        try document.encode().write(to: defaultsURL)
        let controller = SwitchController(helperURL: helper)
        let model = AppModel(environment: ["SNIPPETBAR_DATA_DIRECTORY": root.appending(path: "data").path],
                             defaultsURL: defaultsURL, registrar: FakeRegistrar(),
                             actions: SnippetActions(observeWorkspace: false), panelCloser: .inertForTests(), switches: controller)
        let store = try XCTUnwrap(model.store)
        let selection = Selection(category: "Mac", name: "Keep Mac Awake")
        let runner = controller.runner(for: selection)
        defer { runner.stop() }
        func eventually(_ condition: () -> Bool) async -> Bool {
            let end = Date().addingTimeInterval(5)
            while Date() < end {
                if condition() { return true }
                try? await Task.sleep(for: .milliseconds(25))
            }
            return condition()
        }
        func alive(_ pid: Int32) -> Bool {
            var info = proc_bsdinfo()
            return proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size)) > 0
                && info.pbi_status != UInt32(SZOMB)
        }
        func childPID() -> Int32? {
            (try? String(contentsOf: pidFile, encoding: .utf8))
                .flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        }
        for (theme, dark) in [(VisualTheme.retro, false), (.standard, false), (.standard, true)] {
            defaults.set(theme.rawValue, forKey: VisualTheme.defaultsKey)
            var actions: [SnippetDocument.Snippet] = []
            var dashboard = SnippetSettingsView(store: store, model: model, pane: .snippet(selection))
            dashboard.onAction = { actions.append($0) }
            let size = SnippetManagerWindowController.minimumContentSize
            let host = NSHostingView(rootView: SnippetWindowRoot { dashboard }.defaultAppStorage(defaults))
            let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
            window.contentView = host
            window.orderFront(nil)
            defer { window.orderOut(nil); window.close() }
            func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.35)) }
            func click(_ x: CGFloat, _ top: CGFloat) {
                func event(_ type: NSEvent.EventType) -> NSEvent {
                    NSEvent.mouseEvent(with: type, location: NSPoint(x: x, y: size.height - top), modifierFlags: [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        eventNumber: 0, clickCount: 1, pressure: type == .leftMouseDown ? 1 : 0)!
                }
                // A control's mouse-down runs its own tracking loop until it
                // dequeues a mouse-up, so the up must already be queued; a
                // control that does not track leaves it queued for us.
                NSApp.postEvent(event(.leftMouseUp), atStart: false)
                window.sendEvent(event(.leftMouseDown))
                if let up = NSApp.nextEvent(matching: .leftMouseUp, until: Date(), inMode: .default, dequeue: true) {
                    window.sendEvent(up)
                }
                settle()
            }
            settle()
            click(65, 92) // selecting a switch only opens its detail
            XCTAssertTrue(actions.isEmpty, "switch selection never copies/pastes its shell command")
            XCTAssertFalse(runner.isOn)
            click(145, 92) // the Dashboard sidebar toggle starts the shared runner
            XCTAssertTrue(runner.isOn, "sidebar toggle starts in \(theme), dark=\(dark)")
            let ready = await eventually { childPID() != nil }
            XCTAssertTrue(ready)
            let child = try XCTUnwrap(childPID())
            XCTAssertTrue(alive(child), "the real supervised fixture command is running")
            XCTAssertTrue(runner === model.switches.runner(for: selection), "panel/menu use this same runner")
            if let dir = ProcessInfo.processInfo.environment["SNIPPETBAR_RENDER_DIR"] {
                let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
                host.cacheDisplay(in: host.bounds, to: rep)
                try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                    .write(to: URL(fileURLWithPath: dir).appending(path: "minimum-switch-running-\(theme.rawValue)-\(dark).png"))
            }
            click(317, 158) // its detail toggle stops that same process
            XCTAssertFalse(runner.isOn, "detail toggle stops the sidebar's runner")
            let stopped = await eventually { !alive(child) && !runner.isStopping }
            XCTAssertTrue(stopped, "the fixture child and supervisor finish, not just UI state")
            try FileManager.default.removeItem(at: pidFile)
            click(317, 158) // start from detail, then Edit stops it before the sheet
            let restarted = await eventually { childPID() != nil }
            XCTAssertTrue(restarted)
            let second = try XCTUnwrap(childPID())
            click(206, 120)
            XCTAssertFalse(runner.isOn, "opening the switch editor stops it first")
            let editStopped = await eventually { !alive(second) && !runner.isStopping }
            XCTAssertTrue(editStopped)
            XCTAssertTrue(actions.isEmpty)
            try FileManager.default.removeItem(at: pidFile)
        }
        XCTAssertTrue(model.flushPendingWrites())
    }

    func testSwitchingThemeRedressesTheOpenWindow() throws {
        let window = try makeWindow(theme: .retro)
        defer { window.orderOut(nil); window.close() }
        defaults.set(VisualTheme.standard.rawValue, forKey: VisualTheme.defaultsKey)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertFalse(window.titlebarAppearsTransparent)
        XCTAssertEqual(window.titleVisibility, .visible)
        XCTAssertNil(window.appearance)
        defaults.set(VisualTheme.retro.rawValue, forKey: VisualTheme.defaultsKey)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))
        XCTAssertTrue(window.titlebarAppearsTransparent)
        XCTAssertEqual(window.appearance?.name, .darkAqua)
    }
}
