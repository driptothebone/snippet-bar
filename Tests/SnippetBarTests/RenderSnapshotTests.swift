import AppKit
import Carbon
import SwiftUI
import TicToolsTheme
import XCTest
@testable import SnippetBar

// Dev-only render harness for before/after screenshots: skipped unless
// SNIPPETBAR_RENDER_DIR names an output folder. It hosts the app's real views
// in an offscreen window with synthetic data and throwaway settings; it never
// reads user data or launches the app.
private struct RenderNoopPersistence: SnippetPersistence {
    let document: SnippetDocument
    func load() throws -> SnippetDocument { document }
    func save(_ document: SnippetDocument, replacing expected: SnippetDocument) throws {}
}

private enum RenderFixture {
    static let document = SnippetDocument(categories: [
        .init(name: "Everyday", snippets: [
            .init(name: "Greeting", body: "Hello!", shortcut: try! SnippetShortcut(parsing: "ctrl+opt+1")),
            .init(name: "Current directory", body: "pwd"),
        ]),
        .init(name: "Git", snippets: [
            .init(name: "Status", body: "git status"),
            .init(name: "Recent commits", body: "git log --oneline -5"),
        ]),
        .init(name: "Mac", snippets: [
            .init(kind: .switch, name: "Keep Mac Awake", body: "caffeinate"),
        ]),
        .init(name: "Tools", snippets: [
            .init(name: "List files", body: "ls -la", action: .execute(executable: "/bin/ls", arguments: ["-la"]),
                  shortcut: try! SnippetShortcut(parsing: "ctrl+opt+l")),
            .init(name: "Sign-off", body: "Thanks,\nAlex", action: .paste, shortcut: try! SnippetShortcut(parsing: "cmd+shift+f5")),
        ]),
    ])
}

@MainActor
private func renderSnapshot<V: View>(_ view: V, size: CGSize, dark: Bool, name: String,
                                     locale: Locale? = nil, settle: TimeInterval = 0.6) throws {
    try ThemeLocalization.$languageOverride.withValue(locale?.identifier ?? ThemeLocalization.languageOverride) {
        try renderSnapshotContent(view, size: size, dark: dark, name: name, locale: locale, settle: settle)
    }
}

@MainActor
private func renderSnapshotContent<V: View>(_ view: V, size: CGSize, dark: Bool, name: String,
                                            locale: Locale?, settle: TimeInterval) throws {
    let dir = try XCTUnwrap(ProcessInfo.processInfo.environment["SNIPPETBAR_RENDER_DIR"])
    _ = NSApplication.shared
    let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: size.width, height: size.height),
                          styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
    window.isReleasedWhenClosed = false
    window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    // cacheDisplay skips the window's own background, which the real window
    // draws under the content (Retro paints its own floor over it).
    let host = NSHostingView(rootView: view.frame(width: size.width, height: size.height)
        .background(Color(nsColor: .windowBackgroundColor))
        .environment(\.locale, locale ?? .current))
    window.contentView = host
    window.setContentSize(size)
    host.frame = NSRect(origin: .zero, size: size)
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(settle))
    host.layoutSubtreeIfNeeded()
    RunLoop.main.run(until: Date().addingTimeInterval(0.2))
    let scale = 2
    let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width) * scale,
                                             pixelsHigh: Int(size.height) * scale, bitsPerSample: 8,
                                             samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                             colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
    rep.size = size
    host.cacheDisplay(in: host.bounds, to: rep)
    let url = URL(fileURLWithPath: dir).appending(path: name)
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: url)
    window.close()
    print("wrote \(name)")
}

@MainActor
private final class InertRegistrar: HotKeyRegistering {
    var onPress: ((UInt32) -> Void)?
    func register(_ shortcut: SnippetShortcut, id: UInt32) -> OSStatus { noErr }
    func unregisterAll() {}
}

