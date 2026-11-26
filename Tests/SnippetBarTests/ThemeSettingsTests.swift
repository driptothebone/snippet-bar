import Foundation
import TicToolsTheme
import XCTest
@testable import SnippetBar

final class ThemeSettingsTests: XCTestCase {
    private var suiteName = ""
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        (defaults, suiteName) = ThrowawayDefaults.make("SnippetBarThemeTests")
    }

    override func tearDown() {
        ThrowawayDefaults.remove(suiteName)
        defaults = nil
    }

    func testNewInstallDefaultsToRetroWithSweepOnAndAppColour() {
        let preferences = SnippetTheme.preferences(defaults: defaults)
        XCTAssertEqual(preferences.theme, .retro)
        XCTAssertTrue(preferences.crtSweepEnabled)
        XCTAssertEqual(preferences.accentChoice, .app)
    }

    func testStoredChoicesAreKept() {
        defaults.set("standard", forKey: "visualTheme")
        defaults.set(false, forKey: "crtSweepEnabled")
        defaults.set("system", forKey: "accentColour")
        let preferences = SnippetTheme.preferences(defaults: defaults)
        XCTAssertEqual(preferences.theme, .standard)
        XCTAssertFalse(preferences.crtSweepEnabled)
        XCTAssertEqual(preferences.accentChoice, .system)
    }

    func testUnknownOrMalformedValuesFallBackToDefaults() {
        defaults.set("neon", forKey: "visualTheme")
        defaults.set("yes", forKey: "crtSweepEnabled")
        defaults.set("purple", forKey: "accentColour")
        let preferences = SnippetTheme.preferences(defaults: defaults)
        XCTAssertEqual(preferences.theme, .retro)
        XCTAssertTrue(preferences.crtSweepEnabled)
        XCTAssertEqual(preferences.accentChoice, .app)

        defaults.set(42, forKey: "visualTheme")
        XCTAssertEqual(SnippetTheme.preferences(defaults: defaults).theme, .retro)
    }

    func testAppUsesTheSharedSuiteKeysAndItsOwnBrand() {
        XCTAssertEqual(VisualTheme.defaultsKey, "visualTheme")
        XCTAssertEqual(ThemePreferences.sweepDefaultsKey, "crtSweepEnabled")
        XCTAssertEqual(AccentChoice.defaultsKey, "accentColour")
        XCTAssertEqual(SnippetTheme.brand, .snippetBar)
        XCTAssertEqual(SnippetTheme.brand.name, "Snippet Bar")
        XCTAssertEqual(SnippetTheme.brand.wordmark, "SNIPPET-BAR")
    }

    func testVendoredKitVersionAndPixelFontAreAvailable() {
        XCTAssertEqual(TicToolsThemeKit.version, "1.2.9")
        XCTAssertTrue(TicToolsPixelFont.isAvailable, "Press Start 2P should load from the vendored kit's resources")
    }

    func testSweepRunsOnlyInRetroWithSwitchOnAndMotionAllowed() {
        XCTAssertTrue(ThemePreferences.effectiveSweep(theme: .retro, crtSweepEnabled: true, reduceMotion: false))
        XCTAssertFalse(ThemePreferences.effectiveSweep(theme: .retro, crtSweepEnabled: true, reduceMotion: true))
        XCTAssertFalse(ThemePreferences.effectiveSweep(theme: .retro, crtSweepEnabled: false, reduceMotion: false))
        XCTAssertFalse(ThemePreferences.effectiveSweep(theme: .standard, crtSweepEnabled: true, reduceMotion: false))
    }

    func testStandardControlTintFollowsAccentChoice() {
        XCTAssertNotNil(ThemePreferences.controlTint(brand: .snippetBar, theme: .standard, accentChoice: .app))
        XCTAssertNil(ThemePreferences.controlTint(brand: .snippetBar, theme: .standard, accentChoice: .system))
        XCTAssertNotNil(ThemePreferences.controlTint(brand: .snippetBar, theme: .retro, accentChoice: .system))
    }
}

final class ManagerPaneTests: XCTestCase {
    private let document = SnippetDocument(categories: [
        .init(name: "Everyday", snippets: [.init(name: "Greeting", body: "Hello!"), .init(name: "pwd", body: "pwd")]),
        .init(name: "Git", snippets: [.init(name: "Status", body: "git status")]),
    ])

    private func snippet(_ category: String, _ name: String) -> ManagerPane {
        .snippet(Selection(category: category, name: name))
    }

    func testStepsThroughSnippetsInSidebarOrderThenTheSettingsPages() {
        XCTAssertEqual(ManagerPane.step(from: nil, by: 1, in: document), snippet("Everyday", "Greeting"))
        XCTAssertEqual(ManagerPane.step(from: snippet("Everyday", "Greeting"), by: 1, in: document), snippet("Everyday", "pwd"))
        XCTAssertEqual(ManagerPane.step(from: snippet("Everyday", "pwd"), by: 1, in: document), snippet("Git", "Status"))
        XCTAssertEqual(ManagerPane.step(from: snippet("Git", "Status"), by: 1, in: document), snippet("Git", "Status"))
        XCTAssertEqual(ManagerPane.step(from: .settings(.display), by: 1, in: document), .settings(.macros))
        XCTAssertEqual(ManagerPane.step(from: .settings(.macros), by: 1, in: document), .settings(.agents))
        XCTAssertEqual(ManagerPane.step(from: .settings(.agents), by: 1, in: document), .settings(.about))
        XCTAssertEqual(ManagerPane.step(from: .settings(.about), by: 1, in: document), .settings(.about))
    }

    func testStepsUpAndClampsAtTheTop() {
        XCTAssertEqual(ManagerPane.step(from: nil, by: -1, in: document), snippet("Git", "Status"))
        XCTAssertEqual(ManagerPane.step(from: .settings(.display), by: -1, in: document), .settings(.display))
        XCTAssertEqual(ManagerPane.step(from: snippet("Everyday", "Greeting"), by: -1, in: document), snippet("Everyday", "Greeting"))
    }

    func testEmptyDocumentAndStaleSelectionStillReachTheSettingsPages() {
        let empty = SnippetDocument(categories: [])
        XCTAssertNil(ManagerPane.step(from: nil, by: 1, in: empty))
        XCTAssertEqual(ManagerPane.step(from: snippet("Gone", "Deleted"), by: 1, in: document), snippet("Everyday", "Greeting"))
    }

    func testSettingsPagesAreDisplayMacrosAgentsAboutInThatOrder() {
        XCTAssertEqual(SettingsPage.allCases.map(\.title), ["Appearance", "Macros", "Agents", "About"])
    }
}
