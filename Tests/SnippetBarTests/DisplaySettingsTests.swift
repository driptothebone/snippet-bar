import AppKit
import SwiftUI
import TicToolsTheme
import XCTest
@testable import SnippetBar

/// Settings › Appearance hosted in a real window and clicked with real mouse
/// events at the switch's drawn position, compared with Visualizer's
/// DisplaySettingsView and Voice Hub's SettingsSection Appearance group:
/// - Accent colour: the kit's row in all three; locked to the app's colour in
///   Retro ("Retro CRT always uses …'s colour"), a picker in Standard.
/// - Colour menu-bar icon: the last row of the kit's Appearance group in all
///   three; ENABLED in Retro (the owner can turn the colour off), and, as in
///   Voice Hub where colour exists only in Retro, disabled in Standard.
@MainActor
final class DisplaySettingsTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!
    private let size = NSSize(width: 520, height: 420)

    override func setUpWithError() throws {
        (defaults, suite) = ThrowawayDefaults.make("SnippetBarDisplayTests")
    }

    override func tearDown() {
        ThrowawayDefaults.remove(suite)
    }

    private func host(theme: VisualTheme) -> NSWindow {
        _ = NSApplication.shared
        defaults.set(theme.rawValue, forKey: VisualTheme.defaultsKey)
        let view = DisplaySettingsPage().padding(24).frame(width: size.width, height: size.height, alignment: .top)
            .themeRoot(brand: SnippetTheme.brand).defaultAppStorage(defaults)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        settle()
        return window
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.35)) }

    /// The centre of the lowest lit switch (the Retro switch track is drawn in
    /// the app's green): the Colour menu-bar icon row.
    private func lowestGreenSwitch(in window: NSWindow) throws -> NSPoint? {
        let view = try XCTUnwrap(window.contentView)
        let rep = try XCTUnwrap(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let scale = CGFloat(rep.pixelsWide) / view.bounds.width
        var hits: [(x: Int, y: Int)] = []
        for y in stride(from: 0, to: rep.pixelsHigh, by: 2) {
            for x in stride(from: rep.pixelsWide / 2, to: rep.pixelsWide, by: 2) {
                guard let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if c.greenComponent > 0.8 && c.redComponent < 0.45 && c.blueComponent < 0.35 { hits.append((x, y)) }
            }
        }
        // Suite order: Colour menu-bar icon, Show in Dock
        // (off), Show in menu bar (lit) — so the colour switch is the
        // second-lowest lit switch.
        var rows: [[(x: Int, y: Int)]] = []
        for hit in hits.sorted(by: { $0.y < $1.y }) {
            if let last = rows.last?.last, hit.y - last.y <= Int(8 * scale) { rows[rows.count - 1].append(hit) }
            else { rows.append([hit]) }
        }
        guard rows.count >= 2 else { return nil }
        let row = rows[rows.count - 2]
        let x = CGFloat(row.map(\.x).reduce(0, +)) / CGFloat(row.count) / scale
        let yTop = CGFloat(row.map(\.y).reduce(0, +)) / CGFloat(row.count) / scale
        return NSPoint(x: x, y: view.bounds.height - yTop) // window coordinates, origin bottom-left
    }

    private func click(_ window: NSWindow, at point: NSPoint) {
        for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
            let event = NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1,
                                           pressure: type == .leftMouseDown ? 1 : 0)!
            window.sendEvent(event)
        }
        settle()
    }

    func testInRetroTheOwnerCanTurnTheMenuBarColourOffAndOnAgain() throws {
        let window = host(theme: .retro)
        defer { window.close() }
        XCTAssertTrue(MenuBarIconStyle.resolve(defaults: defaults).usesColour, "on by default in Retro")
        let point = try XCTUnwrap(try lowestGreenSwitch(in: window), "the lit Colour menu-bar icon switch")

        click(window, at: point)
        XCTAssertEqual(defaults.object(forKey: MenuBarIconStyle.colouredDefaultsKey) as? Bool, false, "a click turns the colour off")
        XCTAssertFalse(MenuBarIconStyle.resolve(defaults: defaults).usesColour)
        XCTAssertTrue(MenuBarIconImage.image(for: .resolve(defaults: defaults)).isTemplate, "the menu bar gets the one-colour template")

        click(window, at: point)
        XCTAssertEqual(defaults.object(forKey: MenuBarIconStyle.colouredDefaultsKey) as? Bool, true, "and on again")
        XCTAssertFalse(MenuBarIconImage.image(for: .resolve(defaults: defaults)).isTemplate)
    }

    func testInStandardTheMenuBarColourRowDoesNothingLikeVoiceHub() throws {
        // Find the row's position in Retro, then click the same place in Standard.
        let retro = host(theme: .retro)
        let point = try XCTUnwrap(try lowestGreenSwitch(in: retro))
        retro.close()
        let window = host(theme: .standard)
        defer { window.close() }
        click(window, at: point)
        XCTAssertNil(defaults.object(forKey: MenuBarIconStyle.colouredDefaultsKey), "disabled in Standard: nothing stored")
        XCTAssertTrue(MenuBarIconImage.image(for: .resolve(defaults: defaults)).isTemplate, "Standard is always the </> template")
    }

    func testAccentColourIsTheKitRowLockedInRetro() {
        // The same kit `AppearanceSettingsSection` as Visualizer and Voice Hub,
        // so the same rule: Retro shows and uses the app's colour, whatever
        // was chosen for Standard; Standard shows the stored choice.
        XCTAssertEqual(AppearanceSettingsSection<EmptyView>.accentPickerShows(stored: "system", theme: .retro), .app)
        XCTAssertEqual(AppearanceSettingsSection<EmptyView>.accentPickerShows(stored: "system", theme: .standard), .system)
        XCTAssertEqual(ThemePreferences.controlTint(brand: .snippetBar, theme: .retro, accentChoice: .system), TicToolsBrand.snippetBar.accentColor)
    }

    func testMenuBarColourRowMatchesTheReferenceRules() {
        XCTAssertEqual(MenuBarColourRow.isEnabled(theme: .retro), true)
        XCTAssertEqual(MenuBarColourRow.isEnabled(theme: .standard), false)
        // Shows the stored choice, dimmed when it cannot act (Voice Hub).
        XCTAssertEqual(MenuBarColourRow.showsOn(stored: false, theme: .retro), false)
        XCTAssertEqual(MenuBarColourRow.showsOn(stored: true, theme: .standard), true)
    }

    func testTheMenuBarLabelRedrawsWhenTheColourSwitchFlips() throws {
        _ = NSApplication.shared
        defaults.set(VisualTheme.retro.rawValue, forKey: VisualTheme.defaultsKey)
        let host = NSHostingView(rootView: MenuBarIconLabel().frame(width: 24, height: 24).defaultAppStorage(defaults))
        let window = NSWindow(contentRect: NSRect(x: -20000, y: -20000, width: 24, height: 24), styleMask: [.borderless],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = host
        window.orderFront(nil)
        func greenPixels() throws -> Int {
            settle()
            let rep = try XCTUnwrap(host.bitmapImageRepForCachingDisplay(in: host.bounds))
            host.cacheDisplay(in: host.bounds, to: rep)
            var count = 0
            for y in 0..<rep.pixelsHigh { for x in 0..<rep.pixelsWide {
                if let c = rep.colorAt(x: x, y: y)?.usingColorSpace(.sRGB), c.alphaComponent > 0.5,
                   c.greenComponent > 0.6, c.redComponent < 0.5, c.blueComponent < 0.5 { count += 1 }
            } }
            return count
        }
        XCTAssertGreaterThan(try greenPixels(), 0, "coloured clipboard by default")
        defaults.set(false, forKey: MenuBarIconStyle.colouredDefaultsKey)
        XCTAssertEqual(try greenPixels(), 0, "the label itself redraws as the one-colour template")
        defaults.set(true, forKey: MenuBarIconStyle.colouredDefaultsKey)
        XCTAssertGreaterThan(try greenPixels(), 0)
    }
}
