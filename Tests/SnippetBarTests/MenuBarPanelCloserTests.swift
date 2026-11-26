import AppKit
import XCTest
@testable import SnippetBar

@MainActor
final class MenuBarPanelCloserTests: XCTestCase {
    private final class Fake {
        var monitors: [Int: @MainActor () -> Void] = [:]
        var nextToken = 0
        var removed: [Int] = []
        var posted: [String] = []
        let center = NotificationCenter()

        @MainActor func seams() -> MenuBarPanelCloser.Seams {
            var seams = MenuBarPanelCloser.Seams()
            seams.addGlobalMonitor = { handler in
                self.nextToken += 1
                self.monitors[self.nextToken] = handler
                return self.nextToken
            }
            seams.removeMonitor = { token in
                let token = token as! Int
                self.removed.append(token)
                self.monitors[token] = nil
            }
            seams.center = center
            seams.post = { self.posted.append($0) }
            return seams
        }

        @MainActor func clickElsewhere() { for handler in Array(monitors.values) { handler() } }

        func otherAppOpened(_ identifier: String) {
            center.post(name: MenuBarPanelCloser.panelDidOpen, object: identifier)
        }
    }

    private let own = "com.driptothebone.snippetbar"

    func testOpeningInstallsOneMonitorAndAnnouncesTheOwnBundleID() {
        let fake = Fake()
        let closer = MenuBarPanelCloser(ownBundleIdentifier: own, seams: fake.seams())
        XCTAssertFalse(closer.hasMonitor, "no monitor while closed")
        closer.panelOpened {}
        closer.panelOpened {} // shown twice (appear + window shown): still one monitor, one post
        XCTAssertTrue(closer.hasMonitor)
        XCTAssertEqual(fake.monitors.count, 1)
        XCTAssertEqual(fake.posted, [own])
        closer.panelClosed()
        XCTAssertFalse(closer.hasMonitor)
        XCTAssertEqual(fake.removed, [1])
        XCTAssertTrue(fake.monitors.isEmpty, "the monitor is removed on close")
    }

    func testAClickInAnotherAppClosesThePanelOnceAndRemovesTheMonitor() {
        let fake = Fake()
        let closer = MenuBarPanelCloser(ownBundleIdentifier: own, seams: fake.seams())
        var closes = 0
        closer.panelOpened { closes += 1 }
        fake.clickElsewhere()
        XCTAssertEqual(closes, 1)
        XCTAssertFalse(closer.isOpen)
        XCTAssertTrue(fake.monitors.isEmpty)
        fake.clickElsewhere()
        XCTAssertEqual(closes, 1, "nothing more once closed")
    }

    func testAnotherTicToolsPanelClosesOursButOurOwnAnnouncementDoesNot() {
        let fake = Fake()
        let closer = MenuBarPanelCloser(ownBundleIdentifier: own, seams: fake.seams())
        var closes = 0
        closer.panelOpened { closes += 1 }
        fake.otherAppOpened(own)
        XCTAssertEqual(closes, 0, "our own notification is ignored")
        XCTAssertTrue(closer.isOpen)
        fake.otherAppOpened("com.driptothebone.voicehub")
        XCTAssertEqual(closes, 1)
        XCTAssertFalse(closer.isOpen)
        XCTAssertTrue(fake.monitors.isEmpty)
    }

    func testNotificationsWhileClosedDoNothingAndReopeningWorks() {
        let fake = Fake()
        let closer = MenuBarPanelCloser(ownBundleIdentifier: own, seams: fake.seams())
        var closes = 0
        fake.otherAppOpened("com.example.other")
        closer.otherPanelOpened(sender: nil)
        XCTAssertEqual(closes, 0)
        closer.panelOpened { closes += 1 }
        closer.panelClosed()            // MenuBarExtra closed it itself
        fake.otherAppOpened("com.example.other")
        XCTAssertEqual(closes, 0)
        closer.panelOpened { closes += 1 } // the next icon click
        XCTAssertEqual(fake.posted, [own, own])
        XCTAssertEqual(fake.monitors.count, 1)
        fake.clickElsewhere()
        XCTAssertEqual(closes, 1)
    }

