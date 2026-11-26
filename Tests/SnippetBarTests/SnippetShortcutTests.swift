#if canImport(Carbon)
import Carbon
#endif
import XCTest
@testable import SnippetBar

final class SnippetShortcutTests: XCTestCase {
    private func shortcut(_ text: String) throws -> SnippetShortcut { try SnippetShortcut(parsing: text) }

    func testParsesStoredTypedAndSymbolFormsToOneCanonicalForm() throws {
        for text in ["ctrl+opt+k", "Control+Option+K", "opt+ctrl+k", "⌃⌥K", " ctrl + alt + k "] {
            XCTAssertEqual(try shortcut(text).canonical, "ctrl+opt+k", text)
        }
        XCTAssertEqual(try shortcut("cmd+shift+f5").canonical, "shift+cmd+f5")
        XCTAssertEqual(try shortcut("f16").canonical, "f16")
        XCTAssertEqual(try shortcut("ctrl+opt+esc").canonical, "ctrl+opt+escape")
        XCTAssertEqual(try shortcut("ctrl+opt+←").canonical, "ctrl+opt+left")
        XCTAssertEqual(try shortcut("ctrl+opt+minus").canonical, "ctrl+opt+-")
    }

    func testDisplayUsesMacSymbolsInStandardOrder() throws {
        XCTAssertEqual(try shortcut("cmd+shift+opt+ctrl+k").display, "⌃⌥⇧⌘K")
        XCTAssertEqual(try shortcut("ctrl+opt+space").display, "⌃⌥Space")
        XCTAssertEqual(try shortcut("cmd+opt+f5").display, "⌥⌘F5")
    }

    func testRejectsUnknownKeysModifiersAndRepeats() {
        XCTAssertThrowsError(try shortcut("ctrl+opt+banana")) { XCTAssertEqual($0 as? SnippetShortcutError, .unknownKey("banana")) }
        XCTAssertThrowsError(try shortcut("hyper+k")) { XCTAssertEqual($0 as? SnippetShortcutError, .unknownModifier("hyper")) }
        XCTAssertThrowsError(try shortcut("ctrl+ctrl+k")) { XCTAssertEqual($0 as? SnippetShortcutError, .repeatedModifier("ctrl")) }
        XCTAssertThrowsError(try shortcut("ctrl+")) { XCTAssertEqual($0 as? SnippetShortcutError, .missingKey) }
        XCTAssertThrowsError(try shortcut(""))
    }

    func testPlainTypingKeysAndStandardShortcutsCannotBeMacros() throws {
        XCTAssertEqual(try shortcut("k").problem, .needsModifier)
        XCTAssertEqual(try shortcut("shift+k").problem, .needsModifier)
        XCTAssertEqual(try shortcut("space").problem, .needsModifier)
        XCTAssertNil(try shortcut("f5").problem, "function keys may stand alone")
        XCTAssertNil(try shortcut("shift+f5").problem)
        for reserved in ["cmd+c", "cmd+v", "cmd+q", "cmd+w", "cmd+tab", "cmd+space", "cmd+shift+z"] {
            XCTAssertEqual(try shortcut(reserved).problem, .systemShortcut, reserved)
        }
        XCTAssertNil(try shortcut("ctrl+opt+c").problem)
        XCTAssertNil(try shortcut("cmd+opt+c").problem)
        XCTAssertNil(try shortcut("cmd+k").problem)
    }

    func testCarbonKeyCodesAndModifierMask() throws {
        let value = try shortcut("ctrl+opt+shift+cmd+k")
        XCTAssertEqual(value.keyCode, UInt32(kVK_ANSI_K))
        XCTAssertEqual(value.modifiers.carbonMask, UInt32(controlKey | optionKey | shiftKey | cmdKey))
        XCTAssertEqual(try shortcut("f20").keyCode, UInt32(kVK_F20))
        XCTAssertEqual(SnippetShortcut(keyCode: UInt16(kVK_ANSI_1), modifiers: [.control, .option])?.canonical, "ctrl+opt+1")
        XCTAssertNil(SnippetShortcut(keyCode: 0xFF, modifiers: [.command]), "unknown key codes are not recorded")
        // Every named key round-trips through its key code.
        for (name, code) in SnippetShortcut.keyCodes {
            XCTAssertEqual(SnippetShortcut(keyCode: UInt16(code), modifiers: [.command])?.key, name)
        }
    }

