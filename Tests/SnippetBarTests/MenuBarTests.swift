import AppKit
import SwiftUI
import TicToolsTheme
import XCTest
@testable import SnippetBar

@MainActor
final class MenuBarTests: XCTestCase {
    func testColouredIconIsOnByDefaultAndOnlyActsInRetro() throws {
        let (defaults, suite) = ThrowawayDefaults.make("SnippetBarIconTests")
        defer { ThrowawayDefaults.remove(suite) }
        XCTAssertEqual(MenuBarIconStyle.resolve(defaults: defaults), .init(theme: .retro, coloured: true))
        XCTAssertTrue(MenuBarIconStyle.resolve(defaults: defaults).usesColour)
        defaults.set(false, forKey: MenuBarIconStyle.colouredDefaultsKey)
        XCTAssertFalse(MenuBarIconStyle.resolve(defaults: defaults).usesColour)
        defaults.set(true, forKey: MenuBarIconStyle.colouredDefaultsKey)
        defaults.set("standard", forKey: VisualTheme.defaultsKey)
        XCTAssertFalse(MenuBarIconStyle.resolve(defaults: defaults).usesColour, "Standard is always a template")
        XCTAssertEqual(MenuBarIconStyle.resolve(defaults: defaults).artwork, .codeGlyph)
        defaults.set("yes", forKey: MenuBarIconStyle.colouredDefaultsKey)
        XCTAssertTrue(MenuBarIconStyle.resolve(defaults: defaults).coloured, "a malformed value falls back to on")
    }

    func testIconImagesAreTemplateExactlyWhenNotColoured() {
        XCTAssertFalse(MenuBarIconImage.image(for: .init(theme: .retro, coloured: true)).isTemplate)
        XCTAssertTrue(MenuBarIconImage.image(for: .init(theme: .retro, coloured: false)).isTemplate)
        XCTAssertTrue(MenuBarIconImage.image(for: .init(theme: .standard, coloured: true)).isTemplate)
        let clipboard = MenuBarIconImage.clipboard(coloured: true)
        XCTAssertEqual(clipboard.size, NSSize(width: 18, height: 18))
        let pixelWidths = clipboard.representations.map(\.pixelsWide).sorted()
        XCTAssertEqual(pixelWidths, [18, 36], "one bitmap per scale, no resampling")
    }

    func testClipboardCellsAreWholePixelsInsideTheIcon() {
        for scale in [1, 2] {
            let cells = MenuBarIconImage.clipboardCells(scale: scale)
            XCTAssertFalse(cells.isEmpty)
            let limit = MenuBarIconImage.pointSize * scale
            for cell in cells {
                XCTAssertEqual(cell.side, scale, "one sprite pixel per point")
                XCTAssertTrue(cell.x >= 0 && cell.y >= 0 && cell.x + cell.side <= limit && cell.y + cell.side <= limit)
            }
        }
        // Both scales draw the full 16×16 sprite, inked rows centred: 2...15 of 18.
        XCTAssertEqual(MenuBarIconImage.clipboardCells(scale: 1).count, TicToolsLogo.clipboard.cells().count)
        XCTAssertEqual(MenuBarIconImage.clipboardCells(scale: 2).count, TicToolsLogo.clipboard.cells().count)
        let rows = MenuBarIconImage.clipboardCells(scale: 1).map(\.y)
        XCTAssertEqual(rows.min(), 2)
        XCTAssertEqual(rows.max(), 15, "14-point ink, centred in the 18-point cell like the rest of the suite")
    }

