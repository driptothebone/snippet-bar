import AppKit
import SwiftUI
import TicToolsTheme

/// The settings pages pinned under the snippet list, like Visualizer's
/// Settings sidebar: Display, Macros, Agents and About. The version stays at
/// the bottom-left of the window, as before.
enum SettingsPage: String, CaseIterable, Identifiable, Hashable {
    case display, macros, agents, about

    var id: String { rawValue }

    var title: String {
        switch self {
        case .display: L("Appearance")
        case .macros: L("Macros")
        case .agents: L("Agents")
        case .about: L("About")
        }
    }

    var icon: String {
        switch self {
        case .display: "rectangle.3.group"
        case .macros: "keyboard"
        case .agents: "terminal"
        case .about: "info.circle"
        }
    }

    var detail: String {
        switch self {
        case .display: L("Theme, accent colour, Dock and menu bar, CRT sweep")
        case .macros: L("Global shortcuts assigned to snippets")
        case .agents: L("The snippet-bar command for scripts and agents")
        case .about: L("What Snippet Bar is and where it keeps your snippets")
        }
    }
}

/// Where the bundled command-line tool lives, and the line to give an agent.
enum SnippetCLILocation {
    static func path(bundle: Bundle = .main) -> String {
        CLILink.helperPath(bundleURL: bundle.bundleURL)
    }

    static func exists(at path: String) -> Bool { FileManager.default.isExecutableFile(atPath: path) }

    /// One line a person can paste to their agent.
    static func agentInstruction(path: String) -> String {
        let quoted = SnippetShellQuote.quote(path)
        return L("Snippet Bar has a command-line tool at %@. Run %@ --help to see its commands: it does everything the app does with my snippets, categories, macros, switches and settings. Add --json for machine-readable output. Commands that run something need --yes: ask me first.", String(describing: quoted), String(describing: quoted))
    }
}

enum SnippetShellQuote {
    /// Single-quotes a path for a POSIX shell when it needs quoting.
    static func quote(_ text: String) -> String {
        let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-+:@%")
        if !text.isEmpty, text.unicodeScalars.allSatisfy(safe.contains) { return text }
        return "'" + text.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}

// MARK: - Pages

struct DisplaySettingsPage: View {
    /// Opens the Dashboard; nil hides the row.
    var manageSnippets: (() -> Void)?
    @AppStorage(VisualTheme.defaultsKey) private var theme: VisualTheme = .defaultTheme
    @AppStorage(MenuBarIconStyle.colouredDefaultsKey) private var coloured = MenuBarIconStyle.colouredDefault
    @AppStorage(InterfacePresence.dockDefaultsKey) private var showInDock = InterfacePresence.dockDefault
    @AppStorage(InterfacePresence.menuBarDefaultsKey) private var showInMenuBar = InterfacePresence.menuBarDefault

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let manageSnippets {
                SnippetSettingsGroup(title: L("Snippets")) {
                    HStack(alignment: .center, spacing: 10) {
                        SnippetSettingsRowLabel(title: L("Dashboard"),
                                                detail: L("Copy, paste, add, edit and delete snippets and assign shortcuts."))
                        Spacer(minLength: 8)
                        Button(L("Dashboard"), action: manageSnippets)
                            .buttonStyle(SnippetButtonStyle())
                            .fixedSize()
                            .help(L("Show your snippets"))
                    }
                    .padding(.vertical, 8)
                }
            }
            // The kit's Appearance group (Theme, Accent colour, CRT refresh
            // sweep), then the independent Dock and menu-bar switches, then the app's menu-bar row as its last row, as in
            // Visualizer (DisplaySettingsView) and Voice Hub (SettingsSection):
            // Visualizer's switch-row layout with one plain detail line; Voice
            // Hub's rule, enabled only in Retro, where the colour exists.
            // Suite order: kit rows, Colour menu-bar icon,
            // Show in Dock, Show in menu bar — same as Visualizer and Services Hub.
            AppearanceSettingsSection {
                SnippetSettingsSwitchRow(
                    title: MenuBarColourRow.title,
                    detail: MenuBarColourRow.detail,
                    isOn: Binding(get: { MenuBarColourRow.showsOn(stored: coloured, theme: theme) }, set: { coloured = $0 }),
                    enabled: MenuBarColourRow.isEnabled(theme: theme)
                )
                Divider()
                SnippetSettingsSwitchRow(
                    title: InterfacePresence.dockTitle,
                    isOn: Binding(get: { presence.showInDock }, set: { store(presence.settingDock($0)) })
                )
                Divider()
                SnippetSettingsSwitchRow(
                    title: InterfacePresence.menuBarTitle,
                    isOn: Binding(get: { presence.showInMenuBar }, set: { store(presence.settingMenuBar($0)) })
                )
                Text(InterfacePresence.detail)
                    .themedText(.caption)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.bottom, 8)
            }
            .background(theme.isRetro ? CRTPalette.floor : Color.clear)
        }
    }

    /// What the two independent switches show, including both off.
    private var presence: InterfacePresence {
        InterfacePresence(showInDock: showInDock, showInMenuBar: showInMenuBar)
    }

    private func store(_ next: InterfacePresence) {
        showInDock = next.showInDock
        showInMenuBar = next.showInMenuBar
    }
}