    /// Linux has no Carbon: Sources/SnippetBar/Linux/CarbonKeyCodes.swift
    /// copies the values. On macOS the names below are Carbon's, so every
    /// copied value must equal Carbon's, or the Linux CLI would judge clashes
    /// and reserved shortcuts differently. (On Linux they are the copies:
    /// that run checks the file is complete and parses.)
    func testLinuxKeyCodeTableMatchesCarbon() throws {
        let carbon: [String: Int] = [
            "kVK_ANSI_A": kVK_ANSI_A, "kVK_ANSI_S": kVK_ANSI_S, "kVK_ANSI_D": kVK_ANSI_D, "kVK_ANSI_F": kVK_ANSI_F,
            "kVK_ANSI_H": kVK_ANSI_H, "kVK_ANSI_G": kVK_ANSI_G, "kVK_ANSI_Z": kVK_ANSI_Z, "kVK_ANSI_X": kVK_ANSI_X,
            "kVK_ANSI_C": kVK_ANSI_C, "kVK_ANSI_V": kVK_ANSI_V, "kVK_ANSI_B": kVK_ANSI_B, "kVK_ANSI_Q": kVK_ANSI_Q,
            "kVK_ANSI_W": kVK_ANSI_W, "kVK_ANSI_E": kVK_ANSI_E, "kVK_ANSI_R": kVK_ANSI_R, "kVK_ANSI_Y": kVK_ANSI_Y,
            "kVK_ANSI_T": kVK_ANSI_T, "kVK_ANSI_1": kVK_ANSI_1, "kVK_ANSI_2": kVK_ANSI_2, "kVK_ANSI_3": kVK_ANSI_3,
            "kVK_ANSI_4": kVK_ANSI_4, "kVK_ANSI_6": kVK_ANSI_6, "kVK_ANSI_5": kVK_ANSI_5, "kVK_ANSI_Equal": kVK_ANSI_Equal,
            "kVK_ANSI_9": kVK_ANSI_9, "kVK_ANSI_7": kVK_ANSI_7, "kVK_ANSI_Minus": kVK_ANSI_Minus, "kVK_ANSI_8": kVK_ANSI_8,
            "kVK_ANSI_0": kVK_ANSI_0, "kVK_ANSI_RightBracket": kVK_ANSI_RightBracket, "kVK_ANSI_O": kVK_ANSI_O,
            "kVK_ANSI_U": kVK_ANSI_U, "kVK_ANSI_LeftBracket": kVK_ANSI_LeftBracket, "kVK_ANSI_I": kVK_ANSI_I,
            "kVK_ANSI_P": kVK_ANSI_P, "kVK_ANSI_L": kVK_ANSI_L, "kVK_ANSI_J": kVK_ANSI_J, "kVK_ANSI_Quote": kVK_ANSI_Quote,
            "kVK_ANSI_K": kVK_ANSI_K, "kVK_ANSI_Semicolon": kVK_ANSI_Semicolon, "kVK_ANSI_Backslash": kVK_ANSI_Backslash,
            "kVK_ANSI_Comma": kVK_ANSI_Comma, "kVK_ANSI_Slash": kVK_ANSI_Slash, "kVK_ANSI_N": kVK_ANSI_N,
            "kVK_ANSI_M": kVK_ANSI_M, "kVK_ANSI_Period": kVK_ANSI_Period, "kVK_ANSI_Grave": kVK_ANSI_Grave,
            "kVK_ANSI_Keypad0": kVK_ANSI_Keypad0, "kVK_ANSI_Keypad1": kVK_ANSI_Keypad1, "kVK_ANSI_Keypad2": kVK_ANSI_Keypad2,
            "kVK_ANSI_Keypad3": kVK_ANSI_Keypad3, "kVK_ANSI_Keypad4": kVK_ANSI_Keypad4, "kVK_ANSI_Keypad5": kVK_ANSI_Keypad5,
            "kVK_ANSI_Keypad6": kVK_ANSI_Keypad6, "kVK_ANSI_Keypad7": kVK_ANSI_Keypad7, "kVK_ANSI_Keypad8": kVK_ANSI_Keypad8,
            "kVK_ANSI_Keypad9": kVK_ANSI_Keypad9, "kVK_Return": kVK_Return, "kVK_Tab": kVK_Tab, "kVK_Space": kVK_Space,
            "kVK_Delete": kVK_Delete, "kVK_Escape": kVK_Escape, "kVK_F17": kVK_F17, "kVK_F18": kVK_F18,
            "kVK_F19": kVK_F19, "kVK_F20": kVK_F20, "kVK_F5": kVK_F5, "kVK_F6": kVK_F6, "kVK_F7": kVK_F7,
            "kVK_F3": kVK_F3, "kVK_F8": kVK_F8, "kVK_F9": kVK_F9, "kVK_F11": kVK_F11, "kVK_F13": kVK_F13,
            "kVK_F16": kVK_F16, "kVK_F14": kVK_F14, "kVK_F10": kVK_F10, "kVK_F12": kVK_F12, "kVK_F15": kVK_F15,
            "kVK_Home": kVK_Home, "kVK_PageUp": kVK_PageUp, "kVK_ForwardDelete": kVK_ForwardDelete, "kVK_F4": kVK_F4,
            "kVK_End": kVK_End, "kVK_F2": kVK_F2, "kVK_PageDown": kVK_PageDown, "kVK_F1": kVK_F1,
            "kVK_LeftArrow": kVK_LeftArrow, "kVK_RightArrow": kVK_RightArrow, "kVK_DownArrow": kVK_DownArrow,
            "kVK_UpArrow": kVK_UpArrow, "cmdKey": cmdKey, "shiftKey": shiftKey, "optionKey": optionKey,
            "controlKey": controlKey,
        ]
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Sources/SnippetBar/Linux/CarbonKeyCodes.swift")
        var linux: [String: Int] = [:]
        for line in try String(contentsOf: source, encoding: .utf8).split(separator: "\n") where line.hasPrefix("let ") {
            let parts = line.dropFirst(4).components(separatedBy: " = ")
            guard parts.count == 2 else { return XCTFail("unexpected line \(line)") }
            let value = parts[1]
            if value.hasPrefix("0x") {
                linux[parts[0]] = Int(value.dropFirst(2), radix: 16)
            } else if value.hasPrefix("1 << "), let shift = Int(value.dropFirst(5)) {
                linux[parts[0]] = 1 << shift
            } else {
                XCTFail("unexpected value \(value)")
            }
        }
        XCTAssertEqual(linux.count, 95, "every constant the file defines")
        XCTAssertEqual(linux, carbon)
    }
}

