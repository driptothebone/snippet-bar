#if canImport(Carbon)
import Carbon
#endif
import Foundation

/// A global keyboard shortcut assigned to one snippet (a macro). Stored in the
/// snippets file as a canonical text form, e.g. `ctrl+opt+1` or `cmd+shift+f5`:
/// modifiers in ⌃ ⌥ ⇧ ⌘ order, then the key. Keys name physical key positions
/// on the US (ANSI) layout, which is what Carbon hot keys register; the app
/// shows the character the current layout prints on that key.
struct SnippetShortcut: Hashable, Sendable {
    struct Modifiers: OptionSet, Hashable, Sendable {
        let rawValue: Int
        static let control = Modifiers(rawValue: 1 << 0)
        static let option = Modifiers(rawValue: 1 << 1)
        static let shift = Modifiers(rawValue: 1 << 2)
        static let command = Modifiers(rawValue: 1 << 3)

        /// In display and storage order.
        static let ordered: [(Modifiers, name: String, symbol: String)] = [
            (.control, "ctrl", "⌃"), (.option, "opt", "⌥"), (.shift, "shift", "⇧"), (.command, "cmd", "⌘"),
        ]

        var carbonMask: UInt32 {
            var mask = 0
            if contains(.control) { mask |= controlKey }
            if contains(.option) { mask |= optionKey }
            if contains(.shift) { mask |= shiftKey }
            if contains(.command) { mask |= cmdKey }
            return UInt32(mask)
        }
    }

    /// Canonical key name (lowercase), e.g. `k`, `1`, `f5`, `space`, `left`.
    let key: String
    let modifiers: Modifiers

    init(key: String, modifiers: Modifiers) throws {
        let key = key.lowercased()
        guard Self.keyCodes[key] != nil else { throw SnippetShortcutError.unknownKey(key) }
        self.key = key
        self.modifiers = modifiers
    }

    init?(keyCode: UInt16, modifiers: Modifiers) {
        guard let key = Self.keyNames[Int(keyCode)] else { return nil }
        self.key = key
        self.modifiers = modifiers
    }

    /// Parses the stored form and the forms people type: `ctrl+opt+k`,
    /// `Control+Option+K`, `cmd+shift+f5`, `⌃⌥K`. Case-insensitive.
    init(parsing text: String) throws {
        var rest = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var modifiers: Modifiers = []
        // Leading symbols (⌃⌥⇧⌘), as the app displays a shortcut.
        while let first = rest.first, let symbol = Self.symbolModifiers[first] {
            modifiers.insert(symbol)
            rest.removeFirst()
        }
        var parts = rest.split(separator: "+", omittingEmptySubsequences: false).map {
            $0.trimmingCharacters(in: .whitespaces).lowercased()
        }
        guard let keyName = parts.popLast(), !keyName.isEmpty else { throw SnippetShortcutError.missingKey }
        for part in parts {
            guard let modifier = Self.modifierAliases[part] else { throw SnippetShortcutError.unknownModifier(part) }
            guard !modifiers.contains(modifier) else { throw SnippetShortcutError.repeatedModifier(part) }
            modifiers.insert(modifier)
        }
        try self.init(key: Self.keyAliases[keyName] ?? keyName, modifiers: modifiers)
    }

    /// The stored form, e.g. `ctrl+opt+k`.
    var canonical: String {
        (Modifiers.ordered.filter { modifiers.contains($0.0) }.map(\.name) + [key]).joined(separator: "+")
    }

    /// Symbols plus the key's US label, e.g. `⌃⌥K` (the CLI and tests; the app
    /// uses `SnippetShortcutLabel`, which follows the active keyboard layout).
    var display: String { symbolPrefix + Self.label(for: key) }

    var symbolPrefix: String {
        Modifiers.ordered.filter { modifiers.contains($0.0) }.map(\.symbol).joined()
    }

    var keyCode: UInt32 { UInt32(Self.keyCodes[key] ?? 0) }

    var isFunctionKey: Bool { key.count >= 2 && key.hasPrefix("f") && Int(key.dropFirst()) != nil }

    /// Why this shortcut cannot be a macro, or nil. A plain typing key would
    /// stop you typing it everywhere, and ⌘C-style standard shortcuts would be
    /// taken from every app (the same rules as Voice Hub's macros).
    var problem: SnippetShortcutProblem? {
        let typing = modifiers.subtracting(.shift)
        if typing.isEmpty { return isFunctionKey ? nil : .needsModifier }
        if modifiers == .command, Self.commandReserved.contains(key) { return .systemShortcut }
        if modifiers == [.command, .shift], key == "z" { return .systemShortcut }
        return nil
    }

    static func label(for key: String) -> String {
        if let special = specialLabels[key] { return special }
        return key.uppercased()
    }

    // MARK: - Tables

    /// ⌘ + these is Copy, Paste, Cut, Undo, Select All, Quit, Close, Save, New,
    /// Open, Print, Find, app switching and Spotlight.
    private static let commandReserved: Set<String> = ["c", "v", "x", "z", "a", "q", "w", "s", "n", "o", "p", "f", "tab", "space"]

    private static let symbolModifiers: [Character: Modifiers] = ["⌃": .control, "⌥": .option, "⇧": .shift, "⌘": .command]

    private static let modifierAliases: [String: Modifiers] = [
        "ctrl": .control, "control": .control, "ctl": .control, "⌃": .control,
        "opt": .option, "option": .option, "alt": .option, "⌥": .option,
        "shift": .shift, "⇧": .shift,
        "cmd": .command, "command": .command, "⌘": .command,
    ]