/// Display › "Colour menu-bar icon", the same rules as Voice Hub's row (the
/// colour exists only in Retro there too): it acts, and can be turned off, in
/// Retro; it is disabled in Standard, which always shows the </> template. Like
/// Visualizer's and Voice Hub's rows it shows the stored choice.
enum MenuBarColourRow {
    static var title: String { L("Colour menu-bar icon") }
    static var detail: String { L("On: the green pixel clipboard. Off: a one-colour clipboard that matches the menu bar. Retro CRT only; Standard always shows </>.") }
    static func isEnabled(theme: VisualTheme) -> Bool { theme.isRetro }
    static func showsOn(stored: Bool, theme: VisualTheme) -> Bool { stored }
}

struct MacrosSettingsPage: View {
    let document: SnippetDocument
    let registrations: [Selection: MacroRegistration]
    let open: (Selection) -> Void
    let clear: (Selection) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SnippetSettingsGroup(title: L("Assigned shortcuts")) {
                let assignments = document.shortcutAssignments
                if assignments.isEmpty {
                    Text(L("No macros yet. Select a snippet, choose Edit and record a shortcut. It then runs that snippet's action from any app."))
                        .themedText(.caption, standard: .callout)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.vertical, 8)
                }
                ForEach(Array(assignments.enumerated()), id: \.offset) { index, assignment in
                    if index > 0 { Divider() }
                    let selection = Selection(category: assignment.category, name: assignment.snippet.name)
                    MacroRow(selection: selection, snippet: assignment.snippet, shortcut: assignment.shortcut,
                             registration: registrations[selection], open: { open(selection) }, clear: { clear(selection) })
                }
            }
            Text(L("Shortcuts work in any app while Snippet Bar is running. Copy needs no permission; Paste needs Accessibility; Execute still asks every time. Agents can set them too: see Agents."))
                .themedText(.caption, standard: .callout)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 2)
        }
    }
}

private struct MacroRow: View {
    let selection: Selection
    let snippet: SnippetDocument.Snippet
    let shortcut: SnippetShortcut
    let registration: MacroRegistration?
    let open: () -> Void
    let clear: () -> Void
    @Environment(\.visualTheme) private var theme

