import Foundation

struct SnippetDocument: Equatable, Sendable {
    struct Category: Equatable, Identifiable, Sendable {
        var name: String
        var snippets: [Snippet]
        var id: String { name }
    }

    enum Action: Equatable, Sendable {
        case copy
        case paste
        case execute(executable: String, arguments: [String])

        func validate() throws {
            if case let .execute(executable, arguments) = self,
               !Self.isSafeCommand(executable: executable, arguments: arguments) {
                throw SnippetMacroError.invalidExecutable
            }
        }

        /// Structured argv only: an absolute executable, no NUL anywhere.
        static func isSafeCommand(executable: String, arguments: [String]) -> Bool {
            executable.hasPrefix("/") && !executable.contains("\0") && arguments.allSatisfy { !$0.contains("\0") }
        }
    }

    enum Kind: String, Sendable { case text, `switch` }

    struct Snippet: Equatable, Identifiable, Sendable {
        var kind: Kind = .text
        var name: String
        var body: String
        /// Legacy documents have no action field and safely decode as `.copy`.
        var action: Action = .copy
        /// The snippet's global shortcut (a macro). Optional: files without one,
        /// and every file written before 1.3.1, load unchanged.
        var shortcut: SnippetShortcut? = nil
        var id: String { name }
    }

    /// How an edit treats the snippet's shortcut: keep it (callers that do not
    /// know about macros, like the dashboard bridge), or replace it.
    enum ShortcutEdit: Equatable, Sendable {
        case keep
        case replace(SnippetShortcut?)
    }

    /// Every assigned shortcut with its snippet, in sidebar order.
    var shortcutAssignments: [(category: String, snippet: Snippet, shortcut: SnippetShortcut)] {
        categories.flatMap { category in
            category.snippets.compactMap { snippet in
                snippet.shortcut.map { (category.name, snippet, $0) }
            }
        }
    }

    func snippet(category: String, name: String) -> Snippet? {
        categories.first(where: { $0.name == category })?.snippets.first(where: { $0.name == name })
    }

    var categories: [Category]
    var switchMigrationCompleted = false
    var switchCount: Int { categories.flatMap(\.snippets).filter { $0.kind == .switch }.count }

    static func validateSwitchCommand(_ command: String) throws {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { throw SnippetMutationError.emptyBody }
        guard !command.contains("\0") else { throw SnippetMutationError.invalidSwitchCommand }
        guard !command.hasPrefix("sudo") else { throw SnippetMutationError.adminSwitch }
    }

    func validateSwitch(kind: Kind, body: String, replacing existing: Snippet? = nil) throws {
        guard kind == .switch else { return }
        try Self.validateSwitchCommand(body)
        guard switchCount - (existing?.kind == .switch ? 1 : 0) < 3 else { throw SnippetMutationError.tooManySwitches }
    }

    static func decode(_ data: Data) throws -> SnippetDocument {
        var parser = try LegacySnippetParser(data: data)
        return try parser.parseDocument()
    }