    private static let keyAliases: [String: String] = [
        "esc": "escape", "enter": "return", "backspace": "delete", "del": "delete",
        "forwarddelete": "fwddelete", "spacebar": "space", "pgup": "pageup", "pgdown": "pagedown",
        "←": "left", "→": "right", "↑": "up", "↓": "down",
        "minus": "-", "equal": "=", "equals": "=", "comma": ",", "period": ".", "slash": "/",
        "backslash": "\\", "semicolon": ";", "quote": "'", "grave": "`", "backtick": "`",
        "leftbracket": "[", "rightbracket": "]",
    ]

    private static let specialLabels: [String: String] = [
        "space": "Space", "return": "↩", "tab": "⇥", "escape": "⎋", "delete": "⌫", "fwddelete": "⌦",
        "home": "↖", "end": "↘", "pageup": "⇞", "pagedown": "⇟",
        "left": "←", "right": "→", "up": "↑", "down": "↓",
        "keypad0": "Keypad 0", "keypad1": "Keypad 1", "keypad2": "Keypad 2", "keypad3": "Keypad 3",
        "keypad4": "Keypad 4", "keypad5": "Keypad 5", "keypad6": "Keypad 6", "keypad7": "Keypad 7",
        "keypad8": "Keypad 8", "keypad9": "Keypad 9",
    ].merging((1...20).map { ("f\($0)", "F\($0)") }, uniquingKeysWith: { a, _ in a })

    static let keyCodes: [String: Int] = {
        var table: [String: Int] = [
            "a": kVK_ANSI_A, "b": kVK_ANSI_B, "c": kVK_ANSI_C, "d": kVK_ANSI_D, "e": kVK_ANSI_E,
            "f": kVK_ANSI_F, "g": kVK_ANSI_G, "h": kVK_ANSI_H, "i": kVK_ANSI_I, "j": kVK_ANSI_J,
            "k": kVK_ANSI_K, "l": kVK_ANSI_L, "m": kVK_ANSI_M, "n": kVK_ANSI_N, "o": kVK_ANSI_O,
            "p": kVK_ANSI_P, "q": kVK_ANSI_Q, "r": kVK_ANSI_R, "s": kVK_ANSI_S, "t": kVK_ANSI_T,
            "u": kVK_ANSI_U, "v": kVK_ANSI_V, "w": kVK_ANSI_W, "x": kVK_ANSI_X, "y": kVK_ANSI_Y,
            "z": kVK_ANSI_Z,
            "0": kVK_ANSI_0, "1": kVK_ANSI_1, "2": kVK_ANSI_2, "3": kVK_ANSI_3, "4": kVK_ANSI_4,
            "5": kVK_ANSI_5, "6": kVK_ANSI_6, "7": kVK_ANSI_7, "8": kVK_ANSI_8, "9": kVK_ANSI_9,
            "-": kVK_ANSI_Minus, "=": kVK_ANSI_Equal, "[": kVK_ANSI_LeftBracket, "]": kVK_ANSI_RightBracket,
            ";": kVK_ANSI_Semicolon, "'": kVK_ANSI_Quote, ",": kVK_ANSI_Comma, ".": kVK_ANSI_Period,
            "/": kVK_ANSI_Slash, "\\": kVK_ANSI_Backslash, "`": kVK_ANSI_Grave,
            "space": kVK_Space, "return": kVK_Return, "tab": kVK_Tab, "escape": kVK_Escape,
            "delete": kVK_Delete, "fwddelete": kVK_ForwardDelete, "home": kVK_Home, "end": kVK_End,
            "pageup": kVK_PageUp, "pagedown": kVK_PageDown,
            "left": kVK_LeftArrow, "right": kVK_RightArrow, "up": kVK_UpArrow, "down": kVK_DownArrow,
            "keypad0": kVK_ANSI_Keypad0, "keypad1": kVK_ANSI_Keypad1, "keypad2": kVK_ANSI_Keypad2,
            "keypad3": kVK_ANSI_Keypad3, "keypad4": kVK_ANSI_Keypad4, "keypad5": kVK_ANSI_Keypad5,
            "keypad6": kVK_ANSI_Keypad6, "keypad7": kVK_ANSI_Keypad7, "keypad8": kVK_ANSI_Keypad8,
            "keypad9": kVK_ANSI_Keypad9,
        ]
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10,
                            kVK_F11, kVK_F12, kVK_F13, kVK_F14, kVK_F15, kVK_F16, kVK_F17, kVK_F18, kVK_F19, kVK_F20]
        for (index, code) in functionKeys.enumerated() { table["f\(index + 1)"] = code }
        return table
    }()

    private static let keyNames: [Int: String] = Dictionary(uniqueKeysWithValues: keyCodes.map { ($1, $0) })
}

enum SnippetShortcutProblem: Equatable, Sendable {
    /// A plain typing key (letter, digit, space…) would stop the user typing it.
    case needsModifier
    /// A standard macOS shortcut such as ⌘C.
    case systemShortcut

    var message: String {
        switch self {
        case .needsModifier: L("Add ⌘, ⌥ or ⌃. A plain key would stop you typing it.")
        case .systemShortcut: L("That is a standard macOS shortcut. Pick another.")
        }
    }
}

enum SnippetShortcutError: Error, Equatable {
    case missingKey
    case unknownKey(String)
    case unknownModifier(String)
    case repeatedModifier(String)
}

extension SnippetShortcutError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .missingKey: L("A shortcut needs a key, e.g. ctrl+opt+1.")
        case let .unknownKey(key): L("“%@” is not a key Snippet Bar can use in a shortcut.", String(describing: key))
        case let .unknownModifier(name): L("“%@” is not a modifier. Use ctrl, opt, shift or cmd.", String(describing: name))
        case let .repeatedModifier(name): L("“%@” appears twice in the shortcut.", String(describing: name))
        }
    }
}