    var body: some View {
        let label = SnippetShortcutLabel.text(shortcut)
        HStack(alignment: .center, spacing: 12) {
            ShortcutKeycap(label: label)
                .frame(minWidth: 72, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                Text(snippet.name)
                    .themedText(.label)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(selection.category) · \(SnippetActionName.title(snippet.action))")
                    .themedText(.caption)
                    .lineLimit(1)
                if let registration, registration != .active {
                    MacroStatusNote(registration: registration, shortcut: shortcut, label: label)
                }
            }
            Spacer(minLength: 8)
            Button(L("Edit"), action: open)
                .buttonStyle(SnippetButtonStyle())
                .help(L("Show “%@”", String(describing: snippet.name)))
            Button(action: clear) { Image(systemName: "xmark") }
                .buttonStyle(SnippetButtonStyle())
                .help(L("Clear this shortcut"))
                .accessibilityLabel(L("Clear the shortcut of %@", String(describing: snippet.name)))
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
    }
}

/// A shortcut's registration problem (or pause), in the warning tone.
struct MacroStatusNote: View {
    let registration: MacroRegistration
    let shortcut: SnippetShortcut
    let label: String
    @Environment(\.visualTheme) private var theme

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            if registration.isProblem { StatusIndicator(.warning) }
            Text(registration.note(for: shortcut, label: label))
                .font(.caption)
                .foregroundStyle(registration.isProblem ? AnyShapeStyle(StatusTone.warning.color(in: theme))
                                 : AnyShapeStyle(theme.isRetro ? CRTPalette.muted : Color.secondary))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A shortcut drawn as a key cap: the square CRT key in Retro, a rounded
/// hairline cap in Standard.
struct ShortcutKeycap: View {
    let label: String
    @Environment(\.visualTheme) private var theme
    @Environment(\.ticToolsBrand) private var brand

    var body: some View {
        let retro = theme.isRetro
        Text(label)
            .font(.system(.callout, design: .monospaced).weight(.semibold))
            .foregroundStyle(retro ? AnyShapeStyle(brand.accentColor) : AnyShapeStyle(.primary))
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: retro ? 0 : 5).fill(retro ? AnyShapeStyle(CRTPalette.panel) : AnyShapeStyle(Color.primary.opacity(0.06))))
            .overlay(RoundedRectangle(cornerRadius: retro ? 0 : 5)
                .strokeBorder(retro ? CRTPalette.controlLine : Color.primary.opacity(0.18), lineWidth: 1))
            .accessibilityLabel(L("Shortcut %@", String(describing: label)))
    }
}

/// What Settings › Agents shows about the ~/.local/bin link (#21).
struct CLILinkSnapshot: Equatable {
    var linkPath: String
    var state: CLILink.State
    var removedByUser: Bool

    init(linkPath: String, state: CLILink.State, removedByUser: Bool) {
        self.linkPath = linkPath
        self.state = state
        self.removedByUser = removedByUser
    }

    init(_ link: CLILink) {
        self.init(linkPath: link.linkPath, state: link.state(), removedByUser: link.removedByUser)
    }
}

struct AgentsSettingsPage: View {
    let cliPath: String
    let cliPresent: Bool
    /// The running copy's link; nil in renders, which show `preview`.
    var link: CLILink?
    var preview: CLILinkSnapshot?
    /// Renders: the PATH answer instead of asking the login shell.
    var previewOnPath: Bool??
    @State private var copied: String?
    @State private var snapshot: CLILinkSnapshot?
    @State private var linkError: String?
    /// nil while checking; .some(nil) when the shell could not tell.
    @State private var onPath: Bool??