    func testPanelGrowsWithItsSnippetsButScrollsALongList() throws {
        func panelHeight(snippets count: Int) throws -> CGFloat {
            let root = FileManager.default.temporaryDirectory.appending(path: "SnippetBarPanel-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let defaultsURL = root.appending(path: "defaults.json")
            let document = SnippetDocument(categories: [.init(name: "Many", snippets: (0..<count).map { .init(name: "snippet \($0)", body: "b") })])
            try document.encode().write(to: defaultsURL)
            let model = AppModel(environment: ["SNIPPETBAR_DATA_DIRECTORY": root.appending(path: "data").path], defaultsURL: defaultsURL,
                                 registrar: FakeRegistrar(), actions: SnippetActions(observeWorkspace: false), panelCloser: .inertForTests())
            return NSHostingView(rootView: SnippetMenuPanel(model: model)).fittingSize.height
        }
        let short = try panelHeight(snippets: 2)
        let long = try panelHeight(snippets: 80)
        XCTAssertGreaterThan(long, short)
        XCTAssertLessThan(long, 640, "a long list scrolls inside the panel instead of growing past the screen")
    }

    func testPanelKeyboardStepsClampAndStartAtTheEnds() {
        let a = SnippetMenuPanel.Item.snippet(Selection(category: "A", name: "a"))
        let items: [SnippetMenuPanel.Item] = [a, .manage, .quit]
        XCTAssertEqual(SnippetMenuPanel.step(from: nil, by: 1, in: items), a)
        XCTAssertEqual(SnippetMenuPanel.step(from: nil, by: -1, in: items), .quit)
        XCTAssertEqual(SnippetMenuPanel.step(from: a, by: 1, in: items), .manage)
        XCTAssertEqual(SnippetMenuPanel.step(from: .quit, by: 1, in: items), .quit)
        XCTAssertEqual(SnippetMenuPanel.step(from: a, by: -1, in: items), a)
        XCTAssertNil(SnippetMenuPanel.step(from: nil, by: 1, in: []))
    }

    func testThePanelHeaderGearOpensSettings() throws {
        _ = NSApplication.shared
        let root = FileManager.default.temporaryDirectory.appending(path: "SnippetBarHeader-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let defaultsURL = root.appending(path: "defaults.json")
        try Data(#"{"Git": {"Status": "git status"}}"#.utf8).write(to: defaultsURL)
        let model = AppModel(environment: ["SNIPPETBAR_DATA_DIRECTORY": root.appending(path: "data").path], defaultsURL: defaultsURL,
                             registrar: FakeRegistrar(), actions: SnippetActions(observeWorkspace: false), panelCloser: .inertForTests())
        let (defaults, suite) = ThrowawayDefaults.make("SnippetBarHeader")
        defer { ThrowawayDefaults.remove(suite) }
        defaults.set(VisualTheme.retro.rawValue, forKey: VisualTheme.defaultsKey)
        var opened = 0, managed = 0
        let panel = SnippetMenuPanel(model: model, openManager: { managed += 1 }, openSettings: { opened += 1 }).defaultAppStorage(defaults)
        let host = NSHostingView(rootView: panel)
        let size = host.fittingSize
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        window.orderFront(nil)
        RunLoop.main.run(until: Date().addingTimeInterval(0.4))

        // The header: the wordmark on the left, the gear button on the right,
        // found by its drawn outline in the top-right corner.
        let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / host.bounds.width
        var xs: [Int] = [], ys: [Int] = []
        for y in 0..<Int(60 * scale) {
            for x in Int((host.bounds.width - 70) * scale)..<rep.pixelsWide {
                if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                   (c.redComponent + c.greenComponent + c.blueComponent) / 3 > 0.3 { xs.append(x); ys.append(y) }
            }
        }
        XCTAssertFalse(xs.isEmpty, "a gear button in the header's top-right corner")
        let gear = NSPoint(x: CGFloat(xs.min()! + xs.max()!) / 2 / scale,
                           y: host.bounds.height - CGFloat(ys.min()! + ys.max()!) / 2 / scale)
        XCTAssertGreaterThan(gear.x, host.bounds.width - 70)
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            window.sendEvent(NSEvent.mouseEvent(with: type, location: gear, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                                windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                                pressure: type == .leftMouseDown ? 1 : 0)!)
        }
        RunLoop.main.run(until: Date().addingTimeInterval(0.3))
        XCTAssertEqual(opened, 1, "the gear opens Settings")
        XCTAssertEqual(managed, 0, "not Manage Snippets")
    }
}