@MainActor
final class SnippetMacroDocumentTests: XCTestCase {
    private let k1 = try! SnippetShortcut(parsing: "ctrl+opt+1")
    private let k2 = try! SnippetShortcut(parsing: "ctrl+opt+2")

    func testShortcutsRoundTripForEveryActionAndPlainCopyStaysALegacyString() throws {
        let document = SnippetDocument(categories: [.init(name: "General", snippets: [
            .init(name: "plain", body: "no macro"),
            .init(name: "copy", body: "c", shortcut: k1),
            .init(name: "paste", body: "p", action: .paste, shortcut: k2),
            .init(name: "run", body: "r", action: .execute(executable: "/usr/bin/true", arguments: ["a b"]),
                  shortcut: try SnippetShortcut(parsing: "cmd+shift+f5")),
        ])])
        let data = try document.encode()
        let text = String(decoding: data, as: UTF8.self)
        XCTAssertTrue(text.contains(#""plain": "no macro""#), "a copy snippet without a shortcut keeps the 1.2 string form")
        XCTAssertTrue(text.contains(#"{"body": "c", "action": "copy", "shortcut": "ctrl+opt+1"}"#))
        XCTAssertTrue(text.contains(#""shortcut": "shift+cmd+f5""#))
        XCTAssertEqual(try SnippetDocument.decode(data), document)
    }

    func testFilesWithoutShortcutsLoadExactlyAsBefore() throws {
        let legacy = #"{"General": {"hello": "world", "p": {"body": "x", "action": "paste"}, "r": {"body": "y", "action": "execute", "executable": "/bin/echo", "arguments": []}}}"#
        let document = try SnippetDocument.decode(Data(legacy.utf8))
        XCTAssertTrue(document.categories[0].snippets.allSatisfy { $0.shortcut == nil })
        XCTAssertEqual(document.categories[0].snippets.map(\.action), [.copy, .paste, .execute(executable: "/bin/echo", arguments: [])])
        // Re-encoding a file without macros writes no shortcut field at all.
        XCTAssertFalse(String(decoding: try document.encode(), as: UTF8.self).contains("shortcut"))
    }

    func testRejectsInvalidShortcutsAndStillRejectsUnknownFields() {
        for invalid in [
            #"{"G": {"a": {"body": "x", "action": "copy", "shortcut": "ctrl+banana"}}}"#,
            #"{"G": {"a": {"body": "x", "action": "copy", "shortcut": 5}}}"#,
            #"{"G": {"a": {"body": "x", "action": "copy", "hotkey": "ctrl+opt+1"}}}"#,
            #"{"G": {"a": {"body": "x", "action": "paste", "shortcut": "ctrl+opt+1", "extra": "y"}}}"#,
        ] {
            XCTAssertThrowsError(try SnippetDocument.decode(Data(invalid.utf8)), invalid)
        }
    }

    func testOneShortcutPerSnippetAcrossTheWholeDocument() throws {
        var document = SnippetDocument(categories: [])
        try document.addSnippet(category: "A", name: "one", body: "1", shortcut: k1)
        XCTAssertThrowsError(try document.addSnippet(category: "B", name: "two", body: "2", shortcut: k1)) {
            XCTAssertEqual($0 as? SnippetMutationError, .duplicateShortcut("⌃⌥1", category: "A", name: "one"))
        }
        try document.addSnippet(category: "B", name: "two", body: "2")
        XCTAssertThrowsError(try document.setShortcut(category: "B", name: "two", shortcut: k1))
        XCTAssertThrowsError(try document.updateSnippet(category: "B", originalName: "two", newCategory: "B", newName: "two",
                                                        body: "2", shortcut: .replace(k1)))
        // Re-saving a snippet with its own shortcut is not a clash.
        try document.updateSnippet(category: "A", originalName: "one", newCategory: "A", newName: "one", body: "1!",
                                   shortcut: .replace(k1))
        XCTAssertThrowsError(try document.setShortcut(category: "B", name: "two", shortcut: try SnippetShortcut(parsing: "cmd+c"))) {
            XCTAssertEqual($0 as? SnippetMutationError, .unusableShortcut("⌘C", .systemShortcut))
        }
        XCTAssertThrowsError(try document.setShortcut(category: "B", name: "missing", shortcut: k2))
        try document.setShortcut(category: "B", name: "two", shortcut: k2)
        try document.setShortcut(category: "A", name: "one", shortcut: nil)
        XCTAssertEqual(document.shortcutAssignments.map { $0.snippet.name }, ["two"])
    }

    func testEditsKeepTheShortcutUnlessReplacedIncludingRenameAndMove() throws {
        var document = SnippetDocument(categories: [])
        try document.addSnippet(category: "A", name: "one", body: "1", shortcut: k1)
        // The dashboard bridge's update does not know about macros: it keeps them.
        try document.updateSnippet(category: "A", originalName: "one", newCategory: "B", newName: "renamed", body: "new", action: .paste)
        XCTAssertEqual(document.snippet(category: "B", name: "renamed")?.shortcut, k1)
        try document.updateSnippet(category: "B", originalName: "renamed", newCategory: "B", newName: "renamed", body: "new",
                                   shortcut: .replace(nil))
        XCTAssertNil(document.snippet(category: "B", name: "renamed")?.shortcut)
    }

    #if os(macOS) // the dashboard bridge is macOS-only
    func testBridgeUpdatePreservesAMacro() async throws {
        let document = SnippetDocument(categories: [.init(name: "General", snippets: [.init(name: "copy", body: "c", shortcut: k1)])])
        var service = SnippetBridgeService(document: document, executor: .test())
        let request = try SnippetBridgeRequest.decode(Data(#"{"schemaVersion":1,"product":"snippet-bar","action":"update","category":"General","name":"copy","newCategory":"General","newName":"copy","body":"changed"}"#.utf8))
        _ = try await service.handle(request)
        let updated = service.document
        XCTAssertEqual(updated.snippet(category: "General", name: "copy")?.shortcut, k1)
        XCTAssertEqual(updated.snippet(category: "General", name: "copy")?.body, "changed")
    }
    #endif

    func testCategoriesCanBeAddedRenamedAndRemovedSafely() throws {
        var document = SnippetDocument(categories: [.init(name: "A", snippets: [.init(name: "one", body: "1", shortcut: k1)])])
        try document.addCategory("Empty")
        XCTAssertThrowsError(try document.addCategory(" A ")) { XCTAssertEqual($0 as? SnippetMutationError, .duplicateCategory("A")) }
        XCTAssertThrowsError(try document.addCategory("  ")) { XCTAssertEqual($0 as? SnippetMutationError, .emptyCategory) }
        try document.renameCategory("A", to: "Renamed")
        XCTAssertEqual(document.snippet(category: "Renamed", name: "one")?.shortcut, k1, "a rename keeps snippets and macros")
        XCTAssertThrowsError(try document.renameCategory("Renamed", to: "Empty"))
        XCTAssertThrowsError(try document.renameCategory("Missing", to: "X")) { XCTAssertEqual($0 as? SnippetMutationError, .categoryNotFound("Missing")) }
        XCTAssertThrowsError(try document.deleteCategory("Renamed", includingSnippets: false)) {
            XCTAssertEqual($0 as? SnippetMutationError, .categoryNotEmpty("Renamed", count: 1))
        }
        // An empty category survives a save and a load.
        XCTAssertEqual(try SnippetDocument.decode(document.encode()), document)
        try document.deleteCategory("Empty", includingSnippets: false)
        try document.deleteCategory("Renamed", includingSnippets: true)
        XCTAssertTrue(document.categories.isEmpty)
    }
}