    var body: some View {
        let instruction = SnippetCLILocation.agentInstruction(path: cliPath)
        VStack(alignment: .leading, spacing: 14) {
            SnippetSettingsGroup(title: L("Command-line tool")) {
                VStack(alignment: .leading, spacing: 8) {
                    SnippetSettingsRowLabel(
                        title: "snippet-bar",
                        detail: L("Does what the app does: snippets, categories, macros, switches, settings and this link. It edits snippets.json under the same lock the app uses, and Snippet Bar picks the change up by itself. Running a command needs --yes.")
                    )
                    HStack(alignment: .center, spacing: 10) {
                        Text(cliPath)
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        copyButton(L("Copy path"), value: cliPath)
                    }
                    if !cliPresent {
                        HStack(alignment: .firstTextBaseline, spacing: 5) {
                            StatusIndicator(.warning)
                            Text(L("Not found in this copy of Snippet Bar. It ships inside Snippet Bar.app; run the app from its bundle."))
                                .themedText(.caption)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                .padding(.vertical, 8)
                if let current = snapshot ?? preview {
                    Divider()
                    linkRow(current)
                }
            }
            SnippetSettingsGroup(title: L("Tell your agent")) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(instruction)
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack {
                        Spacer()
                        copyButton(L("Copy instruction"), value: instruction, prominent: true)
                    }
                }
                .padding(.vertical, 8)
            }
            Text(L("Snippet Bar links it as ~/.local/bin/snippet-bar by itself, so a terminal can run just snippet-bar. snippet-bar doctor checks the setup. Full reference: docs/CLI.md."))
                .themedText(.caption, standard: .callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 2)
        }
        .task {
            refresh()
            guard let link, previewOnPath == nil else { return }
            let path = await LoginShellPath.probe()
            onPath = .some(path.map { CLILink.isOnPath(link.binDirectory, path: $0) })
        }
    }

    private func refresh() {
        if let link { snapshot = CLILinkSnapshot(link) }
    }

    /// The link, its state, Remove or Reinstall, and the PATH check.
    private func linkRow(_ current: CLILinkSnapshot) -> some View {
        let shown = AboutSettingsPage.abbreviated(current.linkPath)
        let text: String
        var tone = StatusTone.good
        switch current.state {
        case .installed:
            text = L("Linked: %@ points to this copy.", String(describing: shown))
        case .missing where current.removedByUser:
            text = L("Removed: %@ stays removed until you reinstall it.", String(describing: shown))
            tone = .off
        case .missing:
            text = L("Not linked yet: %@ is free.", String(describing: shown))
            tone = .warning
        case let .otherCopy(target):
            text = L("%@ points to another copy of Snippet Bar: %@", String(describing: shown), String(describing: target))
            tone = .warning
        case .foreignLink, .foreignFile:
            text = L("%@ is not Snippet Bar's, so it is left alone. Move it away to use this one.", String(describing: shown))
            tone = .warning
        }
        return VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 10) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("In your terminal")).themedText(.label)
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        StatusIndicator(tone)
                        Text(text)
                            .themedText(.caption)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    pathLine
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                switch current.state {
                case .installed:
                    Button(L("Remove")) { change { try $0.remove() } }
                        .buttonStyle(SnippetButtonStyle())
                        .fixedSize()
                case .missing, .otherCopy:
                    Button(L("Reinstall")) { change { try $0.install() } }
                        .buttonStyle(SnippetButtonStyle(prominent: true))
                        .fixedSize()
                        .disabled(link == nil || !cliPresent)
                case .foreignLink, .foreignFile:
                    EmptyView()
                }
            }
            if let linkError {
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    StatusIndicator(.problem)
                    Text(linkError).themedText(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(.vertical, 8)
    }

    /// The render's answer, else the probe's.
    private var pathAnswer: Bool?? { previewOnPath != nil ? previewOnPath : onPath }

    @ViewBuilder private var pathLine: some View {
        switch pathAnswer {
        case .none:
            Text(L("Checking your terminal's PATH…")).themedText(.caption)
        case .some(.none):
            Text(L("Could not check your terminal's PATH. snippet-bar cli status tells from a terminal."))
                .themedText(.caption)
                .fixedSize(horizontal: false, vertical: true)
        case .some(.some(true)):
            Text(L("~/.local/bin is on your terminal's PATH.")).themedText(.caption)
        case .some(.some(false)):
            Text(L("~/.local/bin is not on your terminal's PATH. Add it with: %@", String(describing: Self.pathCommand)))
                .themedText(.caption)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    static let pathCommand = #"echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zprofile"#

    private func change(_ action: (CLILink) throws -> CLILink.State) {
        guard let link else { return }
        do {
            _ = try action(link)
            linkError = nil
        } catch let failure as CLILink.Failure {
            linkError = failure.message
        } catch {
            linkError = error.localizedDescription
        }
        refresh()
    }

    private func copyButton(_ title: String, value: String, prominent: Bool = false) -> some View {
        Button {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(value, forType: .string)
            copied = title
            Task {
                try? await Task.sleep(for: .seconds(1.5))
                if copied == title { copied = nil }
            }
        } label: {
            Text(copied == title ? L("Copied") : title)
        }
        .buttonStyle(SnippetButtonStyle(prominent: prominent))
        .fixedSize()
        .accessibilityLabel(title)
    }
}

struct AboutSettingsPage: View {
    let dataFile: URL?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            SnippetSettingsGroup(title: "Snippet Bar") {
                VStack(alignment: .leading, spacing: 8) {
                    Text(L("Keeps text snippets one click away in the menu bar: copy one, paste it into the app you are using, or run a command after confirming. Give any snippet a global shortcut to use it as a macro. Part of tic-tools."))
                        .themedText(.label, standard: .body)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.vertical, 8)
            }
            SnippetSettingsGroup(title: L("Your snippets")) {
                VStack(alignment: .leading, spacing: 8) {
                    SnippetSettingsRowLabel(title: L("Snippets file"),
                                            detail: L("Local only. Quit Snippet Bar before copying it as a backup or editing it by hand."))
                    HStack(alignment: .center, spacing: 10) {
                        Text(dataFile.map { Self.abbreviated($0.path) } ?? L("Unavailable"))
                            .font(.system(.callout, design: .monospaced))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        if let dataFile {
                            Button(L("Show in Finder")) { NSWorkspace.shared.activateFileViewerSelecting([dataFile]) }
                                .buttonStyle(SnippetButtonStyle())
                                .fixedSize()
                        }
                    }
                }
                .padding(.vertical, 8)
            }
            SnippetSettingsGroup(title: L("Credits")) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L("MIT License © 2026 driptothebone."))
                    Text(L("Retro headings use Press Start 2P (SIL Open Font License 1.1)."))
                }
                .themedText(.caption, standard: .callout)
                .padding(.vertical, 8)
            }
        }
    }

    static func abbreviated(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return path.hasPrefix(home + "/") ? "~" + path.dropFirst(home.count) : path
    }
}