@MainActor
final class RenderSnapshotTests: XCTestCase {
    private enum Look: String, CaseIterable {
        case retro, standardLight = "standard-light", standardDark = "standard-dark"
        var theme: VisualTheme { self == .retro ? .retro : .standard }
        // Retro is rendered on a light system appearance: the worst case for
        // native leftovers, since Retro must force its own dark look.
        var dark: Bool { self == .standardDark }
    }

    override func setUpWithError() throws {
        try XCTSkipIf(ProcessInfo.processInfo.environment["SNIPPETBAR_RENDER_DIR"] == nil,
                      "Set SNIPPETBAR_RENDER_DIR to render screenshots.")
    }

    func testRenderFrenchSurfaces() throws {
        let locale = Locale(identifier: "fr-FR")
        let root = FileManager.default.temporaryDirectory.appending(path: "SnippetBarFrenchRender-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let defaultsURL = root.appending(path: "defaults.json")
        try RenderFixture.document.encode().write(to: defaultsURL)
        let model = AppModel(environment: ["SNIPPETBAR_DATA_DIRECTORY": root.appending(path: "data").path],
                             defaultsURL: defaultsURL, registrar: InertRegistrar(),
                             actions: SnippetActions(observeWorkspace: false), panelCloser: .inertForTests())
        let store = try XCTUnwrap(model.store)
        XCTAssertTrue(model.flushPendingWrites())
        try ThemeLocalization.$languageOverride.withValue(locale.identifier) {
            XCTAssertEqual(SettingsPage.display.title, "Apparence")
            for look in Look.allCases {
                let (defaults, suite) = ThrowawayDefaults.make("SnippetBarFrenchRender")
                defer { ThrowawayDefaults.remove(suite) }
                defaults.set(look.theme.rawValue, forKey: VisualTheme.defaultsKey)
                let panel = SnippetMenuPanel(model: model, openManager: {}, openSettings: {}, bodyHeightLimit: 1000)
                    .defaultAppStorage(defaults).environment(\.locale, locale)
                let panelSize = NSHostingView(rootView: panel).fittingSize
                XCTAssertEqual(panelSize.width, 320)
                try renderSnapshot(panel, size: panelSize, dark: look.dark,
                                   name: "fr-panel-\(look.rawValue).png", locale: locale)
                @MainActor func windowRoot(_ view: some View) -> some View {
                    SnippetWindowRoot { view }.defaultAppStorage(defaults)
                }
                try renderSnapshot(windowRoot(SnippetSettingsView(store: store, model: model,
                    pane: .snippet(Selection(category: "Tools", name: "Sign-off")), version: "1.3.8")),
                    size: SnippetManagerWindowController.contentSize, dark: look.dark,
                    name: "fr-dashboard-\(look.rawValue).png", locale: locale)
                for page in SettingsPage.allCases {
                    try renderSnapshot(windowRoot(SnippetSettingsView(store: store, model: model,
                        pane: .settings(page), version: "1.3.8", cliPath: "/Applications/Snippet Bar.app/Contents/Helpers/snippet-bar", cliPresent: true)),
                        size: SnippetManagerWindowController.contentSize, dark: look.dark,
                        name: "fr-settings-\(page.rawValue)-\(look.rawValue).png", locale: locale)
                }
                try renderSnapshot(windowRoot(SnippetSettingsView(store: store, model: model,
                    pane: .settings(.display), version: "1.3.8")),
                    size: CGSize(width: 520, height: 1000), dark: look.dark,
                    name: "fr-settings-display-full-\(look.rawValue).png", locale: locale)
                let snippet = RenderFixture.document.categories[0].snippets[0]
                try renderSnapshot(SnippetEditorSheet(state: .edit(category: "Everyday", snippet: snippet), document: store.document) { _, _, _, _, _, _ in }
                    .themeRoot(brand: SnippetTheme.brand, allowsSweep: false).defaultAppStorage(defaults),
                    size: CGSize(width: 540, height: 600), dark: look.dark,
                    name: "fr-editor-\(look.rawValue).png", locale: locale)
            }
        }
    }

    func testRenderManagerSurfaces() throws {
        let store = SnippetStore(persistence: RenderNoopPersistence(document: RenderFixture.document),
                                 initialDocument: RenderFixture.document)
        let empty = SnippetDocument(categories: [])
        let emptyStore = SnippetStore(persistence: RenderNoopPersistence(document: empty), initialDocument: empty)
        // XCTest has no app version metadata; preview the actual source plist.
        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let info = try XCTUnwrap(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: sourceRoot.appending(path: "Config/Info.plist")),
            format: nil) as? [String: Any])
        let version = try XCTUnwrap(info["CFBundleShortVersionString"] as? String)
        XCTAssertEqual(info["CFBundleVersion"] as? String, version)
        let window = SnippetManagerWindowController.contentSize
        let root = FileManager.default.temporaryDirectory.appending(path: "SnippetBarDashboardRender-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let defaultsURL = root.appending(path: "defaults.json")
        try RenderFixture.document.encode().write(to: defaultsURL)
        let model = AppModel(environment: ["SNIPPETBAR_DATA_DIRECTORY": root.appending(path: "data").path],
                             defaultsURL: defaultsURL, registrar: InertRegistrar(),
                             actions: SnippetActions(observeWorkspace: false), panelCloser: .inertForTests())
        XCTAssertTrue(model.flushPendingWrites())
        for look in Look.allCases {
            let (defaults, suite) = ThrowawayDefaults.make("SnippetBarRender")
            defer { ThrowawayDefaults.remove(suite) }
            defaults.set(look.theme.rawValue, forKey: VisualTheme.defaultsKey)

            func windowRoot(_ view: some View) -> some View {
                SnippetWindowRoot { view }.defaultAppStorage(defaults)
            }
            let suffix = look.rawValue
            try renderSnapshot(windowRoot(SnippetSettingsView(store: store, pane: .snippet(Selection(category: "Git", name: "Status")), version: version)),
                               size: window, dark: look.dark, name: "after-manager-\(suffix).png")
            for size in [window, SnippetManagerWindowController.minimumContentSize] {
                try renderSnapshot(windowRoot(SnippetSettingsView(store: try XCTUnwrap(model.store), model: model,
                    pane: .snippet(Selection(category: "Mac", name: "Keep Mac Awake")), version: version)),
                    size: size, dark: look.dark,
                    name: "\(size == window ? "after" : "minimum")-dashboard-switch-\(suffix).png")
            }
            for pane in [ManagerPane.snippet(Selection(category: "Tools", name: "List files")), .settings(.display)] {
                try renderSnapshot(windowRoot(SnippetSettingsView(store: store, pane: pane, version: version)),
                                   size: SnippetManagerWindowController.minimumContentSize, dark: look.dark,
                                   name: "minimum-\(pane == .settings(.display) ? "settings" : "window")-\(suffix).png")
            }
            try renderSnapshot(windowRoot(SnippetSettingsView(store: store, version: version)),
                               size: window, dark: look.dark, name: "after-manager-empty-\(suffix).png")
            try renderSnapshot(windowRoot(SnippetSettingsView(store: store, pane: .settings(.display), version: version)),
                               size: window, dark: look.dark, name: "after-appearance-\(suffix).png")
            try renderSnapshot(windowRoot(SnippetSettingsView(store: emptyStore, version: version)),
                               size: window, dark: look.dark, name: "after-no-snippets-\(suffix).png")
            let tools = RenderFixture.document.categories[3].snippets[0]
            try renderSnapshot(SnippetEditorSheet(state: .edit(category: "Tools", snippet: tools)) { _, _, _, _, _, _ in }
                                .themeRoot(brand: SnippetTheme.brand, allowsSweep: false)
                                .defaultAppStorage(defaults),
                               size: CGSize(width: 540, height: 600), dark: look.dark, name: "after-editor-\(suffix).png")
            try renderSnapshot(windowRoot(LoadFailureView(message: "The snippets file is malformed near character 12; expected a string.")),
                               size: CGSize(width: 480, height: 300), dark: look.dark, name: "after-load-failure-\(suffix).png")

            // 1.3.1: the settings pages, the macro recorder and the window chrome.
            let cli = "/Applications/Snippet Bar.app/Contents/Helpers/snippet-bar"
            let statuses: [Selection: MacroRegistration] = [
                Selection(category: "Everyday", name: "Greeting"): .active,
                Selection(category: "Tools", name: "List files"): .active,
                Selection(category: "Tools", name: "Sign-off"): .failed(OSStatus(eventHotKeyExistsErr)),
            ]
            let linkPath = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin/snippet-bar").path
            for page in SettingsPage.allCases {
                try renderSnapshot(windowRoot(SnippetSettingsView(store: store, pane: .settings(page), version: version, cliPath: cli,
                                                                  cliPresent: true,
                                                                  cliLinkPreview: CLILinkSnapshot(linkPath: linkPath, state: .installed,
                                                                                                  removedByUser: false),
                                                                  cliPathPreview: .some(true), previewRegistrations: statuses,
                                                                  dataFile: FileManager.default.homeDirectoryForCurrentUser
                                                                    .appending(path: "Library/Application Support/SnippetBar/snippets.json"))),
                                   size: window, dark: look.dark, name: "after-settings-\(page.rawValue)-\(suffix).png")
            }
            // #21: the link removed by the user, with ~/.local/bin not on PATH.
            try renderSnapshot(windowRoot(SnippetSettingsView(store: store, pane: .settings(.agents), version: version, cliPath: cli,
                                                              cliPresent: true,
                                                              cliLinkPreview: CLILinkSnapshot(linkPath: linkPath, state: .missing,
                                                                                              removedByUser: true),
                                                              cliPathPreview: .some(false))),
                               size: window, dark: look.dark, name: "after-settings-agents-removed-\(suffix).png")
            // 1.3.4: Settings › Appearance whole (Manage Snippets, Show in Dock,
            // Show in menu bar), by default and with the menu-bar icon hidden.
            let tall = CGSize(width: 760, height: 820)
            try renderSnapshot(windowRoot(SnippetSettingsView(store: store, pane: .settings(.display), version: version)),
                               size: tall, dark: look.dark, name: "dock-settings-display-\(suffix).png")
            InterfacePresence(showInDock: true, showInMenuBar: false).store(in: defaults)
            try renderSnapshot(windowRoot(SnippetSettingsView(store: store, pane: .settings(.display), version: version)),
                               size: tall, dark: look.dark, name: "dock-settings-display-dock-only-\(suffix).png")
            InterfacePresence.defaultValue.store(in: defaults)
            if look == .retro {
                defaults.set(false, forKey: MenuBarIconStyle.colouredDefaultsKey)
                try renderSnapshot(windowRoot(SnippetSettingsView(store: store, pane: .settings(.display), version: version)),
                                   size: window, dark: look.dark, name: "after-settings-display-colour-off-retro.png")
                defaults.removeObject(forKey: MenuBarIconStyle.colouredDefaultsKey)
            }
            try renderSnapshot(windowRoot(SnippetSettingsView(store: store, pane: .snippet(Selection(category: "Tools", name: "Sign-off")),
                                                              version: version, previewRegistrations: statuses)),
                               size: window, dark: look.dark, name: "after-manager-macro-\(suffix).png")
            let greeting = RenderFixture.document.categories[0].snippets[0]
            try renderSnapshot(SnippetEditorSheet(state: .edit(category: "Everyday", snippet: greeting), document: RenderFixture.document) { _, _, _, _, _, _ in }
                                .themeRoot(brand: SnippetTheme.brand, allowsSweep: false)
                                .defaultAppStorage(defaults),
                               size: CGSize(width: 540, height: 520), dark: look.dark, name: "after-editor-macro-\(suffix).png")
            try renderSnapshot(SnippetEditorSheet(state: .add(defaultCategory: "Everyday"), document: RenderFixture.document, recording: true) { _, _, _, _, _, _ in }
                                .themeRoot(brand: SnippetTheme.brand, allowsSweep: false)
                                .defaultAppStorage(defaults),
                               size: CGSize(width: 540, height: 520), dark: look.dark, name: "after-editor-recording-\(suffix).png")
            var duplicate = SnippetEditorState.add(defaultCategory: "Everyday")
            duplicate.shortcut = try SnippetShortcut(parsing: "ctrl+opt+1")
            try renderSnapshot(SnippetEditorSheet(state: duplicate, document: RenderFixture.document) { _, _, _, _, _, _ in }
                                .themeRoot(brand: SnippetTheme.brand, allowsSweep: false)
                                .defaultAppStorage(defaults),
                               size: CGSize(width: 540, height: 520), dark: look.dark, name: "after-editor-duplicate-\(suffix).png")
        }
    }

