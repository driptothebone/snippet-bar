import AppKit
import ApplicationServices
import Foundation

// macOS glue for #21: the command's pasteboard and process effects, the
// link this copy makes, what the app records for `snippet-bar doctor`, the
// notice a `settings set` sends the running app, and the login-shell PATH
// probe Settings › Agents shows. The logic itself is in the shared files
// (CLILink.swift, SnippetCLIApp.swift, SwitchRequest.swift).

/// Pasteboard and process effects of `snippet-bar copy` and `run` on macOS.
struct MacCommands {
    /// The command runs on the main thread (SnippetCLICommand).
    var writeClipboard: (String) throws -> Void = { text in try MainActor.assumeIsolated { try writePasteboard(text) } }
    /// Runs an Execute snippet and returns its exit status (128 + N after signal N).
    var execute: (_ executable: String, _ arguments: [String], _ quiet: Bool) throws -> Int32 = SnippetCLI.runProcess

    /// Like the app's Copy (PasteboardWriter.write), and says when it failed.
    @MainActor static func writePasteboard(_ text: String) throws {
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(text, forType: .string) else {
            throw CLIError.failed("Could not write to the clipboard.")
        }
    }
}

extension CLILink {
    /// The link for this copy: `$HOME/.local/bin/snippet-bar` → this
    /// bundle's helper, with the removal remembered in the app's defaults.
    static func forThisApp(environment: [String: String] = ProcessInfo.processInfo.environment,
                           bundleURL: URL = Bundle.main.bundleURL) -> CLILink {
        CLILink(home: home(environment: environment), helperPath: helperPath(bundleURL: bundleURL),
                memory: DefaultsCLILinkMemory())
    }
}

extension AppDiagnostics {
    /// AXIsProcessTrusted(), saved for `snippet-bar doctor` (the command runs
    /// as part of the terminal that started it, so it cannot ask for the app).
    @discardableResult
    static func recordAccessibility(defaults: UserDefaults = .standard) -> Bool {
        let trusted = AXIsProcessTrusted()
        if defaults.object(forKey: accessibilityKey) as? Bool != trusted { defaults.set(trusted, forKey: accessibilityKey) }
        return trusted
    }

    /// What the app last recorded; nil before it ever ran.
    static func recordedAccessibility(defaults: UserDefaults = .standard) -> Bool? {
        defaults.object(forKey: accessibilityKey) as? Bool
    }

    /// `snippet-bar quit` (#21): asks the running copy of this very bundle to
    /// quit, as the menu's Quit does (it saves, stops its switches and keeps
    /// them saved as on), and waits briefly for it to end. A development
    /// executable outside an app bundle finds nothing to quit.
    static func quitRunningApp(bundleURL: URL = Bundle.main.bundleURL, bundleIdentifier: String? = Bundle.main.bundleIdentifier,
                               wait: TimeInterval = 5) -> SnippetCLI.AppQuitOutcome {
        guard let bundleIdentifier, bundleURL.pathExtension == "app" else { return .notRunning }
        let me = ProcessInfo.processInfo.processIdentifier
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier).filter {
            $0.processIdentifier != me && !$0.isTerminated && $0.bundleURL?.standardizedFileURL == bundleURL.standardizedFileURL
        }
        guard !running.isEmpty else { return .notRunning }
        for app in running { _ = app.terminate() }
        let ids = running.map(\.processIdentifier)
        let deadline = Date().addingTimeInterval(wait)
        while Date() < deadline {
            if ids.allSatisfy({ kill($0, 0) != 0 && errno == ESRCH }) { return .quit }
            usleep(50_000)
        }
        return .stillRunning
    }

    /// Another process of this bundle (the app) is running.
    static func appIsRunning(bundleIdentifier: String? = Bundle.main.bundleIdentifier) -> Bool? {
        guard let bundleIdentifier else { return nil }
        let me = ProcessInfo.processInfo.processIdentifier
        return NSRunningApplication.runningApplications(withBundleIdentifier: bundleIdentifier)
            .contains { $0.processIdentifier != me && !$0.isTerminated }
    }
}

/// `snippet-bar settings set|reset` writes the app's defaults from another
/// process. A running app does not get UserDefaults.didChangeNotification
/// for that, so the command posts this notice and the app reapplies its
/// settings. It carries nothing: any poster can only make the app reread
/// its own defaults.
enum SettingsChangeNotice {
    static let name = Notification.Name("com.driptothebone.snippetbar.settingsChanged")

    static func post(defaults: UserDefaults = .standard) {
        defaults.synchronize()
        DistributedNotificationCenter.default().postNotificationName(name, object: nil, userInfo: nil,
                                                                     deliverImmediately: true)
    }

    /// The app: write each setting back in-process, so @AppStorage views and
    /// the Dock/menu-bar observer see the value the command saved.
    static func reapply(defaults: UserDefaults = .standard) {
        defaults.synchronize()
        for setting in CLISetting.all {
            if let value = defaults.object(forKey: setting.defaultsKey) {
                defaults.set(value, forKey: setting.defaultsKey)
            } else {
                defaults.removeObject(forKey: setting.defaultsKey)
            }
        }
    }
}

/// Whether the user's terminal would find `~/.local/bin`: the app's own PATH
/// (from launchd) says nothing about that, so ask the user's login shell
/// once, interactively so it reads the same startup files a terminal does.
/// It prints a marker before PATH, so whatever those files print is ignored.
enum LoginShellPath {
    static func probe(timeout: TimeInterval = 3) async -> String? {
        await Task.detached(priority: .utility) { run(timeout: timeout) }.value
    }

    private static func run(timeout: TimeInterval) -> String? {
        let shell = ProcessInfo.processInfo.environment["SHELL"].flatMap { $0.hasPrefix("/") ? $0 : nil } ?? "/bin/zsh"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: shell)
        process.arguments = ["-l", "-i", "-c", "printf '\\n%s%s\\n' '\(CLILink.pathMarker)' \"$PATH\""]
        let output = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        // Collect output as it comes: a background job the startup files
        // leave holding the pipe must not keep this waiting for EOF.
        let collected = ProbeOutput()
        output.fileHandleForReading.readabilityHandler = { collected.append($0.availableData) }
        let done = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in done.signal() }
        do { try process.run() } catch {
            output.fileHandleForReading.readabilityHandler = nil
            return nil
        }
        let finished = done.wait(timeout: .now() + timeout) == .success
        if finished {
            usleep(100_000) // let the handler drain what the shell wrote before exiting
        } else {
            process.terminate()
        }
        output.fileHandleForReading.readabilityHandler = nil
        return finished ? CLILink.parseProbe(collected.text) : nil
    }

    private final class ProbeOutput: @unchecked Sendable {
        private let lock = NSLock()
        private var data = Data()
        func append(_ more: Data) {
            lock.lock()
            data.append(more)
            lock.unlock()
        }
        var text: String {
            lock.lock()
            defer { lock.unlock() }
            return String(decoding: data, as: UTF8.self)
        }
    }
}
