import SwiftUI
import TicToolsTheme

/// What the manager's detail column shows: one snippet, or a settings page
/// (Display, Macros, Agents, About).
enum ManagerPane: Hashable {
    case snippet(Selection)
    case settings(SettingsPage)

    /// The pane `offset` rows away from `current` in sidebar order (snippets,
    /// then the settings pages), clamped at both ends. With nothing selected,
    /// a step down starts at the top and a step up at the bottom.
    static func step(from current: ManagerPane?, by offset: Int, in document: SnippetDocument) -> ManagerPane? {
        let snippets = document.categories.flatMap { category in
            category.snippets.map { ManagerPane.snippet(Selection(category: category.name, name: $0.name)) }
        }
        let order: [ManagerPane]
        if case .settings = current { order = SettingsPage.allCases.map { .settings($0) } }
        else { order = snippets }
        guard !order.isEmpty else { return nil }
        guard let current, let index = order.firstIndex(of: current) else {
            return offset >= 0 ? order[0] : order[order.count - 1]
        }
        return order[min(order.count - 1, max(0, index + offset))]
    }

    /// Where a request to show the window lands. Settings is the Display page
    /// (appearance, Dock and menu bar). The snippets keep the selected snippet
    /// if it still exists, else the first one (none: the empty list).
    static func destination(_ destination: ManagerRequest.Destination, from current: ManagerPane?,
                            in document: SnippetDocument) -> ManagerPane? {
        switch destination {
        case .settings:
            return .settings(.display)
        case .snippets:
            if case let .snippet(selection)? = current, document.snippet(category: selection.category, name: selection.name) != nil {
                return current
            }
            return document.categories.lazy.compactMap { category in
                category.snippets.first.map { ManagerPane.snippet(Selection(category: category.name, name: $0.name)) }
            }.first
        }
    }
}

/// A request to show the Settings window at the snippets or at Settings. A
/// new id each time, so asking for the same place again still moves there.
struct ManagerRequest: Equatable {
    enum Destination: Equatable { case snippets, settings }
    let id = UUID()
    let destination: Destination
}

/// Keep the vendored kit unchanged. Its translucent CRT buttons composite
/// onto an opaque app-owned floor, not the grid/glass behind the controls.
struct SnippetButtonStyle: PrimitiveButtonStyle {
    var prominent = false
    @Environment(\.visualTheme) private var theme
    func makeBody(configuration: Configuration) -> some View {
        ThemedButtonStyle(prominent: prominent).makeBody(configuration: configuration)
            .background(theme.isRetro ? CRTPalette.floor : Color.clear)
    }
}

/// The suite's wide Settings gear, shared by the panel and
/// the desktop header. Lit in green while Settings is on screen.
struct SnippetSettingsButton: View {
    var selected = false
    let action: () -> Void

    var body: some View {
        TicToolsSettingsButton(selected: selected,
                               help: selected ? L("Return to Dashboard") : L("Settings"),
                               action: action)
    }
}

struct SnippetSettingsView: View {
    let store: SnippetStore
    /// The running app's macros and data folder; nil in previews and renders.
    let model: AppModel?
    private let version: String
    private let cliPath: String
    private let cliPresent: Bool
    @State private var pane: ManagerPane?
    @State private var editor: SnippetEditorState?
    @State private var deleteRequest: Selection?
    @State private var errorMessage: String?
    @State private var rememberedSnippet: ManagerPane?
    @State private var actionMessage: String?
    /// Test/render seam; production always uses the shared guarded actions.
    var onAction: ((SnippetDocument.Snippet) -> Void)?

    private var showingSettings: Bool {
        if case .settings = pane { return true }
        return false
    }

