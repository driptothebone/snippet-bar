import Foundation
import TicToolsTheme
import XCTest
@testable import SnippetBar

final class LocalizationTests: XCTestCase {
    func testPrimarySystemLanguageSelectsFrenchOrEnglishFallback() {
        for language in ["fr", "fr-FR", "fr-CH", "fr_CA"] {
            XCTAssertEqual(ThemeLocalization.language(for: language), "fr")
        }
        for language in ["en", "de-CH", "ja", "es", ""] {
            XCTAssertEqual(ThemeLocalization.language(for: language), "en")
        }
    }

    @MainActor
    func testFrenchInterfaceAndEnglishFallback() throws {
        try ThemeLocalization.$languageOverride.withValue("fr-CH") {
            XCTAssertEqual(L("Settings"), "Réglages")
            XCTAssertEqual(L("Dashboard"), "Extraits")
            XCTAssertEqual(SettingsPage.display.title, "Apparence")
            XCTAssertEqual(VisualTheme.standard.detail, "L’apparence standard de macOS.")
            XCTAssertEqual(InterfacePresence.dockTitle, "Afficher dans le Dock")
            XCTAssertEqual(SnippetMenuPanel.tag(.copy), "COPIER")
            XCTAssertEqual(SnippetMacroError.noFocusedTarget.localizedDescription,
                           "L’app ciblée pour le collage n’est plus active.")
            XCTAssertEqual(SnippetDocumentError.expected("string", offset: 12).localizedDescription,
                           "Le fichier des extraits est mal formé près du caractère 12 ; attendu : chaîne de caractères.")
            XCTAssertEqual(SnippetShortcutLabel.text(try SnippetShortcut(parsing: "ctrl+space")), "⌃Espace")
            // Keys in user data must remain verbatim, even when they match a UI key.
            let snippet = SnippetDocument.Snippet(name: "Settings", body: "Copy\nDashboard")
            let state = SnippetEditorState.edit(category: "Display", snippet: snippet)
            XCTAssertEqual(state.name, "Settings")
            XCTAssertEqual(state.body, "Copy\nDashboard")
            XCTAssertEqual(state.category, "Display")
            XCTAssertEqual(state.title, "Modifier l’extrait")
            XCTAssertEqual(L("Copied %@.", "Settings"), "Settings copié.")
        }
        ThemeLocalization.$languageOverride.withValue("de-CH") {
            XCTAssertEqual(L("Settings"), "Settings")
            XCTAssertEqual(InterfacePresence.dockTitle, "Show in Dock")
        }
    }

    func testBothCompiledBundlesContainCompleteFrenchTablesWithMatchingPlaceholders() throws {
        for name in ["SnippetBar_SnippetBar", "SnippetBar_TicToolsTheme"] {
            let fallback = name == "SnippetBar_SnippetBar" ? snippetLocalizationBundle : ThemeLocalization.bundle
            let bundle = ThemeLocalization.resourceBundle(named: name, fallback: fallback)
            func table(_ language: String) throws -> [String: String] {
                let url = try XCTUnwrap(bundle.url(forResource: "Localizable", withExtension: "strings", subdirectory: nil, localization: language))
                return try XCTUnwrap(NSDictionary(contentsOf: url) as? [String: String])
            }
            let en = try table("en"), fr = try table("fr")
            XCTAssertFalse(en.isEmpty)
            XCTAssertEqual(Set(en.keys), Set(fr.keys))
            let pattern = try NSRegularExpression(pattern: #"%(?:\d+\$)?[@d]|%lld"#)
            func placeholders(_ value: String) -> [String] {
                pattern.matches(in: value, range: NSRange(value.startIndex..., in: value))
                    .map { (value as NSString).substring(with: $0.range) }
            }
            for (key, value) in en {
                let french = try XCTUnwrap(fr[key], key)
                XCTAssertFalse(french.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, key)
                XCTAssertEqual(placeholders(value), placeholders(french), key)
            }
        }
    }

    func testPackagedResourceLookupDoesNotEvaluateDevelopmentFallback() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: "SnippetBarLocalization-\(UUID().uuidString).app")
        defer { try? FileManager.default.removeItem(at: root) }
        let resources = root.appending(path: "Contents/Resources")
        try FileManager.default.createDirectory(at: resources, withIntermediateDirectories: true)
        let info: [String: Any] = ["CFBundleIdentifier": "com.example.localization-test", "CFBundlePackageType": "APPL"]
        try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
            .write(to: root.appending(path: "Contents/Info.plist"))
        for (name, source) in [("SnippetBar_SnippetBar", snippetLocalizationBundle), ("SnippetBar_TicToolsTheme", ThemeLocalization.bundle)] {
            let destination = resources.appending(path: name + ".bundle")
            try FileManager.default.copyItem(at: source.bundleURL, to: destination)
            var fallbackUsed = false
            func fallback() -> Bundle { fallbackUsed = true; return source }
            let bundle = ThemeLocalization.resourceBundle(named: name, in: try XCTUnwrap(Bundle(url: root)), fallback: fallback())
            XCTAssertFalse(fallbackUsed)
            XCTAssertEqual(bundle.bundleURL.standardizedFileURL, destination.standardizedFileURL)
            ThemeLocalization.$languageOverride.withValue("fr") {
                let key = name == "SnippetBar_SnippetBar" ? "Settings" : "Theme"
                XCTAssertEqual(ThemeLocalization.localized(key, arguments: [], bundle: bundle), key == "Settings" ? "Réglages" : "Thème")
            }
        }
    }
}