    func encode() throws -> Data {
        guard switchCount <= 3 else { throw SnippetMutationError.tooManySwitches }
        let categoriesJSON = try categories.map { category in
            let snippetsJSON = try category.snippets.map { snippet in
                try snippet.action.validate()
                // A copy snippet without a shortcut stays the legacy plain string,
                // so files without macros remain readable by older versions.
                let shortcut = try snippet.shortcut.map { ", \"shortcut\": \(try Self.encodeString($0.canonical))" } ?? ""
                let value: String
                if snippet.kind == .switch {
                    try Self.validateSwitchCommand(snippet.body)
                    guard snippet.action == .copy, snippet.shortcut == nil else { throw SnippetMutationError.switchHasAction }
                    value = "{\"body\": \(try Self.encodeString(snippet.body)), \"kind\": \"switch\"}"
                } else {
                    switch snippet.action {
                    case .copy:
                        value = shortcut.isEmpty
                            ? try Self.encodeString(snippet.body)
                            : "{\"body\": \(try Self.encodeString(snippet.body)), \"action\": \"copy\"\(shortcut)}"
                    case .paste:
                        value = "{\"body\": \(try Self.encodeString(snippet.body)), \"action\": \"paste\"\(shortcut)}"
                    case let .execute(executable, arguments):
                        let encodedArguments = try arguments.map(Self.encodeString).joined(separator: ", ")
                        value = "{\"body\": \(try Self.encodeString(snippet.body)), \"action\": \"execute\", \"executable\": \(try Self.encodeString(executable)), \"arguments\": [\(encodedArguments)]\(shortcut)}"
                    }
                }
                return "    \(try Self.encodeString(snippet.name)): \(value)"
            }.joined(separator: ",\n")
            return "  \(try Self.encodeString(category.name)): {\n\(snippetsJSON)\n  }"
        }.joined(separator: ",\n")
        // Metadata contains a boolean, a shape no legacy category could have.
        // Pick a free name so even a user category called $snippetBar is preserved.
        var metadataName = "$snippetBar"
        while categories.contains(where: { $0.name == metadataName }) { metadataName += "_" }
        let metadata = switchMigrationCompleted ? "  \(try Self.encodeString(metadataName)): {\"switchMigration\": true}" : ""
        return Data("{\n\([metadata, categoriesJSON].filter { !$0.isEmpty }.joined(separator: ",\n"))\n}\n".utf8)
    }

    private static func encodeString(_ value: String) throws -> String {
        let data = try JSONEncoder().encode(value)
        guard let encoded = String(data: data, encoding: .utf8) else {
            throw SnippetDocumentError.invalidUTF8
        }
        return encoded
    }

    mutating func addSnippet(category categoryName: String, name: String, body: String, action: Action = .copy,
                             shortcut: SnippetShortcut? = nil, kind: Kind = .text) throws {
        let categoryName = try Self.validatedCategory(categoryName)
        let name = try Self.validatedName(name)
        try Self.validateBody(body)
        try action.validate()
        try validateShortcut(shortcut, excluding: nil)
        try validateSwitch(kind: kind, body: body)
        guard kind != .switch || (action == .copy && shortcut == nil) else { throw SnippetMutationError.switchHasAction }
        let snippet = Snippet(kind: kind, name: name, body: body, action: action, shortcut: shortcut)

        if let categoryIndex = categories.firstIndex(where: { $0.name == categoryName }) {
            guard !categories[categoryIndex].snippets.contains(where: { $0.name == name }) else {
                throw SnippetMutationError.duplicateSnippet(category: categoryName, name: name)
            }
            categories[categoryIndex].snippets.append(snippet)
        } else {
            categories.append(.init(name: categoryName, snippets: [snippet]))
        }
    }

    /// Assigns or clears one snippet's shortcut.
    mutating func setShortcut(category: String, name: String, shortcut: SnippetShortcut?) throws {
        guard let categoryIndex = categories.firstIndex(where: { $0.name == category }),
              let snippetIndex = categories[categoryIndex].snippets.firstIndex(where: { $0.name == name }) else {
            throw SnippetMutationError.snippetNotFound(category: category, name: name)
        }
        guard categories[categoryIndex].snippets[snippetIndex].kind != .switch || shortcut == nil else { throw SnippetMutationError.switchHasAction }
        try validateShortcut(shortcut, excluding: (category, name))
        categories[categoryIndex].snippets[snippetIndex].shortcut = shortcut
    }

    /// The snippet that already uses `shortcut`, other than `excluded`.
    func owner(of shortcut: SnippetShortcut, excluding excluded: (category: String, name: String)?) -> (category: String, name: String)? {
        for category in categories {
            for snippet in category.snippets where snippet.shortcut == shortcut {
                if let excluded, excluded.category == category.name, excluded.name == snippet.name { continue }
                return (category.name, snippet.name)
            }
        }
        return nil
    }

    private func validateShortcut(_ shortcut: SnippetShortcut?, excluding excluded: (category: String, name: String)?) throws {
        guard let shortcut else { return }
        if let problem = shortcut.problem { throw SnippetMutationError.unusableShortcut(shortcut.display, problem) }
        if let owner = owner(of: shortcut, excluding: excluded) {
            throw SnippetMutationError.duplicateShortcut(shortcut.display, category: owner.category, name: owner.name)
        }
    }