    // Installed 1.3.10 fix (#8): the click monitor misses ⌘-Tab, focus taken
    // by another app and sleep, so the open panel also closes when Snippet Bar
    // resigns active, when any other app activates and on wake. Both centres
    // are in-process (NotificationCenter.default, NSWorkspace's own), so these
    // posts never reach other apps.

    /// An open closer and an expectation fulfilled when it closes the panel
    /// (inverted when it must stay open).
    private func openCloser(own identifier: String, fake: Fake, expectClose: Bool) -> (MenuBarPanelCloser, XCTestExpectation) {
        let closer = MenuBarPanelCloser(ownBundleIdentifier: identifier, seams: fake.seams())
        let closed = expectation(description: expectClose ? "panel closed" : "panel stays open")
        closed.isInverted = !expectClose
        closer.panelOpened { closed.fulfill() }
        return (closer, closed)
    }

    func testResigningActiveClosesTheOpenPanel() {
        let fake = Fake()
        let (closer, closed) = openCloser(own: own, fake: fake, expectClose: true)
        NotificationCenter.default.post(name: NSApplication.didResignActiveNotification, object: nil)
        wait(for: [closed], timeout: 1)
        XCTAssertFalse(closer.isOpen)
        XCTAssertTrue(fake.monitors.isEmpty, "the click monitor goes with the panel")
    }

    func testWakeClosesTheOpenPanel() {
        let fake = Fake()
        let (closer, closed) = openCloser(own: own, fake: fake, expectClose: true)
        NSWorkspace.shared.notificationCenter.post(name: NSWorkspace.didWakeNotification, object: nil)
        wait(for: [closed], timeout: 1)
        XCTAssertFalse(closer.isOpen)
    }

    func testAnotherAppActivatingClosesThePanelButSnippetBarActivatingDoesNot() throws {
        guard let runner = NSRunningApplication.current.bundleIdentifier else {
            throw XCTSkip("the test runner has no bundle identifier to stand in for Snippet Bar")
        }
        let workspace = NSWorkspace.shared.notificationCenter
        let activated: [AnyHashable: Any] = [NSWorkspace.applicationUserInfoKey: NSRunningApplication.current]

        // The test runner stands in for Snippet Bar: its own activation keeps the panel.
        let ownFake = Fake()
        let (ownCloser, stays) = openCloser(own: runner, fake: ownFake, expectClose: false)
        workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil, userInfo: activated)
        wait(for: [stays], timeout: 0.3)
        XCTAssertTrue(ownCloser.isOpen, "Snippet Bar becoming active does not close its own panel")

        // Seen from Snippet Bar, the runner is another app: its activation closes the panel.
        let otherFake = Fake()
        let (closer, closed) = openCloser(own: own, fake: otherFake, expectClose: true)
        workspace.post(name: NSWorkspace.didActivateApplicationNotification, object: nil, userInfo: activated)
        wait(for: [closed], timeout: 1)
        XCTAssertFalse(closer.isOpen)
        XCTAssertTrue(otherFake.monitors.isEmpty)
        ownCloser.panelClosed()
    }

    func testTheSuiteNotificationNameAndClickMask() {
        XCTAssertEqual(MenuBarPanelCloser.panelDidOpen.rawValue, "com.tictools.menubar.panelDidOpen")
        XCTAssertEqual(MenuBarPanelCloser.mouseDownEvents, [.leftMouseDown, .rightMouseDown, .otherMouseDown])
    }
}

extension MenuBarPanelCloser {
    /// Tests never touch the real distributed notification center or install
    /// a global monitor (they would close the owner's open tic-tools panels).
    static func inertForTests() -> MenuBarPanelCloser {
        var seams = Seams()
        seams.addGlobalMonitor = { _ in nil }
        seams.removeMonitor = { _ in }
        seams.center = NotificationCenter()
        seams.post = { _ in }
        return MenuBarPanelCloser(seams: seams)
    }
}
