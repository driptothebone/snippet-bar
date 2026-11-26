import Foundation

/// Interface language follows macOS (including its per-app language choice).
/// Only French is translated; all other primary languages use English.
public enum ThemeLocalization {
    /// Scoped test/render seam, not a stored application preference.
    @TaskLocal public static var languageOverride: String?

    public static func language(for identifier: String) -> String {
        Locale(identifier: identifier).language.languageCode?.identifier == "fr" ? "fr" : "en"
    }

    public static var language: String {
        language(for: languageOverride ?? Locale.preferredLanguages.first ?? "en")
    }

    /// Packaged apps keep SwiftPM bundles in Contents/Resources. Look there
    /// before evaluating Bundle.module, whose generated accessor traps when
    /// neither its development path nor its expected bundle-root path exists.
    public static func resourceBundle(named name: String, in app: Bundle = .main,
                                      fallback: @autoclosure () -> Bundle) -> Bundle {
        if let url = app.resourceURL?.appendingPathComponent(name + ".bundle"),
           let bundle = Bundle(url: url) { return bundle }
        return fallback()
    }

    public static var bundle: Bundle {
        resourceBundle(named: "SnippetBar_TicToolsTheme", fallback: .module)
    }

    public static func string(_ key: String, _ arguments: CVarArg...) -> String {
        localized(key, arguments: arguments, bundle: bundle)
    }

    public static func localized(_ key: String, arguments: [CVarArg], bundle: Bundle) -> String {
        let localizedBundle = bundle.path(forResource: language, ofType: "lproj").flatMap(Bundle.init(path:)) ?? bundle
        let format = localizedBundle.localizedString(forKey: key, value: key, table: "Localizable")
        return arguments.isEmpty ? format : String(format: format, locale: Locale(identifier: language), arguments: arguments)
    }
}
