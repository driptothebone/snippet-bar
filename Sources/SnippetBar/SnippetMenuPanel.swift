import AppKit
import SwiftUI
import TicToolsTheme

/// The Retro menu-bar dropdown, built on Services Hub's popover
/// (ServicesPopover + ServicesSection) with the same kit parts: the brand
/// header (wordmark, logo, a gear for Settings), one kit section card
/// per category (pixel heading, accent corner brackets, rows separated by
/// rules, outlined COPY / PASTE / RUN and shortcut badges), the grid and
/// scanlines, and a shallow footer with Manage Snippets and Quit. One click
/// runs a snippet's own action. Keyboard: ↑ ↓ move (through the footer too),
/// Return runs, Esc closes, ⌘, opens Settings, ⌘Q quits. Static: no
/// animation. Standard keeps the native menu.
struct SnippetMenuPanel: View {
    let model: AppModel
    var onClose: () -> Void = {}
    /// Opens Manage Snippets (the footer's Manage Snippets, the empty list's
    /// Add Snippet). Tests replace it so nothing is activated.
    var openManager: (@MainActor () -> Void)? = nil
    /// Opens Settings (the header's gear, ⌘,). Tests replace it too.
    var openSettings: (@MainActor () -> Void)? = nil

    enum Item: Hashable {
        case snippet(Selection)
        case switchSnippet(Selection)
        case manage
        case settings
        case quit
    }

    @State private var highlighted: Item?
    @State private var confirmation: String?
    @FocusState private var focused: Bool
    @State private var window: NSWindow?

    /// Services Hub's popover width (ServicesPopover).
    static let width: CGFloat = 320
    /// The scrolling body's tallest size; more snippets scroll.
    static let maximumBodyHeight: CGFloat = 440
    /// Render seam for a full-height capture including the Switches card.
    var bodyHeightLimit: CGFloat = Self.maximumBodyHeight

