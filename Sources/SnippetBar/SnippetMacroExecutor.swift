import AppKit
import ApplicationServices
import Carbon
import Foundation

/// App-owned macro effects. Production seams use AppKit/AX/Process; tests inject inert seams.
@MainActor
struct SnippetMacroExecutor {
    typealias PasteboardWrite = (String) -> Void
    typealias AccessibilityTrust = () -> Bool
    typealias FrontmostBundleIdentifier = () -> String?
    typealias PasteEventPost = @MainActor () throws -> Void
    typealias ProcessLaunch = @MainActor (String, [String]) throws -> Void

    typealias TemporaryPaste = @MainActor (String, PasteEventPost) async throws -> Void

    let temporaryPaste: TemporaryPaste
    let writeToPasteboard: PasteboardWrite
    let isAccessibilityTrusted: AccessibilityTrust
    let isSecureInput: () -> Bool
    let frontmostBundleIdentifier: FrontmostBundleIdentifier
    let postPasteEvent: PasteEventPost
    let launchProcess: ProcessLaunch
    let snippetBarBundleIdentifier: String
    let ticToolsBundleIdentifier: String

    init(
        writeToPasteboard: @escaping PasteboardWrite = { PasteboardWriter.write($0, to: .general) },
        temporaryPaste: @escaping TemporaryPaste = { body, post in try await PasteboardWriter.paste(body, to: .general, post: post) },
        // Also saved for `snippet-bar doctor` (#21).
        isAccessibilityTrusted: @escaping AccessibilityTrust = { AppDiagnostics.recordAccessibility() },
        isSecureInput: @escaping () -> Bool = { IsSecureEventInputEnabled() },
        frontmostBundleIdentifier: @escaping FrontmostBundleIdentifier = { NSWorkspace.shared.frontmostApplication?.bundleIdentifier },
        postPasteEvent: @escaping PasteEventPost = SnippetMacroExecutor.postCommandV,
        launchProcess: @escaping ProcessLaunch = SnippetMacroExecutor.runProcess,
        snippetBarBundleIdentifier: String = Bundle.main.bundleIdentifier ?? "com.driptothebone.snippetbar",
        ticToolsBundleIdentifier: String = "com.driptothebone.tictools"
    ) {
        self.temporaryPaste = temporaryPaste
        self.writeToPasteboard = writeToPasteboard
        self.isAccessibilityTrusted = isAccessibilityTrusted
        self.isSecureInput = isSecureInput
        self.frontmostBundleIdentifier = frontmostBundleIdentifier
        self.postPasteEvent = postPasteEvent
        self.launchProcess = launchProcess
        self.snippetBarBundleIdentifier = snippetBarBundleIdentifier
        self.ticToolsBundleIdentifier = ticToolsBundleIdentifier
    }

    func copy(_ body: String) {
        writeToPasteboard(body)
    }

    func paste(_ body: String, targetBundleIdentifier: String) async throws {
        guard isAccessibilityTrusted() else { throw SnippetMacroError.accessibilityRequired }
        guard !isSecureInput() else { throw SnippetMacroError.secureInput }
        guard !targetBundleIdentifier.isEmpty,
              targetBundleIdentifier != snippetBarBundleIdentifier,
              targetBundleIdentifier != ticToolsBundleIdentifier,
              frontmostBundleIdentifier() == targetBundleIdentifier else {
            throw SnippetMacroError.noFocusedTarget
        }
        try await temporaryPaste(body) {
            // Clipboard providers may take time to materialize their data.
            guard isAccessibilityTrusted(), frontmostBundleIdentifier() == targetBundleIdentifier else {
                throw SnippetMacroError.noFocusedTarget
            }
            guard !isSecureInput() else { throw SnippetMacroError.secureInput }
            try postPasteEvent()
        }
    }

    func execute(executable: String, arguments: [String]) throws {
        guard Self.isSafe(executable: executable, arguments: arguments) else {
            throw SnippetMacroError.invalidExecutable
        }
        try launchProcess(executable, arguments)
    }

    nonisolated static func isSafe(executable: String, arguments: [String]) -> Bool {
        SnippetDocument.Action.isSafeCommand(executable: executable, arguments: arguments)
    }

    private static func postCommandV() {
        let source = CGEventSource(stateID: .hidSystemState)
        let down = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: true)
        let up = CGEvent(keyboardEventSource: source, virtualKey: 9, keyDown: false)
        down?.flags = .maskCommand
        up?.flags = .maskCommand
        down?.post(tap: .cghidEventTap)
        up?.post(tap: .cghidEventTap)
    }

    private static func runProcess(executable: String, arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        // Commands are launch-only. Never inherit the bridge's request/response
        // descriptors or send potentially sensitive command diagnostics to logs.
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run() // Structured argv; an explicitly selected interpreter still runs code.
    }
}

extension SnippetMacroExecutor {
    static func test(
        write: @escaping PasteboardWrite = { _ in },
        trusted: @escaping AccessibilityTrust = { true },
        frontmost: @escaping FrontmostBundleIdentifier = { "com.example.target" },
        post: @escaping PasteEventPost = {},
        launch: @escaping ProcessLaunch = { _, _ in }
    ) -> Self {
        .init(writeToPasteboard: write, temporaryPaste: { body, event in write(body); try event() }, isAccessibilityTrusted: trusted, isSecureInput: { false }, frontmostBundleIdentifier: frontmost, postPasteEvent: post, launchProcess: launch)
    }
}