    /// The real Manage Snippets window, built by the app's own
    /// `SnippetManagerWindowController.makeWindow()`, title bar included.
    func testRenderManagerWindowChrome() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SnippetBarRender-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let defaultsURL = root.appending(path: "defaults.json")
        try RenderFixture.document.encode().write(to: defaultsURL)
        let model = AppModel(environment: ["SNIPPETBAR_DATA_DIRECTORY": root.appending(path: "data").path],
                             defaultsURL: defaultsURL, registrar: InertRegistrar(),
                             actions: SnippetActions(observeWorkspace: false), panelCloser: .inertForTests())
        let dir = try XCTUnwrap(ProcessInfo.processInfo.environment["SNIPPETBAR_RENDER_DIR"])
        let sourceRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let info = try XCTUnwrap(try PropertyListSerialization.propertyList(
            from: Data(contentsOf: sourceRoot.appending(path: "Config/Info.plist")), format: nil) as? [String: Any])
        let version = try XCTUnwrap(info["CFBundleShortVersionString"] as? String)
        for look in Look.allCases {
            let (defaults, suite) = ThrowawayDefaults.make("SnippetBarRender")
            defer { ThrowawayDefaults.remove(suite) }
            defaults.set(look.theme.rawValue, forKey: VisualTheme.defaultsKey)
            let window = SnippetManagerWindowController(model: model, defaults: defaults, frameAutosaveName: nil,
                                                        version: version).makeWindow()
            // Standard follows the system; pick light or dark for the render only.
            if !look.theme.isRetro { window.appearance = NSAppearance(named: look.dark ? .darkAqua : .aqua) }
            window.setFrameOrigin(NSPoint(x: -20000, y: -20000))
            window.orderFront(nil)
            RunLoop.main.run(until: Date().addingTimeInterval(0.8))
            let frame = try XCTUnwrap(window.contentView?.superview)
            let rep = try XCTUnwrap(frame.bitmapImageRepForCachingDisplay(in: frame.bounds))
            frame.cacheDisplay(in: frame.bounds, to: rep)
            try XCTUnwrap(rep.representation(using: .png, properties: [:]))
                .write(to: URL(fileURLWithPath: dir).appending(path: "after-window-chrome-\(look.rawValue).png"))
            window.orderOut(nil)
            window.close()
        }
    }

    /// The Retro menu-bar panel (Standard keeps the native menu, drawn by
    /// macOS): the fixture, then 0, 3 and 25 snippets.
    func testRenderMenuBarPanel() throws {
        let three = SnippetDocument(categories: [
            .init(name: "Everyday", snippets: [.init(name: "Greeting", body: "Hello!", shortcut: try SnippetShortcut(parsing: "ctrl+opt+1"))]),
            .init(name: "Git", snippets: [.init(name: "Status", body: "git status"),
                                          .init(name: "Sign-off", body: "Thanks,\nAlex", action: .paste)]),
        ])
        let many = SnippetDocument(categories: (0..<5).map { group in
            .init(name: ["Everyday", "Git", "Mail", "Shell", "Notes"][group], snippets: (0..<5).map { index in
                .init(name: "Snippet \(group * 5 + index + 1)", body: "Line \(index + 1) of a longer body",
                      action: index == 3 ? .paste : (index == 4 ? .execute(executable: "/bin/echo", arguments: ["hi"]) : .copy),
                      shortcut: index == 0 ? try? SnippetShortcut(parsing: "ctrl+opt+\(group + 1)") : nil)
            })
        })
        for (name, document) in [("", RenderFixture.document), ("-0", SnippetDocument(categories: [])), ("-3", three), ("-25", many)] {
            let root = FileManager.default.temporaryDirectory.appending(path: "SnippetBarRender-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let defaultsURL = root.appending(path: "defaults.json")
            try document.encode().write(to: defaultsURL)
            let model = AppModel(environment: ["SNIPPETBAR_DATA_DIRECTORY": root.appending(path: "data").path],
                                 defaultsURL: defaultsURL, registrar: InertRegistrar(),
                                 actions: SnippetActions(observeWorkspace: false), panelCloser: .inertForTests())
            XCTAssertNotNil(model.store)
            let (defaults, suite) = ThrowawayDefaults.make("SnippetBarRender")
            defer { ThrowawayDefaults.remove(suite) }
            XCTAssertTrue(model.flushPendingWrites())
            for look in Look.allCases {
                defaults.set(look.theme.rawValue, forKey: VisualTheme.defaultsKey)
                let panel = SnippetMenuPanel(model: model, openManager: {}, openSettings: {}, bodyHeightLimit: name.isEmpty ? 1000 : SnippetMenuPanel.maximumBodyHeight).defaultAppStorage(defaults)
                let size = NSHostingView(rootView: panel).fittingSize
                XCTAssertGreaterThan(size.height, 0)
                XCTAssertLessThan(size.height, name.isEmpty ? 1200 : 640)
                try renderSnapshot(panel, size: CGSize(width: SnippetMenuPanel.width, height: size.height), dark: look.dark,
                                   name: "after-menubar-panel\(name)-\(look.rawValue).png")
                if name.isEmpty {
                    let snippet = try XCTUnwrap(model.store?.document.snippet(category: "Mac", name: "Keep Mac Awake"))
                    try renderSnapshot(SnippetEditorSheet(state: .edit(category: "Mac", snippet: snippet), document: model.store!.document) { _, _, _, _, _, _ in }
                        .themeRoot(brand: SnippetTheme.brand, allowsSweep: false).defaultAppStorage(defaults),
                        size: CGSize(width: 540, height: 580), dark: look.dark, name: "after-switch-editor-\(look.rawValue).png")
                }
            }
        }
    }

    /// Both themes × coloured on/off, at real menu-bar size on a light and a
    /// dark menu bar (1x and 2x pixels), plus the 2x drawing at 4×.
    func testRenderMenuBarIconSheet() throws {
        let dir = try XCTUnwrap(ProcessInfo.processInfo.environment["SNIPPETBAR_RENDER_DIR"])
        _ = NSApplication.shared
        let rows: [(String, MenuBarIconStyle)] = [
            ("Retro · colour on (default)", .init(theme: .retro, coloured: true)),
            ("Retro · colour off", .init(theme: .retro, coloured: false)),
            ("Standard · colour on", .init(theme: .standard, coloured: true)),
            ("Standard · colour off", .init(theme: .standard, coloured: false)),
        ]
        let rowHeight = 168, labelWidth = 230, barWidth = 120, zoomWidth = 170
        let columns = ["light bar 1x", "light bar 2x", "dark bar 1x", "dark bar 2x", "2x drawing at 4×"]
        let width = labelWidth + barWidth * 4 + zoomWidth + 40
        let height = 40 + rowHeight * rows.count
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height, bitsPerSample: 8,
                                                 samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        rep.size = NSSize(width: width, height: height)
        NSGraphicsContext.saveGraphicsState()
        let context = try XCTUnwrap(NSGraphicsContext(bitmapImageRep: rep))
        NSGraphicsContext.current = context
        context.imageInterpolation = .none
        NSColor(white: 0.97, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: width, height: height).fill()
        let caption: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 12, weight: .medium), .foregroundColor: NSColor.black]
        let small: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.darkGray]
        // Top-left origin helpers.
        func y(_ top: Int, _ h: Int) -> Int { height - top - h }
        for (index, title) in columns.enumerated() {
            let x = labelWidth + barWidth * index
            NSAttributedString(string: title, attributes: small).draw(at: NSPoint(x: x + 6, y: y(12, 16)))
        }
        for (rowIndex, row) in rows.enumerated() {
            let top = 40 + rowIndex * rowHeight
            NSAttributedString(string: row.0, attributes: caption).draw(at: NSPoint(x: 12, y: y(top + 30, 16)))
            NSAttributedString(string: row.1.usesColour ? "coloured image" : "template image (menu bar tints it)",
                               attributes: small).draw(at: NSPoint(x: 12, y: y(top + 50, 14)))
            let image = MenuBarIconImage.image(for: row.1)
            for (index, (dark, scale)) in [(false, 1), (false, 2), (true, 1), (true, 2)].enumerated() {
                let x = labelWidth + barWidth * index + 6
                let barHeight = 24 * scale
                let bar = NSRect(x: x, y: y(top + 20, barHeight), width: barWidth - 12, height: barHeight)
                (dark ? NSColor(white: 0.16, alpha: 1) : NSColor(white: 0.93, alpha: 1)).setFill()
                bar.fill()
                let pixels = try XCTUnwrap(Self.iconPixels(image, scale: scale, tint: dark ? .white : NSColor(white: 0, alpha: 0.85)))
                let target = NSRect(x: Int(bar.midX) - pixels.pixelsWide / 2, y: Int(bar.midY) - pixels.pixelsHigh / 2,
                                    width: pixels.pixelsWide, height: pixels.pixelsHigh)
                pixels.draw(in: target, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: [.interpolation: NSImageInterpolation.none.rawValue])
            }
            // 4× zoom of the 2x drawing, on a mid-grey checker so a template's holes show.
            let zoomX = labelWidth + barWidth * 4 + 6
            let pixels = try XCTUnwrap(Self.iconPixels(image, scale: 2, tint: NSColor(white: 0, alpha: 0.85)))
            let zoom = NSRect(x: zoomX, y: y(top + 6, pixels.pixelsHigh * 4), width: pixels.pixelsWide * 4, height: pixels.pixelsHigh * 4)
            NSColor(white: 0.85, alpha: 1).setFill()
            zoom.fill()
            pixels.draw(in: zoom, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: false, hints: [.interpolation: NSImageInterpolation.none.rawValue])
        }
        NSGraphicsContext.restoreGraphicsState()
        try XCTUnwrap(rep.representation(using: .png, properties: [:])).write(to: URL(fileURLWithPath: dir).appending(path: "menubar-icon-sheet.png"))
        print("wrote menubar-icon-sheet.png")
    }

    /// The icon as the menu bar draws it at one scale: the bitmap for that
    /// scale, a template filled with the bar's ink.
    private static func iconPixels(_ image: NSImage, scale: Int, tint: NSColor) -> NSBitmapImageRep? {
        let size = image.size
        let pixelsWide = Int(size.width) * scale, pixelsHigh = Int(size.height) * scale
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixelsWide, pixelsHigh: pixelsHigh, bitsPerSample: 8,
                                         samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                         bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSGraphicsContext.current?.imageInterpolation = .none
        let rect = NSRect(origin: .zero, size: size)
        image.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                   hints: [.interpolation: NSImageInterpolation.none.rawValue])
        if image.isTemplate {
            tint.setFill()
            rect.fill(using: .sourceIn)
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }
}