enum SnippetActionName {
    static func title(_ action: SnippetDocument.Action) -> String {
        switch action {
        case .copy: L("Copy")
        case .paste: L("Paste")
        case .execute: L("Execute")
        }
    }
}

// MARK: - Grouped rows (the kit's settings look, drawn in app code)

/// A grouped box of rows under a header, the same as the kit's Appearance
/// group: Retro the square raised panel, Standard a soft rounded surface.
struct SnippetSettingsGroup<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    @Environment(\.visualTheme) private var theme

    var body: some View {
        let retro = theme.isRetro
        let shape = RoundedRectangle(cornerRadius: retro ? 0 : 8, style: .continuous)
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .themedText(.heading, standard: .subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 2)
                .padding(.top, 2)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 0) { content() }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(shape.fill(retro ? CRTPalette.panel : Color.primary.opacity(0.04)))
                .overlay(shape.strokeBorder(retro ? CRTPalette.line : Color.primary.opacity(0.08), lineWidth: 1))
        }
    }
}

struct SnippetSettingsRowLabel: View {
    let title: String
    let detail: String?
    @Environment(\.isEnabled) private var isEnabled

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .themedText(.label)
                .foregroundStyle(isEnabled ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
            if let detail, !detail.isEmpty {
                Text(detail)
                    .themedText(.caption)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// The kit's switch row: the whole row is the button; the switch is decoration.
struct SnippetSettingsSwitchRow: View {
    let title: String
    var detail: String?
    let isOn: Binding<Bool>
    var enabled = true

    var body: some View {
        Button {
            isOn.wrappedValue.toggle()
        } label: {
            HStack(alignment: .center, spacing: 10) {
                SnippetSettingsRowLabel(title: title, detail: detail)
                Spacer(minLength: 8)
                Toggle(isOn: .constant(isOn.wrappedValue)) { EmptyView() }
                    .toggleStyle(.themedSwitch)
                    .controlSize(.mini)
                    .labelsHidden()
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!enabled)
        .accessibilityLabel(title)
        .accessibilityHint(detail ?? "")
        .accessibilityValue(isOn.wrappedValue ? L("On") : L("Off"))
    }
}