    // MARK: - Categories

    /// Adds an empty category at the end (it holds no snippets until one is
    /// added or moved into it).
    mutating func addCategory(_ name: String) throws {
        let name = try Self.validatedCategory(name)
        guard !categories.contains(where: { $0.name == name }) else { throw SnippetMutationError.duplicateCategory(name) }
        categories.append(.init(name: name, snippets: []))
    }

    /// Renames a category in place; its snippets and their order are kept.
    mutating func renameCategory(_ name: String, to newName: String) throws {
        let newName = try Self.validatedCategory(newName)
        guard let index = categories.firstIndex(where: { $0.name == name }) else {
            throw SnippetMutationError.categoryNotFound(name)
        }
        guard newName == name || !categories.contains(where: { $0.name == newName }) else {
            throw SnippetMutationError.duplicateCategory(newName)
        }
        categories[index].name = newName
    }

    /// Removes a category. A category that still holds snippets is removed
    /// only with `includingSnippets`.
    mutating func deleteCategory(_ name: String, includingSnippets: Bool) throws {
        guard let index = categories.firstIndex(where: { $0.name == name }) else {
            throw SnippetMutationError.categoryNotFound(name)
        }
        guard includingSnippets || categories[index].snippets.isEmpty else {
            throw SnippetMutationError.categoryNotEmpty(name, count: categories[index].snippets.count)
        }
        categories.remove(at: index)
    }

    mutating func updateSnippet(
        category: String,
        originalName: String,
        newCategory: String,
        newName: String,
        body: String,
        action: Action = .copy,
        shortcut shortcutEdit: ShortcutEdit = .keep,
        kind: Kind? = nil
    ) throws {
        let newCategory = try Self.validatedCategory(newCategory)
        let newName = try Self.validatedName(newName)
        try Self.validateBody(body)
        try action.validate()

        guard let sourceCategoryIndex = categories.firstIndex(where: { $0.name == category }),
              let existing = categories[sourceCategoryIndex].snippets.first(where: { $0.name == originalName }) else {
            throw SnippetMutationError.snippetNotFound(category: category, name: originalName)
        }
        let shortcut: SnippetShortcut?
        switch shortcutEdit {
        case .keep: shortcut = existing.shortcut
        case let .replace(value):
            shortcut = value
            if value != existing.shortcut { try validateShortcut(value, excluding: (category, originalName)) }
        }
        let kind = kind ?? existing.kind
        try validateSwitch(kind: kind, body: body, replacing: existing)
        guard kind != .switch || (action == .copy && shortcut == nil) else { throw SnippetMutationError.switchHasAction }
        let updated = Snippet(kind: kind, name: newName, body: body, action: action, shortcut: shortcut)

        if let destinationCategory = categories.first(where: { $0.name == newCategory }),
           destinationCategory.snippets.contains(where: { $0.name == newName }),
           !(category == newCategory && originalName == newName) {
            throw SnippetMutationError.duplicateSnippet(category: newCategory, name: newName)
        }

        guard let sourceSnippetIndex = categories[sourceCategoryIndex].snippets.firstIndex(where: {
            $0.name == originalName
        }) else {
            throw SnippetMutationError.snippetNotFound(category: category, name: originalName)
        }

        if category == newCategory {
            categories[sourceCategoryIndex].snippets[sourceSnippetIndex] = updated
            return
        }

        var candidate = self
        candidate.categories[sourceCategoryIndex].snippets.remove(at: sourceSnippetIndex)
        if candidate.categories[sourceCategoryIndex].snippets.isEmpty {
            candidate.categories.remove(at: sourceCategoryIndex)
        }

        if let destinationCategoryIndex = candidate.categories.firstIndex(where: { $0.name == newCategory }) {
            candidate.categories[destinationCategoryIndex].snippets.append(updated)
        } else {
            candidate.categories.append(.init(name: newCategory, snippets: [updated]))
        }
        self = candidate
    }

