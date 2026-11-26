// swift-tools-version: 6.0
import PackageDescription

#if os(Linux)
import Foundation

// Linux builds only the `snippet-bar` command line (docs/CLI.md, "Linux"):
// no app, window, menu bar or theme kit. The files named here are the core
// shared with macOS (snippet document, repository, shortcuts, switch records,
// CLI) and the tests that cover it; every other Swift file in those folders is
// macOS-only. Linux/ and CSnippetBarLinux hold what only Linux needs
// (clipboard tools, the switch supervisor, the entry point).
let sharedSources: Set = [
    "CLILink.swift", "PasteRequest.swift", "SnippetCLI.swift", "SnippetCLIApp.swift", "SnippetDocument.swift",
    "SnippetPersistenceQueue.swift", "SnippetRepository.swift", "SnippetShortcut.swift", "SnippetStore.swift", "SwitchRequest.swift", "SwitchResume.swift",
]
let sharedTests: Set = [
    "CLILinkTests.swift", "CLIParityTests.swift", "SnippetCLITests.swift", "SnippetDocumentTests.swift",
    "SnippetRepositoryTests.swift", "SnippetShortcutTests.swift", "SnippetStoreTests.swift",
    // Throwaway preferences suites (#24): Foundation only, so the helper and
    // its tests run on Linux too (XDG config folder there).
    "ThrowawayDefaults.swift", "ThrowawayDefaultsTests.swift",
]

/// The Swift files in `folder` that are not shared.
func macOSOnly(_ folder: String, keeping shared: Set<String>) -> [String] {
    let path = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent(folder).path
    let names = (try? FileManager.default.contentsOfDirectory(atPath: path)) ?? []
    return names.filter { $0.hasSuffix(".swift") && !shared.contains($0) }.sorted()
}

let package = Package(
    name: "SnippetBar",
    products: [
        .executable(name: "snippet-bar", targets: ["SnippetBar"]),
    ],
    targets: [
        .target(name: "CSnippetBarLinux"),
        .executableTarget(
            name: "SnippetBar",
            dependencies: ["CSnippetBarLinux"],
            exclude: ["Resources"] + macOSOnly("Sources/SnippetBar", keeping: sharedSources)
        ),
        .testTarget(
            name: "SnippetBarTests",
            dependencies: ["SnippetBar"],
            exclude: macOSOnly("Tests/SnippetBarTests", keeping: sharedTests)
        ),
    ]
)
#else
let package = Package(
    name: "SnippetBar",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "SnippetBar", targets: ["SnippetBar"]),
        // The bundled command-line tool (Contents/Helpers/snippet-bar, docs/CLI.md).
        .executable(name: "snippet-bar", targets: ["SnippetBarCLI"]),
    ],
    targets: [
        // Vendored copy of the tic-tools theme kit (tic-tools suite,
        // docs/THEME-KIT.md). Never edit in place; check with the suite's
        // scripts/check_theme_kit_drift.py.
        .target(
            name: "TicToolsTheme",
            resources: [
                .copy("Resources/PressStart2P-Regular.ttf"),
                .copy("Resources/PressStart2P-OFL.txt"),
                .process("Resources/en.lproj"),
                .process("Resources/fr.lproj"),
            ]
        ),
        // Linux/ folders (and Sources/CSnippetBarLinux) are the Linux command line only.
        .executableTarget(name: "SnippetBar", dependencies: ["TicToolsTheme"],
                          exclude: ["Resources/snippets.json", "Linux"],
                          resources: [.process("Resources/en.lproj"), .process("Resources/fr.lproj")]),
        .executableTarget(name: "SnippetBarCLI"),
        .testTarget(
            name: "SnippetBarTests",
            dependencies: ["SnippetBar", "TicToolsTheme"],
            exclude: ["Linux"]
        ),
    ]
)
#endif