    var body: some View {
        // ServicesPopover's structure, part for part: header, divider, a
        // scrolling stack of kit section cards, divider, a shallow footer.
        VStack(spacing: 0) {
            header
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(spacing: 12) {
                        cards
                        switchesCard
                    }
                    .padding(16)
                }
                .scrollIndicators(.hidden)
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: bodyHeightLimit)
                .fixedSize(horizontal: false, vertical: true)
                .onChange(of: highlighted) { _, item in if let item { proxy.scrollTo(item) } }
            }
            Divider()
            footer
        }
        .frame(width: Self.width)
        .background(PanelWindowObserver(window: $window, shown: panelShown, hidden: panelHidden))
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear(perform: panelShown)
        .onDisappear(perform: panelHidden)
        .onKeyPress(.downArrow) { move(1); return .handled }
        .onKeyPress(.upArrow) { move(-1); return .handled }
        .onKeyPress(.return) {
            if let highlighted { activate(highlighted) }
            return .handled
        }
        .onKeyPress(.escape) { close(); return .handled }
        .background {
            // Invisible key equivalents: ⌘Q quits and ⌘, opens Settings, as in the menu.
            Group {
                Button(L("Quit Snippet Bar")) { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
                Button(L("Settings…")) { activate(.settings) }.keyboardShortcut(",")
            }
            .buttonStyle(.plain)
            .opacity(0)
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
        }
        .themeRoot(brand: SnippetTheme.brand, allowsSweep: false)
        // Owner (1.3.11): the same corner radius as the suite's other
        // dropdowns, measured on screen at about 20pt (10pt looked sharper).
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Snippet Bar")
    }

    /// The suite's popover header, with the kit's components and sizes
    /// (VoicePopover / ServicesPopover): the brand wordmark and logo on the
    /// left, the gear on the right opening Settings (the suite rule: the
    /// panel closes, then Settings comes to the front).
    private var header: some View {
        HStack(spacing: 8) {
            ThemedBrandHeader(brand: SnippetTheme.brand) { TicToolsPixelLogo(brand: SnippetTheme.brand) }
            Spacer()
            SnippetSettingsButton { activate(.settings) }
                .accessibilityHint(L("Opens Snippet Bar's Settings"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
    }

    // MARK: - Cards (ServicesSection's groupCard / emptyCard)

    @ViewBuilder private var cards: some View {
        if let store = model.store {
            let categories = store.document.categories.map { category in
                SnippetDocument.Category(name: category.name, snippets: category.snippets.filter { $0.kind == .text })
            }.filter { !$0.snippets.isEmpty }
            if categories.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(L("Snippets"))
                    ThemedEmptyState(L("No snippets yet"),
                                     message: L("Add text you paste often, a sign-off or a command. Then it is one click away here."),
                                     systemImage: "doc.on.clipboard") {
                        Button { activate(.manage) } label: { Label(L("Add Snippet"), systemImage: "plus") }
                            .buttonStyle(SnippetButtonStyle())
                            .controlSize(.small)
                            .padding(.top, 2)
                    }
                    .frame(maxWidth: .infinity)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .themedCard(padding: 14)
            }
            ForEach(categories) { category in
                VStack(alignment: .leading, spacing: 10) {
                    sectionHeader(category.name)
                    ForEach(Array(category.snippets.enumerated()), id: \.element.id) { index, snippet in
                        if index > 0 { Divider() }
                        snippetRow(Selection(category: category.name, name: snippet.name), snippet)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .themedCard(padding: 14)
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(L("Snippets"))
                Text(L("Unable to load snippets"))
                    .themedText(.label)
                if let message = model.loadError {
                    Text(message)
                        .themedText(.caption)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .themedCard(padding: 14)
        }
    }

    @ViewBuilder private var switchesCard: some View {
        if let store = model.store, store.document.switchCount > 0 {
            VStack(alignment: .leading, spacing: 10) {
                sectionHeader(L("Switches"))
                ForEach(store.document.categories) { category in
                    ForEach(category.snippets.filter { $0.kind == .switch }) { snippet in
                        switchRow(Selection(category: category.name, name: snippet.name), snippet)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .themedCard(padding: 14)
        }
    }

    private func switchRow(_ selection: Selection, _ snippet: SnippetDocument.Snippet) -> some View {
        let item = Item.switchSnippet(selection)
        let runner = model.switches.runner(for: selection)
        return Toggle(isOn: Binding(get: { runner.isOn }, set: { runner.set($0, command: snippet.body) })) {
            VStack(alignment: .leading, spacing: 1) {
                Text(snippet.name).font(.subheadline).lineLimit(1)
                Text(runner.detail).font(.caption2).foregroundStyle(CRTPalette.dim)
                    .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.themedSwitch)
        .controlSize(.small)
        .background {
            Rectangle().fill(SnippetTheme.brand.accentColor.opacity(highlighted == item ? 0.14 : 0))
                .padding(.horizontal, -6).padding(.vertical, -3)
        }
        .onHover { inside in if inside { highlighted = item } }
        .id(item)
        .help(snippet.body)
    }

    /// The kit's 8pt pixel heading, as in ServicesSection.sectionHeader (Retro).
    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .themedText(.heading)
            .foregroundStyle(.primary)
            .lineLimit(1)
            .padding(.vertical, 3)
            .accessibilityAddTraits(.isHeader)
    }

    /// ServicesSection's trusted row, for a snippet: the name with its action
    /// badge (and its shortcut badge), the first line of its text below in
    /// the dim detail colour. The whole row is the one-click button; hover or
    /// the arrow keys light it with the accent wash and bar of a kit list row.
    private func snippetRow(_ selection: Selection, _ snippet: SnippetDocument.Snippet) -> some View {
        let item = Item.snippet(selection)
        let lit = highlighted == item
        return Button { activate(item) } label: {
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(snippet.name)
                            .font(.subheadline)
                            .lineLimit(1)
                            .truncationMode(.tail)
                            .layoutPriority(1)
                        PanelBadge(text: Self.tag(snippet.action), filled: true)
                        if let shortcut = snippet.shortcut {
                            PanelBadge(text: SnippetShortcutLabel.text(shortcut), filled: false)
                        }
                    }
                    Text(Self.detail(snippet))
                        .font(.caption2)
                        .foregroundStyle(CRTPalette.dim)
                        .lineLimit(1)
                        .truncationMode(.tail)
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
            .background {
                Rectangle()
                    .fill(SnippetTheme.brand.accentColor.opacity(lit ? 0.14 : 0))
                    .padding(.horizontal, -6)
                    .padding(.vertical, -3)
            }
            .overlay(alignment: .leading) {
                Rectangle()
                    .fill(SnippetTheme.brand.accentColor)
                    .frame(width: 2)
                    .padding(.vertical, -3)
                    .offset(x: -6)
                    .opacity(lit ? 1 : 0)
            }
        }
        .buttonStyle(.plain)
        .onHover { inside in if inside { highlighted = item } }
        .id(item)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(snippet.name)
        .accessibilityValue([Self.spokenTag(snippet.action), snippet.shortcut.map(SnippetShortcutLabel.text)]
            .compactMap { $0 }.joined(separator: ", "))
        .accessibilityAddTraits(.isButton)
    }

    /// The row's second line: what the snippet holds (the command for Execute).
    static func detail(_ snippet: SnippetDocument.Snippet) -> String {
        if case let .execute(executable, arguments) = snippet.action {
            return ([executable] + arguments).joined(separator: " ")
        }
        let line = snippet.body.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        return line.trimmingCharacters(in: .whitespaces)
    }

    // MARK: - Footer (ServicesPopover's footer)

    private var footer: some View {
        HStack {
            footerButton(L("Dashboard"), item: .manage, help: L("Open Dashboard"))
            Spacer()
            if let confirmation {
                Text(confirmation)
                    .themedText(.caption)
                    .lineLimit(1)
                    .accessibilityAddTraits(.updatesFrequently)
                Spacer()
            }
            footerButton(L("Quit"), item: .quit, help: L("Quit Snippet Bar (⌘Q)"))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private func footerButton(_ title: String, item: Item, help: String) -> some View {
        TicToolsFooterLink(title, help: help, highlighted: highlighted == item) { activate(item) }
            .onHover { inside in if inside { highlighted = item } }
    }

    // MARK: - Behaviour

    private var items: [Item] {
        let snippets = model.store?.document.categories.flatMap { category in
            category.snippets.filter { $0.kind == .text }.map { Item.snippet(Selection(category: category.name, name: $0.name)) }
        } ?? []
        let switches = model.store?.document.categories.flatMap { category in
            category.snippets.filter { $0.kind == .switch }.map { Item.switchSnippet(Selection(category: category.name, name: $0.name)) }
        } ?? []
        return snippets + switches + Self.fixedItems
    }

    /// The rows after the snippets, in keyboard order.
    static let fixedItems: [Item] = [.manage, .quit]

    private func move(_ offset: Int) {
        highlighted = Self.step(from: highlighted, by: offset, in: items)
    }

    /// The item `offset` rows away, clamped; with nothing highlighted, down
    /// starts at the top and up at the bottom.
    static func step(from current: Item?, by offset: Int, in items: [Item]) -> Item? {
        guard !items.isEmpty else { return nil }
        guard let current, let index = items.firstIndex(of: current) else {
            return offset >= 0 ? items.first : items.last
        }
        return items[min(items.count - 1, max(0, index + offset))]
    }

    private func activate(_ item: Item) {
        switch item {
        case .quit:
            NSApplication.shared.terminate(nil)
        case let .switchSnippet(selection):
            guard let snippet = model.store?.document.snippet(category: selection.category, name: selection.name) else { return }
            model.switches.runner(for: selection).toggle(command: snippet.body)
        case .manage:
            close()
            if let openManager { openManager() } else { model.openManager() }
        case .settings:
            close()
            if let openSettings { openSettings() } else { model.openSettings() }
        case let .snippet(selection):
            guard let snippet = model.store?.document.snippet(category: selection.category, name: selection.name) else { return }
            if case .copy = snippet.action {
                // The clipboard is the result; say so on the glass, then close.
                Task {
                    await model.actions.perform(snippet, from: .panel)
                    confirmation = L("COPIED “%@”", String(describing: snippet.name))
                    try? await Task.sleep(for: .milliseconds(450))
                    close()
                }
            } else {
                // Paste goes back to the app you were in; Execute asks first.
                close()
                Task { await model.actions.perform(snippet, from: .panel) }
            }
        }
    }

    /// The panel is on screen (its content appeared, or MenuBarExtra showed
    /// its window again).
    private func panelShown() {
        model.actions.panelOpened()
        focused = true
        highlighted = nil
        confirmation = nil
        model.panelCloser.panelOpened { close() }
    }

    private func panelHidden() {
        model.panelCloser.panelClosed()
    }

    /// Hides the panel the way MenuBarExtra hides it itself (closing its
    /// window), so the next click on the menu-bar icon opens it again.
    private func close() {
        model.panelCloser.panelClosed()
        window?.close()
        onClose()
    }

    static func tag(_ action: SnippetDocument.Action) -> String {
        switch action {
        case .copy: L("COPY")
        case .paste: L("PASTE")
        case .execute: L("RUN")
        }
    }

    private static func spokenTag(_ action: SnippetDocument.Action) -> String {
        switch action {
        case .copy: L("Copies")
        case .paste: L("Pastes into the app you were using")
        default: L("Runs a command after asking")
        }
    }
}

/// The outlined metadata badge of Services Hub's rows (its `kindBadge`, and
/// `chip` when not filled), from the kit's tokens: 9pt monospaced, square, on
/// the control hairline.
struct PanelBadge: View {
    let text: String
    let filled: Bool

    var body: some View {
        Text(text)
            .font(.system(size: 9, weight: .medium, design: .monospaced))
            .foregroundStyle(filled ? CRTPalette.muted : CRTPalette.dim)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Rectangle().fill(filled ? CRTPalette.panel : Color.clear))
            .overlay(Rectangle().strokeBorder(CRTPalette.controlLine, lineWidth: 1))
    }
}

/// Hands back the panel's window (it closes itself after an action and on
/// outside clicks) and reports when that window is shown or hidden: a
/// MenuBarExtra window is reused, so appearing once is not enough.
struct PanelWindowObserver: NSViewRepresentable {
    @Binding var window: NSWindow?
    let shown: @MainActor () -> Void
    let hidden: @MainActor () -> Void

    func makeNSView(context: Context) -> ObserverView {
        let view = ObserverView()
        view.onWindow = { window = $0 }
        view.onShown = shown
        view.onHidden = hidden
        return view
    }

    func updateNSView(_ view: ObserverView, context: Context) {
        view.onShown = shown
        view.onHidden = hidden
    }

    final class ObserverView: NSView {
        var onWindow: (NSWindow?) -> Void = { _ in }
        var onShown: @MainActor () -> Void = {}
        var onHidden: @MainActor () -> Void = {}
        private var observers: [NSObjectProtocol] = []
        private var wasVisible = false

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            let window = self.window
            DispatchQueue.main.async { [weak self] in self?.onWindow(window) }
            guard let window else { return }
            for name in [NSWindow.didChangeOcclusionStateNotification, NSWindow.willCloseNotification] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak self] note in
                    let closing = note.name == NSWindow.willCloseNotification
                    MainActor.assumeIsolated { self?.update(closing: closing) }
                })
            }
            update(closing: false)
        }

        private func update(closing: Bool) {
            let visible = !closing && window?.isVisible == true && window?.occlusionState.contains(.visible) == true
            guard visible != wasVisible else { return }
            wasVisible = visible
            if visible { onShown() } else { onHidden() }
        }
    }
}