    private static func validatedCategory(_ value: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw SnippetMutationError.emptyCategory }
        return value
    }

    private static func validatedName(_ value: String) throws -> String {
        let value = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { throw SnippetMutationError.emptyName }
        return value
    }

    private static func validateBody(_ value: String) throws {
        guard !value.isEmpty else { throw SnippetMutationError.emptyBody }
    }

    mutating func deleteSnippet(category: String, name: String) throws {
        guard let categoryIndex = categories.firstIndex(where: { $0.name == category }),
              let snippetIndex = categories[categoryIndex].snippets.firstIndex(where: { $0.name == name }) else {
            throw SnippetMutationError.snippetNotFound(category: category, name: name)
        }
        categories[categoryIndex].snippets.remove(at: snippetIndex)
        if categories[categoryIndex].snippets.isEmpty {
            categories.remove(at: categoryIndex)
        }
    }
}

enum SnippetMutationError: Error, Equatable {
    case duplicateSnippet(category: String, name: String)
    case snippetNotFound(category: String, name: String)
    case emptyCategory
    case emptyName
    case emptyBody
    case tooManySwitches
    case adminSwitch
    case invalidSwitchCommand
    case switchHasAction
    case duplicateShortcut(String, category: String, name: String)
    case unusableShortcut(String, SnippetShortcutProblem)
    case duplicateCategory(String)
    case categoryNotFound(String)
    case categoryNotEmpty(String, count: Int)
}

enum SnippetDocumentError: Error, Equatable {
    case invalidUTF8
    case expected(String, offset: Int)
    case duplicateCategory(String)
    case duplicateSnippet(category: String, name: String)
    case trailingContent(offset: Int)
}

/// One snippet, by its category and name (the identity the file uses).
struct Selection: Identifiable, Hashable, Sendable {
    let category: String
    let name: String
    var id: String { category + "\u{1f}" + name }
}

extension SnippetMutationError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case let .duplicateSnippet(category, name):
            L("“%@” already exists in %@.", String(describing: name), String(describing: category))
        case let .snippetNotFound(category, name):
            L("“%@” no longer exists in %@.", String(describing: name), String(describing: category))
        case .emptyCategory:
            L("Category cannot be empty.")
        case .emptyName:
            L("Name cannot be empty.")
        case .tooManySwitches:
            L("Up to 3 switch snippets are allowed. Delete a switch first.")
        case .adminSwitch:
            L("Admin commands can’t run as a switch; add them as a normal snippet instead.")
        case .invalidSwitchCommand:
            L("Command cannot contain NUL characters.")
        case .switchHasAction:
            L("Switch snippets cannot have a row action or a shortcut.")
        case .emptyBody:
            L("Snippet body cannot be empty.")
        case let .duplicateShortcut(shortcut, category, name):
            L("%@ is already the shortcut of “%@” in %@. Clear it there first, or pick another.", String(describing: shortcut), String(describing: name), String(describing: category))
        case let .unusableShortcut(shortcut, problem):
            L("%@ can't be a macro. %@", String(describing: shortcut), String(describing: problem.message))
        case let .duplicateCategory(name):
            L("The category “%@” already exists.", String(describing: name))
        case let .categoryNotFound(name):
            L("There is no category “%@”.", String(describing: name))
        case let .categoryNotEmpty(name, count):
            L("“%@” still holds %@ snippet%@.", String(describing: name), String(describing: count), String(describing: count == 1 ? "" : "s"))
        }
    }
}

extension SnippetDocumentError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .invalidUTF8:
            L("The snippets file is not valid UTF-8.")
        case let .expected(value, offset):
            L("The snippets file is malformed near character %@; expected %@.", String(describing: offset), L(value))
        case let .duplicateCategory(name):
            L("The snippets file contains the category “%@” more than once.", String(describing: name))
        case let .duplicateSnippet(category, name):
            L("The snippets file contains “%@” more than once in %@.", String(describing: name), String(describing: category))
        case let .trailingContent(offset):
            L("The snippets file has unexpected content near character %@.", String(describing: offset))
        }
    }
}

