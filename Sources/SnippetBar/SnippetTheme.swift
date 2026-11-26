import AppKit
import SwiftUI
import TicToolsTheme

/// Snippet Bar's part of the shared tic-tools look (vendored `TicToolsTheme`):
/// the brand preset, and the stored settings it reads. Retro CRT is the
/// default; Standard is opt-in in Manage Snippets › Appearance.
enum SnippetTheme {
    static let brand = TicToolsBrand.snippetBar

    /// The stored appearance settings, read outside SwiftUI. Missing or
    /// unknown values fall back to the kit defaults: Retro, sweep on, the
    /// app's own colour.
    static func preferences(defaults: UserDefaults = .standard) -> ThemePreferences {
        ThemePreferences.resolve(defaults: defaults)
    }
}

/// A window's theme root: the kit root (backdrop, glass, sweep, tint) plus
/// the window chrome.
struct SnippetWindowRoot<Content: View>: View {
    @AppStorage(VisualTheme.defaultsKey) private var theme: VisualTheme = .defaultTheme
    private let content: Content

    init(@ViewBuilder content: () -> Content) { self.content = content() }

    var body: some View {
        content
            .background(SnippetWindowChrome(theme: theme))
            .themeRoot(brand: SnippetTheme.brand)
    }
}

/// The window chrome, the same as Visualizer's window in Retro: the title bar
/// goes transparent over the CRT floor with its title hidden and no separator,
/// so the system bar no longer reads as a grey slab above the CRT header.
/// Standard keeps every system default (the title stays visible).
///
/// Unlike an async one-shot (the kit's `ThemedWindowChrome`), it applies the
/// moment the view joins its window and again whenever the window becomes
/// key or main or is shown again, so a window SwiftUI attaches late, or
/// re-dresses when it reopens, never keeps the grey bar. The window keeps its title for the
/// Window menu, Mission Control and VoiceOver.
struct SnippetWindowChrome: NSViewRepresentable {
    let theme: VisualTheme

    func makeNSView(context: Context) -> ChromeView {
        let view = ChromeView()
        view.theme = theme
        return view
    }

    func updateNSView(_ view: ChromeView, context: Context) {
        view.theme = theme
        view.apply()
    }

    /// The chrome values for a theme (unit-tested; the view only applies them).
    struct Values: Equatable {
        let titlebarAppearsTransparent: Bool
        let titleVisibility: NSWindow.TitleVisibility
        let titlebarSeparatorStyle: NSTitlebarSeparatorStyle
        let usesFloorBackground: Bool
        /// Retro is dark like Visualizer's window (its root forces dark mode),
        /// set on the window itself so the bar and traffic lights are dark
        /// from the first frame; Standard leaves the window's appearance alone.
        let appearance: NSAppearance.Name?

        static func `for`(_ theme: VisualTheme) -> Values {
            theme.isRetro
                ? Values(titlebarAppearsTransparent: true, titleVisibility: .hidden, titlebarSeparatorStyle: .none,
                         usesFloorBackground: true, appearance: .darkAqua)
                : Values(titlebarAppearsTransparent: false, titleVisibility: .visible, titlebarSeparatorStyle: .automatic,
                         usesFloorBackground: false, appearance: nil)
        }
    }

    static func apply(_ theme: VisualTheme, to window: NSWindow) {
        let values = Values.for(theme)
        window.titlebarAppearsTransparent = values.titlebarAppearsTransparent
        window.titleVisibility = values.titleVisibility
        window.titlebarSeparatorStyle = values.titlebarSeparatorStyle
        window.backgroundColor = values.usesFloorBackground ? NSColor(CRTPalette.floor) : .windowBackgroundColor
        if let name = values.appearance {
            window.appearance = NSAppearance(named: name)
            darkened.add(window)
        } else if darkened.contains(window) {
            // Standard touches nothing it did not set: only Retro's dark is undone.
            window.appearance = nil
            darkened.remove(window)
        }
    }

    /// Windows Retro made dark, so Standard can hand them back to the system.
    @MainActor private static let darkened = NSHashTable<NSWindow>.weakObjects()

    final class ChromeView: NSView {
        var theme: VisualTheme = .defaultTheme
        private var observers: [NSObjectProtocol] = []

        /// Leaving the window (nil) drops the observers too.
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else { return }
            apply()
            for name in [NSWindow.didBecomeKeyNotification, NSWindow.didBecomeMainNotification,
                         NSWindow.didChangeOcclusionStateNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    MainActor.assumeIsolated { self?.apply() }
                })
            }
        }

        func apply() {
            guard let window else { return }
            SnippetWindowChrome.apply(theme, to: window)
        }
    }
}

/// The menu-bar icon: per theme, plus the "Colour menu-bar icon" switch
/// (Settings › Appearance), as Voice Hub does it. Retro draws the pixel clipboard
/// from the app icon, in Snippet Bar's greens by default or as a template the
/// menu bar tints when the switch is off. Standard always draws today's `</>`
/// as a template glyph, so the switch only acts in Retro.
struct MenuBarIconStyle: Equatable {
    static let colouredDefaultsKey = "interface.colouredMenuBarIcon"
    static let colouredDefault = true

    let theme: VisualTheme
    let coloured: Bool

    var usesColour: Bool { theme.isRetro && coloured }

    enum Artwork: Equatable { case pixelClipboard, codeGlyph }
    var artwork: Artwork { theme.isRetro ? .pixelClipboard : .codeGlyph }

    /// A missing or non-boolean switch is on; a missing or unknown theme is Retro.
    static func resolve(defaults: UserDefaults = .standard) -> Self {
        Self(theme: ThemePreferences.resolve(defaults: defaults).theme,
             coloured: defaults.object(forKey: colouredDefaultsKey) as? Bool ?? colouredDefault)
    }
}

/// Multi-line text entry styled from the kit's field tokens (the kit has a
/// single-line field only). Retro: the square panel with the control hairline,
/// the accent hairline and glow on focus. Standard: the native editor with a
/// rounded hairline, like a rounded-border field. Values on unconditional
/// modifiers, so a theme switch keeps the text and the editor.
struct SnippetTextEditor: View {
    @Binding var text: String
    var monospaced = false
    @Environment(\.visualTheme) private var theme
    @Environment(\.ticToolsBrand) private var brand
    @FocusState private var focused: Bool

    var body: some View {
        let retro = theme.isRetro
        let lit = retro && focused
        TextEditor(text: $text)
            .font(monospaced || retro ? .system(.body, design: .monospaced) : .body)
            .scrollContentBackground(retro ? .hidden : .automatic)
            .focused($focused)
            .padding(4)
            .background(retro ? AnyShapeStyle(CRTPalette.panel) : AnyShapeStyle(Color(nsColor: .textBackgroundColor)))
            .clipShape(RoundedRectangle(cornerRadius: retro ? 0 : 5, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: retro ? 0 : 5, style: .continuous)
                    .strokeBorder(lit ? brand.accentColor : (retro ? CRTPalette.controlLine : Color.primary.opacity(0.15)),
                                  lineWidth: 1)
            )
            .shadow(color: lit ? brand.accentColor.opacity(0.4) : .clear, radius: 4)
    }
}
