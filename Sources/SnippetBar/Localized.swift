import Foundation
import TicToolsTheme

/// Resolve UI literals explicitly: SwiftUI's default Text/Button initializers
/// otherwise look in Bundle.main rather than the SwiftPM resource bundle.
/// Never pass user snippet names, categories, bodies or commands as keys.
var snippetLocalizationBundle: Bundle {
    ThemeLocalization.resourceBundle(named: "SnippetBar_SnippetBar", fallback: .module)
}

func L(_ key: String, _ arguments: CVarArg...) -> String {
    ThemeLocalization.localized(key, arguments: arguments,
        bundle: snippetLocalizationBundle)
}
