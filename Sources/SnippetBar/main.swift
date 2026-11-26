import AppKit
import SwiftUI
import TicToolsTheme

@MainActor
final class SnippetAppDelegate: NSObject, NSApplicationDelegate {
    private var defaultsObserver: NSObjectProtocol?
    private var settingsObserver: NSObjectProtocol?
    private var activeObserver: NSObjectProtocol?
    private var appliedPresence: InterfacePresence?
    /// Another copy is running: this one exits once that copy has been
    /// shown, which can be after didFinishLaunching. It must not resume switches.
    private var handingOff = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        // One running copy: a second launch shows the first and quits (#5).
        handingOff = TicToolsSingleInstance.handOffIfAlreadyRunning()
        // Before the first frame, so a Dock-on app gets its icon without a menu-bar-only flash.
        applyPresence()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        defaultsObserver = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil,
                                                                  queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.applyPresence() }
        }
        // `snippet-bar settings set` saved from another process (#21).
        settingsObserver = DistributedNotificationCenter.default().addObserver(forName: SettingsChangeNotice.name, object: nil,
                                                                               queue: .main) { _ in
            MainActor.assumeIsolated { SettingsChangeNotice.reapply() }
        }
        activeObserver = NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil,
                                                                queue: .main) { _ in _ = AppDiagnostics.recordAccessibility() }
        AppDiagnostics.recordAccessibility()
        if !handingOff {
            // Switches left on at the last quit, crash or update come back (#11).
            AppModel.shared.resumeSwitches()
            // The command line is on by default (#21): link it if the path is free.
            if case let .failed(reason) = AppModel.shared.cliLink.ensureAtLaunch() {
                NSLog("Snippet Bar: could not link the snippet-bar command (%@). Settings › Agents can retry.", reason)
            }
        }
        if InterfacePresence.resolve().opensDashboardAtLaunch(launchedAsLoginItem: Self.launchedAsLoginItem) {
            AppModel.shared.openManager()
        }
    }

    /// Finder, Spotlight, `open` or a Dock click on the running app.
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        switch InterfacePresence.resolve().reopenAction(windowVisible: AppModel.shared.managerVisible) {
        case .front: AppModel.shared.frontManager()
        case .openDashboard: AppModel.shared.openManager()
        }
        return true
    }

    func applicationWillTerminate(_ notification: Notification) {
        PasteboardWriter.restorePendingPastes()
        // Stops the commands but keeps them saved as on: quitting is not the
        // user turning a switch off, so the next launch resumes them (#11).
        AppModel.shared.switches.stopAllForQuit()
        if !AppModel.shared.flushPendingWrites(timeout: 5) {
            NSLog("Snippet Bar: pending snippet writes did not finish within the termination deadline.")
        }
    }

    /// Dock on: a regular app. Dock off: menu-bar only. Runs whenever a
    /// preference changes; acts only when the Dock choice did.
    private func applyPresence() {
        let presence = InterfacePresence.resolve()
        guard presence.activationPolicy != appliedPresence?.activationPolicy else { return }
        let first = appliedPresence == nil
        appliedPresence = presence
        guard NSApp.activationPolicy() != presence.activationPolicy else { return }
        NSApp.setActivationPolicy(presence.activationPolicy)
        // Switching while Settings is open: keep it in front (leaving the
        // Dock deactivates the app, which would drop the window behind).
        if !first { AppModel.shared.frontManager() }
    }

    private static var launchedAsLoginItem: Bool {
        guard let event = NSAppleEventManager.shared().currentAppleEvent,
              event.eventID == kAEOpenApplication else { return false }
        return event.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

struct SnippetBarApplication: App {
    @NSApplicationDelegateAdaptor(SnippetAppDelegate.self) private var delegate
    @State private var model = AppModel.shared
    @AppStorage(VisualTheme.defaultsKey) private var theme: VisualTheme = .defaultTheme
    @AppStorage(InterfacePresence.dockDefaultsKey) private var showInDock = InterfacePresence.dockDefault
    @AppStorage(InterfacePresence.menuBarDefaultsKey) private var showInMenuBar = InterfacePresence.menuBarDefault

    init() {
        // Macros (global shortcuts) and the snippets.json watcher, once per process.
        AppModel.shared.start()
    }

    var body: some Scene {
        // Two menu-bar items, at most one shown: Standard keeps the native
        // menu; Retro gets the CRT panel. Each label follows the icon style.
        // "Show in menu bar" off hides both without quitting.
        MenuBarExtra(isInserted: inserted(when: !theme.isRetro)) {
            SnippetMenu(model: model)
        } label: { MenuBarIconLabel() }
            .menuBarExtraStyle(.menu)
        MenuBarExtra(isInserted: inserted(when: theme.isRetro)) {
            SnippetMenuPanel(model: model)
        } label: { MenuBarIconLabel() }
            .menuBarExtraStyle(.window)
        // Manage Snippets is a window Snippet Bar creates itself
        // (SnippetManagerWindowController), not a Settings scene.
    }

    /// The theme and "Show in menu bar" decide; removing the item from the
    /// menu bar by hand changes nothing stored.
    private func inserted(when themeShows: Bool) -> Binding<Bool> {
        let shown = themeShows && InterfacePresence(showInDock: showInDock, showInMenuBar: showInMenuBar).showInMenuBar
        return Binding(get: { shown }, set: { _ in })
    }
}

struct SnippetMenu: View {
    let model: AppModel
    @State private var executionRequest: SnippetDocument.Snippet?
    @State private var actionMessage: String?

    var body: some View {
        Group {
            if let store = model.store {
                // An empty category (the CLI can add one) gets no separator of its own.
                let categories = store.document.categories.map { category in
                    SnippetDocument.Category(name: category.name, snippets: category.snippets.filter { $0.kind == .text })
                }.filter { !$0.snippets.isEmpty }
                ForEach(Array(categories.enumerated()), id: \.element.name) { index, category in
                    ForEach(category.snippets) { snippet in actionButton(snippet) }
                    if index < categories.count - 1 { Divider() }
                }
            } else {
                Text(L("Unable to load snippets"))
                if let message = model.loadError { Text(message) }
            }
            Divider()
            if let store = model.store {
                ForEach(store.document.categories) { category in
                    ForEach(category.snippets.filter { $0.kind == .switch }) { snippet in
                        let runner = model.switches.runner(for: Selection(category: category.name, name: snippet.name))
                        Toggle(isOn: Binding(get: { runner.isOn }, set: { runner.set($0, command: snippet.body) })) {
                            Text(snippet.name + "\n" + runner.detail)
                        }
                        .help(snippet.body)
                    }
                }
                if store.document.switchCount > 0 { Divider() }
            }
            Button { model.openManager() } label: { Label(L("Dashboard"), systemImage: "slider.horizontal.3") }
            Button { model.openSettings() } label: { Label(L("Settings…"), systemImage: "gearshape") }
                .keyboardShortcut(",")
            Divider()
            Button(L("Quit Snippet Bar")) { NSApplication.shared.terminate(nil) }.keyboardShortcut("q")
        }
        .alert("Snippet Bar", isPresented: Binding(get: { actionMessage != nil }, set: { if !$0 { actionMessage = nil } })) { Button(L("OK")) { actionMessage = nil } } message: { Text(actionMessage ?? "") }
        .confirmationDialog(L("Execute this command?"), isPresented: Binding(get: { executionRequest != nil }, set: { if !$0 { executionRequest = nil } }), presenting: executionRequest) { snippet in
            Button(L("Execute"), role: .destructive) { execute(snippet); executionRequest = nil }
            Button(L("Cancel"), role: .cancel) { executionRequest = nil }
        } message: { snippet in
            if case let .execute(executable, arguments) = snippet.action { Text(L("Executable: %@\nArguments: %@\n\nRuns with your account's permissions. Shells and interpreters can execute code. Only run trusted commands.", String(describing: String(reflecting: executable)), String(describing: String(reflecting: arguments)))) }
        }
    }

    private func actionButton(_ snippet: SnippetDocument.Snippet) -> some View {
        Button(snippet.name) {
            switch snippet.action {
            case .copy: model.copy(snippet); actionMessage = L("Copied %@.", String(describing: snippet.name))
            case .paste:
                Task { @MainActor in
                    do {
                        guard let target = NSWorkspace.shared.frontmostApplication?.bundleIdentifier else { throw SnippetMacroError.noFocusedTarget }
                        try await SnippetMacroExecutor().paste(snippet.body, targetBundleIdentifier: target)
                        actionMessage = L("Pasted into the focused app.")
                    } catch { actionMessage = error.localizedDescription }
                }
            case .execute: executionRequest = snippet
            }
        }
    }

    private func execute(_ snippet: SnippetDocument.Snippet) {
        guard case let .execute(executable, arguments) = snippet.action else { return }
        do { try SnippetMacroExecutor().execute(executable: executable, arguments: arguments); actionMessage = L("Started: %@ %@", String(describing: executable), String(describing: arguments.joined(separator: " "))) }
        catch { actionMessage = error.localizedDescription }
    }
}

struct LoadFailureView: View {
    let message: String
    var body: some View {
        ThemedEmptyState(L("Unable to Load Snippets"), message: message + L(" Your existing file was not changed."),
                         systemImage: "exclamationmark.triangle")
            .frame(minWidth: 480, minHeight: 300).padding()
    }
}

enum SnippetCLICommand {
    /// `SnippetBar --cli …`, reached through the bundled `snippet-bar` launcher.
    /// Commands stay headless; `open` explicitly requests the window, and
    /// `switch` and `paste` ask the running app (they never start one).
    @MainActor static func run(_ arguments: [String]) -> Never {
        let output: SnippetCLI.Output
        let storage = LazyCLIStorage {
            let root = try SnippetDataLocation.directory(environment: ProcessInfo.processInfo.environment, fileManager: .default)
            guard let defaults = Bundle.main.url(forResource: "snippets", withExtension: "json") else { throw AppModelError.missingDefaults }
            let repository = SnippetRepository(userURL: root.appending(path: "snippets.json"), defaultsURL: defaults)
            return RepositoryCLIStorage(repository: repository)
        }
        var cli = SnippetCLI(storage: storage)
        cli.version = SnippetCLI.bundleVersion
        // Everything else the app does (#21): settings, the ~/.local/bin link,
        // switches through the running app, and what doctor reports.
        let root = try? SnippetDataLocation.directory(environment: cli.environment, fileManager: .default)
        cli.dataFilePath = root?.appending(path: "snippets.json").path
        cli.settingsStore = UserDefaults.standard
        cli.settingsChanged = { SettingsChangeNotice.post() }
        cli.link = CLILink.forThisApp(environment: cli.environment)
        cli.appSwitches = root.map { AppSwitchClient(directory: $0) }
        cli.appPaste = root.map { AppPasteClient(directory: $0) }
        cli.quitApp = { AppDiagnostics.quitRunningApp() }
        cli.appRunning = { AppDiagnostics.appIsRunning() }
        cli.accessibility = { AppDiagnostics.recordedAccessibility() }
        output = cli.run(arguments)
        FileHandle.standardOutput.write(Data(output.stdout.utf8))
        FileHandle.standardError.write(Data(output.stderr.utf8))
        exit(output.commandStatus ?? output.exit.rawValue)
    }
}

switch CommandLine.arguments.dropFirst().first {
case "--switch-runner":
    guard CommandLine.arguments.count == 3 else { exit(126) }
    SwitchSupervisor.run(command: CommandLine.arguments[2])
case "--dashboard-bridge": await SnippetBridgeCommand.run()
case "--cli": SnippetCLICommand.run(Array(CommandLine.arguments.dropFirst(2)))
default: SnippetBarApplication.main()
}