enum SnippetMacroError: LocalizedError {
    case accessibilityRequired, noFocusedTarget, invalidExecutable, clipboardUnavailable, secureInput
    var errorDescription: String? {
        switch self {
        case .clipboardUnavailable: L("The clipboard cannot be safely preserved. Copy the snippet manually instead.")
        case .secureInput: L("Paste is unavailable while macOS Secure Input is active. Focus a non-password field and try again.")
        case .accessibilityRequired: L("Paste needs Accessibility permission. Open System Settings → Privacy & Security → Accessibility and enable Snippet Bar, then try again. Copy does not require this permission.")
        case .noFocusedTarget: L("The requested paste target is no longer focused.")
        case .invalidExecutable: L("Execute requires an absolute executable path and arguments without NUL characters.")
        }
    }
}

enum SnippetArgumentEditor {
    static func encode(_ arguments: [String]) -> String {
        // An array of Swift strings is always JSON-encodable (including empty argv).
        let data = try! JSONEncoder().encode(arguments)
        return String(decoding: data, as: UTF8.self)
    }

    static func decode(_ text: String) throws -> [String] {
        try JSONDecoder().decode([String].self, from: Data(text.utf8))
    }
}

private struct LegacySnippetParser {
    private let scalars: [Unicode.Scalar]
    private var index = 0

    init(data: Data) throws {
        guard let string = String(data: data, encoding: .utf8) else {
            throw SnippetDocumentError.invalidUTF8
        }
        scalars = Array(string.unicodeScalars)
    }

    mutating func parseDocument() throws -> SnippetDocument {
        guard !scalars.isEmpty else { throw SnippetDocumentError.invalidUTF8 }
        skipWhitespace()
        try consume("{")
        skipWhitespace()

        var categories: [SnippetDocument.Category] = []
        var migrated = false
        var names = Set<String>()
        if !take("}") {
            while true {
                let categoryName = try parseString()
                guard names.insert(categoryName).inserted else {
                    throw SnippetDocumentError.duplicateCategory(categoryName)
                }
                skipWhitespace()
                try consume(":")
                skipWhitespace()
                if categoryName.hasPrefix("$snippetBar"), takeMigrationMetadata() {
                    migrated = true
                } else {
                    let snippets = try parseSnippets(category: categoryName)
                    categories.append(.init(name: categoryName, snippets: snippets))
                }
                skipWhitespace()
                if take("}") { break }
                try consume(",")
                skipWhitespace()
            }
        }

        skipWhitespace()
        guard index == scalars.count else {
            throw SnippetDocumentError.trailingContent(offset: index)
        }
        let document = SnippetDocument(categories: categories, switchMigrationCompleted: migrated)
        guard document.switchCount <= 3 else { throw SnippetMutationError.tooManySwitches }
        return document
    }

    private mutating func takeMigrationMetadata() -> Bool {
        let start = index
        guard take("{") else { return false }
        skipWhitespace()
        guard (try? parseString()) == "switchMigration" else { index = start; return false }
        skipWhitespace()
        guard take(":") else { index = start; return false }
        skipWhitespace()
        for scalar in "true".unicodeScalars {
            guard take(scalar) else { index = start; return false }
        }
        skipWhitespace()
        guard take("}") else { index = start; return false }
        return true
    }

    private mutating func parseSnippets(category: String) throws -> [SnippetDocument.Snippet] {
        try consume("{")
        skipWhitespace()
        var snippets: [SnippetDocument.Snippet] = []
        var names = Set<String>()
        if take("}") { return snippets }

        while true {
            let name = try parseString()
            guard names.insert(name).inserted else {
                throw SnippetDocumentError.duplicateSnippet(category: category, name: name)
            }
            skipWhitespace()
            try consume(":")
            skipWhitespace()
            let snippet = try parseSnippetValue()
            snippets.append(.init(kind: snippet.kind, name: name, body: snippet.body, action: snippet.action, shortcut: snippet.shortcut))
            skipWhitespace()
            if take("}") { break }
            try consume(",")
            skipWhitespace()
        }
        return snippets
    }

