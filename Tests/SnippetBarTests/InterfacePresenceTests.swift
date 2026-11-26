import AppKit
import SwiftUI
import TicToolsTheme
import XCTest
@testable import SnippetBar

/// Settings › Appearance › "Show in Dock" and "Show in menu bar": the suite's
/// independent switches, their defaults and how launch/reopen recovers the window.
@MainActor
final class InterfacePresenceTests: XCTestCase {
    private var suite = ""
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        (defaults, suite) = ThrowawayDefaults.make("SnippetBarPresenceTests")
    }

    override func tearDown() {
        ThrowawayDefaults.remove(suite)
    }

    // MARK: - Defaults and stored values

    func testANewInstallIsInTheMenuBarAndNotInTheDock() {
        let presence = InterfacePresence.resolve(defaults: defaults)
        XCTAssertEqual(presence, InterfacePresence(showInDock: false, showInMenuBar: true))
        XCTAssertEqual(presence, .defaultValue)
        XCTAssertEqual(presence.activationPolicy, .accessory)
    }

    func testAnExistingInstallKeepsItsBehaviour() {
        // Snippet Bar never stored a Dock or menu-bar choice: every earlier
        // version was menu-bar only, which is what an update reads.
        for key in ["ui.showMenuBarIcon", "interface.colouredMenuBarIcon", VisualTheme.defaultsKey] {
            defaults.set(false, forKey: key)
        }
        XCTAssertEqual(InterfacePresence.resolve(defaults: defaults), InterfacePresence(showInDock: false, showInMenuBar: true),
                       "other apps' keys and Snippet Bar's other settings change nothing")
    }

    func testStoredChoicesAreReadBack() {
        for (dock, menuBar) in [(true, true), (true, false), (false, true), (false, false)] {
            InterfacePresence(showInDock: dock, showInMenuBar: menuBar).store(in: defaults)
            let presence = InterfacePresence.resolve(defaults: defaults)
            XCTAssertEqual(presence.showInDock, dock)
            XCTAssertEqual(presence.showInMenuBar, menuBar)
            XCTAssertEqual(presence.activationPolicy, dock ? .regular : .accessory)
        }
    }

    func testMalformedOrUnknownValuesAreTheDefaults() {
        defaults.set("yes", forKey: InterfacePresence.dockDefaultsKey)
        defaults.set(["no"], forKey: InterfacePresence.menuBarDefaultsKey)
        XCTAssertEqual(InterfacePresence.resolve(defaults: defaults), .defaultValue)
        defaults.set(true, forKey: InterfacePresence.dockDefaultsKey)
        XCTAssertEqual(InterfacePresence.resolve(defaults: defaults), InterfacePresence(showInDock: true, showInMenuBar: true),
                       "a malformed menu-bar value is on")
    }

    func testBothOffStoredStaysOff() {
        defaults.set(false, forKey: InterfacePresence.dockDefaultsKey)
        defaults.set(false, forKey: InterfacePresence.menuBarDefaultsKey)
        XCTAssertEqual(InterfacePresence.resolve(defaults: defaults), InterfacePresence(showInDock: false, showInMenuBar: false))
    }

    // MARK: - Independent presence

    func testSwitchesAreIndependentInEveryState() {
        for dock in [false, true] {
            for menu in [false, true] {
                let state = InterfacePresence(showInDock: dock, showInMenuBar: menu)
                for on in [false, true] {
                    XCTAssertEqual(state.settingDock(on), InterfacePresence(showInDock: on, showInMenuBar: menu))
                    XCTAssertEqual(state.settingMenuBar(on), InterfacePresence(showInDock: dock, showInMenuBar: on))
                }
            }
        }
    }

    func testTurningOneOffNeverChangesTheOther() {
        let menuBarOnly = InterfacePresence(showInDock: false, showInMenuBar: true)
        XCTAssertEqual(menuBarOnly.settingMenuBar(false), InterfacePresence(showInDock: false, showInMenuBar: false))
        let dockOnly = InterfacePresence(showInDock: true, showInMenuBar: false)
        XCTAssertEqual(dockOnly.settingDock(false), InterfacePresence(showInDock: false, showInMenuBar: false))
        let both = InterfacePresence(showInDock: true, showInMenuBar: true)
        XCTAssertEqual(both.settingDock(false), menuBarOnly, "the other was on: it stays on, nothing else changes")
        XCTAssertEqual(both.settingMenuBar(false), dockOnly)
    }

    func testTheWordingIsTheSuitesWording() {
        XCTAssertEqual(InterfacePresence.dockTitle, "Show in Dock")
        XCTAssertEqual(InterfacePresence.menuBarTitle, "Show in menu bar")
        XCTAssertEqual(InterfacePresence.detail, "Both may be off. Open from Finder, Spotlight or snippet-bar open to show the Dashboard.")
    }

    // MARK: - Reopening and launching

    func testEveryPresenceStateCanBeReopenedAndLaunched() {
        for dock in [false, true] {
            for menu in [false, true] {
                let presence = InterfacePresence(showInDock: dock, showInMenuBar: menu)
                XCTAssertEqual(presence.reopenAction(windowVisible: false), .openDashboard)
                XCTAssertEqual(presence.reopenAction(windowVisible: true), .front)
                XCTAssertTrue(presence.opensDashboardAtLaunch(launchedAsLoginItem: false))
                XCTAssertFalse(presence.opensDashboardAtLaunch(launchedAsLoginItem: true))
            }
        }
    }

    // MARK: - Settings › Appearance, clicked

    /// The two switches hosted in Settings › Appearance and clicked with real
    /// mouse events at their drawn positions (Retro: a lit switch is green).
    func testTheSwitchesAllowBothOffWhenClicked() throws {
        _ = NSApplication.shared
        defaults.set(VisualTheme.retro.rawValue, forKey: VisualTheme.defaultsKey)
        let size = NSSize(width: 520, height: 600)
        let view = DisplaySettingsPage().padding(24).frame(width: size.width, height: size.height, alignment: .top)
            .themeRoot(brand: SnippetTheme.brand).defaultAppStorage(defaults)
        let window = NSWindow(contentRect: NSRect(origin: NSPoint(x: -20000, y: -20000), size: size),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.contentView = NSHostingView(rootView: view)
        window.orderFront(nil)
        settle()

        // Lit by default, from the bottom: Show in menu bar, Colour menu-bar
        // icon, CRT refresh sweep (Show in Dock is off); the Retro controls
        // above draw green too.
        let lit = try litSwitches(in: window)
        XCTAssertGreaterThanOrEqual(lit.count, 3)
        let menuBar = lit[lit.count - 1]

        click(window, at: menuBar)
        XCTAssertEqual(InterfacePresence.resolve(defaults: defaults), InterfacePresence(showInDock: false, showInMenuBar: false))
        let afterFirst = try litSwitches(in: window)
        XCTAssertEqual(afterFirst.count, lit.count - 1, "only the menu-bar switch went dark")
        click(window, at: menuBar)
        XCTAssertEqual(InterfacePresence.resolve(defaults: defaults), .defaultValue, "clicking again restores only the menu bar")
    }

    private func settle() { RunLoop.main.run(until: Date().addingTimeInterval(0.35)) }

    /// The centre of each lit (green) switch in the right half, top to bottom,
    /// in window coordinates.
    private func litSwitches(in window: NSWindow) throws -> [NSPoint] {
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
        var clusters: [[(x: Int, y: Int)]] = []
        for hit in hits.sorted(by: { $0.y < $1.y }) {
            if let last = clusters.last?.last, hit.y - last.y <= Int(8 * scale) { clusters[clusters.count - 1].append(hit) }
            else { clusters.append([hit]) }
        }
        return clusters.map { cluster in
            let x = CGFloat(cluster.map(\.x).reduce(0, +)) / CGFloat(cluster.count) / scale
            let y = CGFloat(cluster.map(\.y).reduce(0, +)) / CGFloat(cluster.count) / scale
            return NSPoint(x: x, y: view.bounds.height - y)
        }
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
}

/// Where the Settings window lands for the panel's gear and Manage Snippets.
final class ManagerDestinationTests: XCTestCase {
    private let document = SnippetDocument(categories: [
        .init(name: "Empty", snippets: []),
        .init(name: "Git", snippets: [.init(name: "Status", body: "git status"), .init(name: "Log", body: "git log")]),
    ])

    func testSettingsIsTheDisplayPage() {
        XCTAssertEqual(ManagerPane.destination(.settings, from: nil, in: document), .settings(.display))
        XCTAssertEqual(ManagerPane.destination(.settings, from: .snippet(Selection(category: "Git", name: "Log")), in: document),
                       .settings(.display))
    }

    func testManageSnippetsKeepsTheSelectedSnippetElseTheFirst() {
        let log = ManagerPane.snippet(Selection(category: "Git", name: "Log"))
        let first = ManagerPane.snippet(Selection(category: "Git", name: "Status"))
        XCTAssertEqual(ManagerPane.destination(.snippets, from: log, in: document), log)
        XCTAssertEqual(ManagerPane.destination(.snippets, from: .settings(.display), in: document), first, "skips the empty category")
        XCTAssertEqual(ManagerPane.destination(.snippets, from: .snippet(Selection(category: "Git", name: "Gone")), in: document), first)
        XCTAssertNil(ManagerPane.destination(.snippets, from: .settings(.about), in: SnippetDocument(categories: [])))
    }

    func testEachRequestIsNew() {
        XCTAssertNotEqual(ManagerRequest(destination: .settings), ManagerRequest(destination: .settings),
                          "asking for Settings again moves the window back there")
    }
}