    init(store: SnippetStore, model: AppModel? = nil, pane: ManagerPane? = nil,
         version: String = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? L("Development"),
         cliPath: String = SnippetCLILocation.path(), cliPresent: Bool? = nil,
         cliLinkPreview: CLILinkSnapshot? = nil, cliPathPreview: Bool?? = nil,
         previewRegistrations: [Selection: MacroRegistration]? = nil, dataFile: URL? = nil) {
        self.cliLinkPreview = cliLinkPreview
        self.cliPathPreview = cliPathPreview
        self.previewRegistrations = previewRegistrations
        self.dataFile = dataFile ?? model?.dataDirectory?.appending(path: "snippets.json")
        self.store = store
        self.model = model
        self.version = version
        self.cliPath = cliPath
        self.cliPresent = cliPresent ?? SnippetCLILocation.exists(at: cliPath)
        _pane = State(initialValue: pane)
    }

    private let dataFile: URL?
    /// Renders only: the ~/.local/bin link and the PATH answer without a running app.
    private let cliLinkPreview: CLILinkSnapshot?
    private let cliPathPreview: Bool??
    /// Renders only: macro states without a running app.
    private let previewRegistrations: [Selection: MacroRegistration]?
    private var registrations: [Selection: MacroRegistration] { previewRegistrations ?? model?.macros.registrations ?? [:] }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                SnippetSidebar(document: store.document, pane: $pane, showingSettings: showingSettings,
                               switches: model?.switches) { selection in
                    if let snippet = snippet(for: selection) { activate(snippet) }
                }
                    .frame(width: 166)
                    .frame(maxHeight: .infinity)
                Divider()
                detail
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
            }
            versionFooter
        }
        .sheet(item: $editor) { state in
            SnippetEditorSheet(state: state, document: store.document, pauseMacros: { model?.macros.setPaused($0) }) { category, name, body, action, shortcut, kind in
                do {
                    // The snippet changed under the open editor (the
                    // snippet-bar command, the dashboard): never undo that silently.
                    if state.changedElsewhere(in: store.document) {
                        errorMessage = L("“%@” was changed elsewhere (for example by the snippet-bar command) while you were editing it. Your edit was not saved. Cancel to see the latest version, then edit again.", String(describing: state.name))
                        return
                    }
                    switch state.mode {
                    case .add:
                        try store.addSnippet(category: category, name: name, body: body, action: action, shortcut: shortcut, kind: kind)
                    case let .edit(originalCategory, originalName):
                        try store.updateSnippet(
                            category: originalCategory,
                            originalName: originalName,
                            newCategory: category,
                            newName: name,
                            body: body,
                            action: action,
                            shortcut: shortcut == state.shortcut ? .keep : .replace(shortcut),
                            kind: kind
                        )
                    }
                    pane = .snippet(Selection(category: category.trimmingCharacters(in: .whitespacesAndNewlines), name: name.trimmingCharacters(in: .whitespacesAndNewlines)))
                    editor = nil
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            // A sheet is its own surface: it gets its own root, kept still.
            .themeRoot(brand: SnippetTheme.brand, allowsSweep: false)
        }
        .confirmationDialog(
            L("Delete this snippet?"),
            isPresented: Binding(
                get: { deleteRequest != nil },
                set: { if !$0 { deleteRequest = nil } }
            ),
            presenting: deleteRequest
        ) { request in
            Button(L("Delete “%@”", String(describing: request.name)), role: .destructive) {
                do {
                    try store.deleteSnippet(category: request.category, name: request.name)
                    pane = nil
                } catch {
                    errorMessage = error.localizedDescription
                }
                deleteRequest = nil
            }
        } message: { request in
            Text(L("This removes “%@” from %@.", String(describing: request.name), String(describing: request.category)))
        }
        .alert(
            L("Snippet Bar Couldn’t Save"),
            isPresented: Binding(
                get: { errorMessage != nil || store.saveError != nil },
                set: { if !$0 { errorMessage = nil; store.clearSaveError() } }
            )
        ) {
            Button(L("OK")) { errorMessage = nil; store.clearSaveError() }
        } message: {
            Text(errorMessage ?? store.saveError?.localizedDescription ?? L("Unknown error"))
        }
        // The panel's gear, ⌘, and Manage Snippets move the open window.
        .onChange(of: model?.managerRequest, initial: true) { _, request in
            if let request {
                if !showingSettings { rememberedSnippet = pane }
                pane = ManagerPane.destination(request.destination, from: request.destination == .snippets ? rememberedSnippet : pane, in: store.document)
            }
        }
    }

    private var versionFooter: some View {
        HStack {
            Text("v\(version)").themedText(.caption)
            Spacer()
            if let actionMessage { Text(actionMessage).themedText(.caption).lineLimit(1) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }

    private var header: some View {
        HStack(spacing: 12) {
            ThemedBrandHeader(brand: SnippetTheme.brand) { TicToolsPixelLogo(brand: SnippetTheme.brand) }
            Spacer()
            Button {
                editor = .add(defaultCategory: store.document.categories.first?.name ?? "General")
            } label: {
                Label(L("Add Snippet"), systemImage: "plus")
            }
            .buttonStyle(SnippetButtonStyle())
            .keyboardShortcut("n")
            SnippetSettingsButton(selected: showingSettings, action: toggleSettings)
                .keyboardShortcut(",")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    @ViewBuilder private var detail: some View {
        switch pane {
        case let .settings(page):
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(page.title)
                        .themedText(.heading, standard: .title2.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    settingsPage(page)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(14)
            }
            .scrollIndicators(.visible)
            .scrollIndicatorsFlash(onAppear: true)
        case let .snippet(selection):
            if let snippet = snippet(for: selection) {
                SnippetDetail(
                    category: selection.category,
                    snippet: snippet,
                    registration: registrations[selection],
                    switchRunner: snippet.kind == .switch ? model?.switches.runner(for: selection) : nil,
                    edit: {
                        model?.switches.runners[selection]?.stop()
                        editor = .edit(category: selection.category, snippet: snippet)
                    },
                    delete: { deleteRequest = selection },
                    activate: activate
                )
            } else {
                selectPrompt
            }
        case nil:
            selectPrompt
        }
    }

    @ViewBuilder private func settingsPage(_ page: SettingsPage) -> some View {
        switch page {
        case .display:
            DisplaySettingsPage(manageSnippets: {
                pane = ManagerPane.destination(.snippets, from: pane, in: store.document)
            })
        case .macros:
            MacrosSettingsPage(document: store.document, registrations: registrations,
                               open: { pane = .snippet($0) },
                               clear: { selection in
                                   do { try store.setShortcut(category: selection.category, name: selection.name, shortcut: nil) }
                                   catch { errorMessage = error.localizedDescription }
                               })
        case .agents:
            AgentsSettingsPage(cliPath: cliPath, cliPresent: cliPresent, link: cliLinkPreview == nil ? model?.cliLink : nil,
                               preview: cliLinkPreview, previewOnPath: cliPathPreview)
        case .about:
            AboutSettingsPage(dataFile: dataFile)
        }
    }

    private var selectPrompt: some View {
        ThemedEmptyState(L("Select a Snippet"), message: L("Click a snippet to copy, paste or run it; select Edit to change it."),
                         systemImage: "doc.on.clipboard")
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func toggleSettings() {
        if showingSettings {
            pane = ManagerPane.destination(.snippets, from: rememberedSnippet, in: store.document)
        } else {
            rememberedSnippet = pane
            pane = .settings(.display)
        }
    }

    private func activate(_ snippet: SnippetDocument.Snippet) {
        // Selecting a switch shows its controls; only its toggle runs the command.
        guard snippet.kind == .text else { return }
        if let onAction { onAction(snippet); return }
        guard let model else { return }
        Task { @MainActor in
            switch await model.actions.perform(snippet, from: .window) {
            case .copied: actionMessage = L("Copied %@.", String(describing: snippet.name))
            case .pasted: actionMessage = L("Pasted %@.", String(describing: snippet.name))
            case .started: actionMessage = L("Started %@.", String(describing: snippet.name))
            case .cancelled: actionMessage = nil
            case .failed: actionMessage = L("Action refused.")
            }
        }
    }

    private func snippet(for selection: Selection) -> SnippetDocument.Snippet? {
        store.document.categories.first(where: { $0.name == selection.category })?
            .snippets.first(where: { $0.name == selection.name })
    }
}

/// The manager's sidebar: snippets grouped by category, then the settings
/// pages pinned at the bottom. Kit list rows in both themes (Retro: accent wash and bar;
/// Standard: a source-list selection in the app's colour). Up/Down move the
/// selection while the list has keyboard focus.
private struct SnippetSidebar: View {
    let document: SnippetDocument
    @Binding var pane: ManagerPane?
    let showingSettings: Bool
    let switches: SwitchController?
    let activate: (Selection) -> Void
    @Environment(\.visualTheme) private var theme

    var body: some View {
        let retro = theme.isRetro
        VStack(spacing: 0) {
            if !showingSettings {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 1) {
                            ForEach(document.categories) { category in
                                Text(category.name)
                                    .themedText(.heading, standard: .subheadline.weight(.semibold))
                                    .foregroundStyle(retro ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
                                    .lineLimit(1)
                                    .padding(.horizontal, 10)
                                    .padding(.top, 12)
                                    .padding(.bottom, 4)
                                    .accessibilityAddTraits(.isHeader)
                                ForEach(category.snippets, id: \.name) { snippet in
                                    let selection = ManagerPane.snippet(Selection(category: category.name, name: snippet.name))
                                    if snippet.kind == .switch {
                                        HStack(spacing: 4) {
                                            Button { pane = selection } label: {
                                                ThemedListRow(snippet.name, isSelected: pane == selection)
                                            }
                                            .buttonStyle(.plain)
                                            SnippetSwitchToggle(snippet: snippet,
                                                runner: switches?.runner(for: Selection(category: category.name, name: snippet.name)), showsLabel: false)
                                                .labelsHidden()
                                                .controlSize(.mini)
                                        }
                                        .id(selection)
                                    } else {
                                        row(snippet.name, pane: selection).id(selection)
                                    }
                                }
                            }
                        }
                        .padding(8)
                    }
                    .onChange(of: pane) { _, newPane in
                        if let newPane { proxy.scrollTo(newPane) }
                    }
            }
            .overlay {
                if document.categories.isEmpty {
                    ThemedEmptyState(L("No Snippets"), message: L("Choose Add Snippet (⌘N) to create one."),
                                     systemImage: "doc.on.clipboard")
                }
            }
            } else {
                VStack(spacing: 1) {
                    ForEach(SettingsPage.allCases) { page in
                        settingsRow(page)
                    }
            }
            .padding(8)
            Spacer(minLength: 0)
            }
        }
        .background {
            if retro {
                Rectangle().fill(CRTPalette.panel)
            } else {
                SidebarMaterial()
            }
        }
        .focusable()
        .focusEffectDisabled()
        .onKeyPress(.downArrow) { pane = ManagerPane.step(from: pane, by: 1, in: document); return .handled }
        .onKeyPress(.upArrow) { pane = ManagerPane.step(from: pane, by: -1, in: document); return .handled }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(showingSettings ? L("Settings") : L("Snippets"))
    }

    private func row(_ title: String, pane rowPane: ManagerPane) -> some View {
        Button {
            pane = rowPane
            if case let .snippet(selection) = rowPane { activate(selection) }
        } label: {
            ThemedListRow(title, isSelected: pane == rowPane)
        }
        .buttonStyle(.plain)
    }

    /// A settings page row with its symbol, like Visualizer's Settings sidebar.
    private func settingsRow(_ page: SettingsPage) -> some View {
        let selected = pane == .settings(page)
        return Button { pane = .settings(page) } label: {
            ThemedListRow(page.title, isSelected: selected) {
                Image(systemName: page.icon)
                    .font(.callout)
                    .foregroundStyle(iconStyle(selected: selected))
                    .frame(width: 18)
            } trailing: {
                EmptyView()
            }
        }
        .buttonStyle(.plain)
        .help(page.detail)
        .accessibilityLabel(page.title)
        .accessibilityHint(page.detail)
    }

    @Environment(\.ticToolsAccentChoice) private var accentChoice
    @Environment(\.colorScheme) private var colorScheme

    /// The symbol keeps the row's text colour on a Standard selection.
    private func iconStyle(selected: Bool) -> AnyShapeStyle {
        guard selected, !theme.isRetro else { return AnyShapeStyle(.secondary) }
        if accentChoice == .system { return AnyShapeStyle(Color.white) }
        let fill = SnippetTheme.brand.standardAccent(dark: colorScheme == .dark)
        let onFill: Color = TicToolsBrand.contrast(fill, RetroTitlePixels.floor) > TicToolsBrand.contrast(fill, .white) ? .black : .white
        return AnyShapeStyle(onFill)
    }
}

/// A switch always uses the same supervised runner in the Dashboard, panel
/// and menu. Preview-only surfaces show an inert Off control.
struct SnippetSwitchToggle: View {
    let snippet: SnippetDocument.Snippet
    let runner: SwitchRunner?
    var showsLabel = true

    var body: some View {
        Toggle(isOn: Binding(get: { runner?.isOn ?? false },
                             set: { runner?.set($0, command: snippet.body) })) {
            // The CRT style draws configuration.label directly; labelsHidden
            // only hides native labels. Supply an empty label for sidebar toggles.
            if showsLabel { Text(snippet.name) }
        }
            .toggleStyle(.themedSwitch)
            .disabled(runner == nil)
            .help(snippet.body)
            .accessibilityLabel(snippet.name)
            .accessibilityValue(runner?.detail ?? L("Off"))
    }
}

/// Standard only: the native sidebar material behind the snippet list.
private struct SidebarMaterial: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

struct SnippetDetail: View {
    let category: String
    let snippet: SnippetDocument.Snippet
    var registration: MacroRegistration?
    var switchRunner: SwitchRunner?
    let edit: () -> Void
    let delete: () -> Void
    var activate: (SnippetDocument.Snippet) -> Void = { _ in }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 5) {
                        Text(snippet.name)
                            .font(.title2.weight(.semibold))
                        Text(category)
                            .themedText(.caption, standard: .body)
                    }
                    HStack {
                        Button(L("Edit"), action: edit)
                            .buttonStyle(SnippetButtonStyle())
                        Button(L("Delete"), role: .destructive, action: delete)
                            .buttonStyle(SnippetButtonStyle())
                    }
                }
                if snippet.kind == .text {
                    HStack {
                        Button(L("Copy")) { activate(.init(name: snippet.name, body: snippet.body, action: .copy)) }
                            .buttonStyle(SnippetButtonStyle())
                        Button(L("Paste")) { activate(.init(name: snippet.name, body: snippet.body, action: .paste)) }
                            .buttonStyle(SnippetButtonStyle())
                        if case .execute = snippet.action {
                            Button(L("Execute")) { activate(snippet) }.buttonStyle(SnippetButtonStyle())
                        }
                    }
                } else {
                    SnippetSwitchToggle(snippet: snippet, runner: switchRunner)
                    Text(switchRunner?.detail ?? L("Off")).themedText(.caption)
                    Text(L("Runs as your account using /bin/zsh -c. Only use trusted foreground commands; output is discarded. All switches start off."))
                        .themedText(.caption).fixedSize(horizontal: false, vertical: true)
                }
                if let shortcut = snippet.shortcut {
                    let label = SnippetShortcutLabel.text(shortcut)
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L("Macro"))
                            .themedText(.label, standard: .body)
                        ShortcutKeycap(label: label)
                        Text(SnippetActionName.title(snippet.action))
                            .themedText(.caption, standard: .callout)
                        if let registration, registration != .active {
                            MacroStatusNote(registration: registration, shortcut: shortcut, label: label)
                        }
                    }
                }

                VStack {
                    Text(snippet.body)
                        .font(.system(.body, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .topLeading)
                        .padding(14)
                }
                .themedCard(padding: 0)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct SnippetEditorState: Identifiable {
    enum Mode {
        case add
        case edit(originalCategory: String, originalName: String)
    }

    let id = UUID()
    let mode: Mode
    let title: String
    let category: String
    let name: String
    let body: String
    let action: SnippetDocument.Action
    var shortcut: SnippetShortcut? = nil
    var kind: SnippetDocument.Kind = .text

    static func add(defaultCategory: String) -> SnippetEditorState {
        .init(mode: .add, title: L("Add Snippet"), category: defaultCategory, name: "", body: "", action: .copy)
    }

    static func edit(category: String, snippet: SnippetDocument.Snippet) -> SnippetEditorState {
        .init(
            mode: .edit(originalCategory: category, originalName: snippet.name),
            title: L("Edit Snippet"),
            category: category,
            name: snippet.name,
            body: snippet.body,
            action: snippet.action,
            shortcut: snippet.shortcut, kind: snippet.kind
        )
    }

    /// Whether the snippet being edited no longer matches what the editor
    /// opened with (it was changed or removed by another process since).
    func changedElsewhere(in document: SnippetDocument) -> Bool {
        guard let original else { return false }
        guard let current = document.snippet(category: original.category, name: original.name) else { return true }
        return current.body != body || current.action != action || current.shortcut != shortcut || current.kind != kind
    }

    /// The snippet being edited (nil while adding), so its own shortcut is no clash.
    var original: (category: String, name: String)? {
        if case let .edit(category, name) = mode { return (category, name) }
        return nil
    }
}

/// What the editor says under the shortcut recorder. Pure, so it is tested.
enum ShortcutRecorderNote: Equatable {
    case none
    /// Recording: what to press.
    case listening
    /// The keys just pressed cannot be a macro (kept listening).
    case refused(SnippetShortcutProblem)
    /// Another snippet already has it: saving is refused until it is changed.
    case duplicate(shortcut: String, category: String, name: String)
    /// macOS itself uses it (System Settings › Keyboard Shortcuts); it may never fire.
    case takenByMacOS(String)

    var isWarning: Bool {
        switch self {
        case .none, .listening: false
        case .refused, .duplicate, .takenByMacOS: true
        }
    }

    var blocksSave: Bool {
        if case .duplicate = self { return true }
        return false
    }

    var text: String? {
        switch self {
        case .none: nil
        case .listening: L("Press the keys to use, with ⌘, ⌥ or ⌃. Esc cancels.")
        case let .refused(problem): problem.message
        case let .duplicate(shortcut, category, name): L("%@ is already the shortcut of “%@” in %@. Clear it there first, or pick another.", String(describing: shortcut), String(describing: name), String(describing: category))
        case let .takenByMacOS(shortcut): L("%@ is also a macOS shortcut (System Settings › Keyboard › Keyboard Shortcuts), so it may never reach Snippet Bar.", String(describing: shortcut))
        }
    }

    static func resolve(recording: Bool, problem: SnippetShortcutProblem?, shortcut: SnippetShortcut?,
                        document: SnippetDocument, editing original: (category: String, name: String)?,
                        label: (SnippetShortcut) -> String, takenByMacOS: (SnippetShortcut) -> Bool) -> Self {
        if recording { return problem.map { .refused($0) } ?? .listening }
        guard let shortcut else { return .none }
        if let owner = document.owner(of: shortcut, excluding: original) {
            return .duplicate(shortcut: label(shortcut), category: owner.category, name: owner.name)
        }
        if takenByMacOS(shortcut) { return .takenByMacOS(label(shortcut)) }
        return .none
    }
}

struct SnippetEditorSheet: View {
    let state: SnippetEditorState
    let document: SnippetDocument
    let pauseMacros: (Bool) -> Void
    let save: (String, String, String, SnippetDocument.Action, SnippetShortcut?, SnippetDocument.Kind) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var category: String
    @State private var name: String
    @State private var snippetBody: String
    @State private var kind: SnippetDocument.Kind
    @State private var actionName: String
    @State private var executable: String
    @State private var arguments: String
    @State private var shortcut: SnippetShortcut?
    @State private var recording: Bool
    @State private var recordProblem: SnippetShortcutProblem?
    @State private var monitor: Any?

    init(state: SnippetEditorState, document: SnippetDocument = .init(categories: []), recording: Bool = false,
         pauseMacros: @escaping (Bool) -> Void = { _ in },
         save: @escaping (String, String, String, SnippetDocument.Action, SnippetShortcut?, SnippetDocument.Kind) -> Void) {
        self.state = state
        self.document = document
        self.pauseMacros = pauseMacros
        self.save = save
        _kind = State(initialValue: state.kind)
        _category = State(initialValue: state.category)
        _name = State(initialValue: state.name)
        _snippetBody = State(initialValue: state.body)
        _shortcut = State(initialValue: state.shortcut)
        _recording = State(initialValue: recording)
        switch state.action {
        case .copy: _actionName = State(initialValue: "Copy"); _executable = State(initialValue: ""); _arguments = State(initialValue: "[]")
        case .paste: _actionName = State(initialValue: "Paste"); _executable = State(initialValue: ""); _arguments = State(initialValue: "[]")
        case let .execute(executable, arguments): _actionName = State(initialValue: "Execute"); _executable = State(initialValue: executable); _arguments = State(initialValue: SnippetArgumentEditor.encode(arguments))
        }
    }

    private var selectedAction: SnippetDocument.Action? {
        if kind == .switch { return .copy }
        switch actionName {
        case "Paste": return .paste
        case "Execute":
            guard let values = try? SnippetArgumentEditor.decode(arguments) else { return nil }
            return .execute(executable: executable, arguments: values)
        default: return .copy
        }
    }

    private var shortcutNote: ShortcutRecorderNote {
        ShortcutRecorderNote.resolve(recording: recording, problem: recordProblem, shortcut: shortcut, document: document,
                                     editing: state.original, label: SnippetShortcutLabel.text,
                                     takenByMacOS: SystemShortcuts.isTakenByMacOS)
    }

    private var switchProblem: String? {
        guard kind == .switch else { return nil }
        do {
            let existing = state.original.flatMap { document.snippet(category: $0.category, name: $0.name) }
            try document.validateSwitch(kind: kind, body: snippetBody, replacing: existing)
            return nil
        } catch { return error.localizedDescription }
    }

    private var canChooseSwitch: Bool { document.switchCount < 3 || state.kind == .switch }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(state.title)
                .themedText(.heading, standard: .title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 10) {
                EditorRow(L("Category")) { TextField(L("Category"), text: $category).textFieldStyle(.themed) }
                EditorRow(L("Name")) { TextField(L("Name"), text: $name).textFieldStyle(.themed) }
                EditorRow(L("Kind")) {
                    ThemedMenuPicker(L("Kind"), selection: $kind, choices: [
                        .init(SnippetDocument.Kind.text, L("Copy/Paste")),
                        .init(SnippetDocument.Kind.switch, L("Switch"), isEnabled: canChooseSwitch),
                    ], labelsHidden: false)
                }
                if !canChooseSwitch {
                    Text(L("Up to 3 switches. Delete a switch to add another.")).themedText(.caption)
                }
                if kind == .text {
                    EditorRow(L("Row action")) {
                        ThemedMenuPicker(L("Row action"), selection: $actionName, options: [
                            ("Copy", L("Copy (safe default)")),
                            ("Paste", L("Paste into focused app")),
                            ("Execute", L("Execute (confirm every time)")),
                        ])
                        Spacer(minLength: 0)
                    }
                    .zIndex(1)
                    EditorRow(L("Shortcut")) { shortcutRecorder }
                    if let text = shortcutNote.text {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            if shortcutNote.isWarning { StatusIndicator(.warning) }
                            Text(text)
                                .themedText(.caption, standard: .callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.leading, 172)
                        .accessibilityElement(children: .combine)
                    }
                }
                if kind == .text && actionName == "Execute" {
                    EditorRow(L("Absolute executable")) {
                        TextField(L("Absolute executable"), text: $executable).textFieldStyle(.themed)
                    }
                    Text(L("Arguments are a JSON array of strings, e.g. [\"--flag\", \"two words\"]. Use [] for no arguments."))
                        .themedText(.caption, standard: .callout)
                        .fixedSize(horizontal: false, vertical: true)
                    SnippetTextEditor(text: $arguments, monospaced: true)
                        .frame(minHeight: 64)
                        .accessibilityLabel(L("Arguments as JSON array"))
                }
                Text(kind == .switch ? L("Command") : L("Snippet body")).themedText(.label)
                if kind == .switch {
                    Text(L("Runs as your account using /bin/zsh -c. Only use trusted foreground commands; output is discarded. All switches start off."))
                        .themedText(.caption).fixedSize(horizontal: false, vertical: true)
                }
                if let switchProblem {
                    Text(switchProblem).themedText(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                SnippetTextEditor(text: $snippetBody, monospaced: true)
                    .frame(minHeight: 180)
                    .accessibilityLabel(kind == .switch ? L("Command") : L("Snippet body"))
            }
            .themedCard(padding: 14)

            HStack {
                Spacer()
                Button(L("Cancel"), role: .cancel) { stopRecording(); dismiss() }
                    .buttonStyle(SnippetButtonStyle())
                    .keyboardShortcut(.cancelAction)
                    .disabled(recording)
                Button(L("Save")) {
                    if let selectedAction { save(category, name, snippetBody, selectedAction, kind == .switch ? nil : shortcut, kind) }
                }
                    .buttonStyle(SnippetButtonStyle(prominent: true))
                    .keyboardShortcut(.defaultAction)
                    .disabled(
                        category.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ||
                        snippetBody.isEmpty || selectedAction == nil || recording || (kind == .text && shortcutNote.blocksSave) || switchProblem != nil
                    )
            }
        }
        .padding(24)
        .frame(width: 540)
        .onDisappear { stopRecording() }
        // Leaving the app or the sheet ends recording, so macros never stay paused.
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { _ in stopRecording() }
    }

    /// Click Record, press the keys; Esc cancels. Equal-width so the row never
    /// shifts; the clear button keeps its slot when hidden.
    private var shortcutRecorder: some View {
        HStack(spacing: 6) {
            Button {
                if recording { stopRecording() } else { startRecording() }
            } label: {
                Text(recording ? L("Press keys…") : (shortcut.map(SnippetShortcutLabel.text) ?? L("Record Shortcut")))
                    .frame(minWidth: 120)
            }
            .buttonStyle(SnippetButtonStyle(prominent: recording))
            .accessibilityLabel(recording ? L("Recording shortcut") : L("Shortcut"))
            .accessibilityValue(shortcut.map(SnippetShortcutLabel.text) ?? L("None"))
            .accessibilityHint(L("Click, then press the keys to use. Escape cancels."))
            Button {
                shortcut = nil
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(SnippetButtonStyle())
            .help(L("Clear the shortcut"))
            .accessibilityLabel(L("Clear the shortcut"))
            .opacity(shortcut == nil || recording ? 0 : 1)
            .disabled(shortcut == nil || recording)
            Spacer(minLength: 0)
        }
    }

    private func startRecording() {
        recordProblem = nil
        recording = true
        // Assigned shortcuts go quiet, so pressing one records it instead of running it.
        pauseMacros(true)
        // A local monitor: only this window's key presses, no permission needed.
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == UInt16(53) { // Esc
                stopRecording()
                return nil
            }
            let modifiers = SnippetShortcut.modifiers(from: event.modifierFlags)
            guard let candidate = SnippetShortcut(keyCode: event.keyCode, modifiers: modifiers) else {
                recordProblem = .needsModifier
                return nil
            }
            if let problem = candidate.problem {
                recordProblem = problem // keep listening for a usable one
                return nil
            }
            shortcut = candidate
            stopRecording()
            return nil
        }
    }

    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if recording { pauseMacros(false) }
        recording = false
        recordProblem = nil
    }
}

/// One labelled editor row: the label on the left, the control filling the
/// rest (the grouped-form layout, drawn from kit tokens in both themes).
private struct EditorRow<Control: View>: View {
    let title: String
    @ViewBuilder var control: () -> Control

    init(_ title: String, @ViewBuilder control: @escaping () -> Control) {
        self.title = title
        self.control = control
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Text(title)
                .themedText(.label, standard: .body)
                .frame(width: 160, alignment: .leading)
                .accessibilityHidden(true)
            control()
        }
    }
}