    private mutating func parseSnippetValue() throws -> (body: String, action: SnippetDocument.Action, shortcut: SnippetShortcut?, kind: SnippetDocument.Kind) {
        if index < scalars.count, scalars[index] == "\"" {
            return (try parseString(), .copy, nil, .text)
        }
        try consume("{")
        var fields: [String: String] = [:]
        var arguments: [String] = []
        skipWhitespace()
        while !take("}") {
            let key = try parseString()
            guard fields[key] == nil else { throw SnippetDocumentError.expected("unique macro field", offset: index) }
            skipWhitespace(); try consume(":"); skipWhitespace()
            if key == "arguments" {
                try consume("["); skipWhitespace()
                if !take("]") {
                    while true {
                        arguments.append(try parseString()); skipWhitespace()
                        if take("]") { break }; try consume(","); skipWhitespace()
                    }
                }
                fields[key] = "present"
            } else {
                fields[key] = try parseString()
            }
            skipWhitespace()
            if take("}") { break }
            try consume(","); skipWhitespace()
            guard index < scalars.count, scalars[index] != "}" else {
                throw SnippetDocumentError.expected("macro field", offset: index)
            }
        }
        let kindText = fields.removeValue(forKey: "kind") ?? "text"
        guard let kind = SnippetDocument.Kind(rawValue: kindText) else {
            throw SnippetDocumentError.expected("known snippet kind", offset: index)
        }
        if kind == .switch {
            guard Set(fields.keys) == ["body"], let body = fields["body"] else {
                throw SnippetDocumentError.expected("only switch body and kind", offset: index)
            }
            try SnippetDocument.validateSwitchCommand(body)
            return (body, .copy, nil, .switch)
        }
        guard let body = fields["body"], let action = fields["action"] else {
            throw SnippetDocumentError.expected("macro body and action", offset: index)
        }
        // The optional global shortcut (1.3.1). Unknown keys stay an error.
        var shortcut: SnippetShortcut?
        if let text = fields.removeValue(forKey: "shortcut") {
            guard let parsed = try? SnippetShortcut(parsing: text) else {
                throw SnippetDocumentError.expected("valid shortcut", offset: index)
            }
            shortcut = parsed
        }
        switch action {
        case "copy":
            guard Set(fields.keys) == ["body", "action"] else {
                throw SnippetDocumentError.expected("only copy fields", offset: index)
            }
            return (body, .copy, shortcut, .text)
        case "paste":
            guard Set(fields.keys) == ["body", "action"] else {
                throw SnippetDocumentError.expected("only paste fields", offset: index)
            }
            return (body, .paste, shortcut, .text)
        case "execute":
            guard Set(fields.keys) == ["body", "action", "executable", "arguments"],
                  let executable = fields["executable"],
                  SnippetDocument.Action.isSafeCommand(executable: executable, arguments: arguments) else {
                throw SnippetDocumentError.expected("execute executable and arguments", offset: index)
            }
            return (body, .execute(executable: executable, arguments: arguments), shortcut, .text)
        default: throw SnippetDocumentError.expected("known macro action", offset: index)
        }
    }

    private mutating func parseString() throws -> String {
        guard index < scalars.count, scalars[index] == "\"" else {
            throw SnippetDocumentError.expected("string", offset: index)
        }
        let start = index
        index += 1
        var escaped = false
        while index < scalars.count {
            let scalar = scalars[index]
            index += 1
            if escaped {
                escaped = false
            } else if scalar == "\\" {
                escaped = true
            } else if scalar == "\"" {
                let slice = String(String.UnicodeScalarView(scalars[start..<index]))
                guard let encoded = slice.data(using: String.Encoding.utf8),
                      let value = try? JSONDecoder().decode(String.self, from: encoded) else {
                    throw SnippetDocumentError.expected("valid JSON string", offset: start)
                }
                return value
            } else if scalar.value < 0x20 {
                throw SnippetDocumentError.expected("escaped control character", offset: index - 1)
            }
        }
        throw SnippetDocumentError.expected("closing quote", offset: index)
    }

    private mutating func skipWhitespace() {
        while index < scalars.count {
            switch scalars[index].value {
            case 0x20, 0x09, 0x0A, 0x0D:
                index += 1
            default:
                return
            }
        }
    }

    private mutating func consume(_ expected: Unicode.Scalar) throws {
        guard take(expected) else {
            throw SnippetDocumentError.expected(String(expected), offset: index)
        }
    }

    private mutating func take(_ expected: Unicode.Scalar) -> Bool {
        guard index < scalars.count, scalars[index] == expected else { return false }
        index += 1
        return true
    }
}
