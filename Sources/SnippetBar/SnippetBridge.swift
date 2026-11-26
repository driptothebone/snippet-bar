import Foundation
import Darwin

/// Stdio-only dashboard contract. It never creates a listener or logs request data.
enum SnippetBridgeProtocol {
    static let schemaVersion = 1
    static let product = "snippet-bar"
    static let maximumRequestBytes = 1_048_576
    static let maximumResponseBytes = 1_048_576
}

enum SnippetBridgeError: LocalizedError {
    case malformedRequest, unsupportedSchema, unsupportedAction, invalidRequest, responseTooLarge, executionRequiresConfirmation, wrongMacroAction, snippetNotFound
    var errorDescription: String? { "Snippet Bar bridge request was rejected." }
}

struct SnippetBridgeRequest {
    let action: String
    let category: String?
    let name: String?
    let newCategory: String?
    let newName: String?
    let body: String?
    let macro: SnippetDocument.Action?
    let confirmed: Bool
    let targetBundleIdentifier: String?

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= SnippetBridgeProtocol.maximumRequestBytes,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let schemaValue = object["schemaVersion"] as? NSNumber,
              CFGetTypeID(schemaValue) != CFBooleanGetTypeID(),
              Self.isInteger(schemaValue), schemaValue.intValue == SnippetBridgeProtocol.schemaVersion,
              let product = object["product"] as? String, product == SnippetBridgeProtocol.product,
              let action = object["action"] as? String else { throw SnippetBridgeError.malformedRequest }
        let allowed: Set<String>
        switch action {
        case "list": allowed = ["schemaVersion", "product", "action"]
        case "add": allowed = ["schemaVersion", "product", "action", "category", "name", "body", "macroAction", "executable", "arguments"]
        case "update": allowed = ["schemaVersion", "product", "action", "category", "name", "newCategory", "newName", "body", "macroAction", "executable", "arguments"]
        case "delete": allowed = ["schemaVersion", "product", "action", "category", "name"]
        case "copy", "execute": allowed = ["schemaVersion", "product", "action", "category", "name", "confirmed"]
        case "paste": allowed = ["schemaVersion", "product", "action", "category", "name", "confirmed", "targetBundleIdentifier"]
        case "preview-execute": allowed = ["schemaVersion", "product", "action", "category", "name"]
        default: throw SnippetBridgeError.unsupportedAction
        }
        guard Set(object.keys).isSubset(of: allowed) else { throw SnippetBridgeError.invalidRequest }

        func string(_ key: String) throws -> String? {
            guard let value = object[key] else { return nil }
            guard let value = value as? String else { throw SnippetBridgeError.invalidRequest }
            return value
        }
        func boolean(_ key: String) throws -> Bool {
            guard let value = object[key] else { return false }
            guard let value = value as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else { throw SnippetBridgeError.invalidRequest }
            return value.boolValue
        }
        let macro = try decodeMacro(object)
        return .init(
            action: action, category: try string("category"), name: try string("name"),
            newCategory: try string("newCategory"), newName: try string("newName"), body: try string("body"),
            macro: macro, confirmed: try boolean("confirmed"), targetBundleIdentifier: try string("targetBundleIdentifier")
        )
    }

    private static func isInteger(_ value: NSNumber) -> Bool {
        switch String(cString: value.objCType) {
        case "c", "s", "i", "l", "q", "C", "S", "I", "L", "Q": true
        default: false
        }
    }

    private static func decodeMacro(_ object: [String: Any]) throws -> SnippetDocument.Action? {
        let hasExecutableFields = object["executable"] != nil || object["arguments"] != nil
        guard let name = object["macroAction"] else {
            guard !hasExecutableFields else { throw SnippetBridgeError.invalidRequest }
            return nil
        }
        guard let name = name as? String else { throw SnippetBridgeError.invalidRequest }
        switch name {
        case "copy":
            guard !hasExecutableFields else { throw SnippetBridgeError.invalidRequest }
            return .copy
        case "paste":
            guard !hasExecutableFields else { throw SnippetBridgeError.invalidRequest }
            return .paste
        case "execute":
            guard let executable = object["executable"] as? String,
                  let arguments = object["arguments"] as? [String],
                  SnippetMacroExecutor.isSafe(executable: executable, arguments: arguments) else { throw SnippetBridgeError.invalidRequest }
            return .execute(executable: executable, arguments: arguments)
        default: throw SnippetBridgeError.invalidRequest
        }
    }
}

struct SnippetBridgeSnippet: Equatable {
    let category: String
    let name: String
    let body: String
    let macroAction: String
    let executable: String?
    let arguments: [String]?

    init(category: String, name: String, body: String, action: SnippetDocument.Action = .copy) {
        self.category = category
        self.name = name
        self.body = body
        switch action {
        case .copy: macroAction = "copy"; executable = nil; arguments = nil
        case .paste: macroAction = "paste"; executable = nil; arguments = nil
        case let .execute(executable, arguments): macroAction = "execute"; self.executable = executable; self.arguments = arguments
        }
    }

    var jsonObject: [String: Any] {
        var result: [String: Any] = ["category": category, "name": name, "body": body, "macroAction": macroAction]
        if let executable { result["executable"] = executable }
        if let arguments { result["arguments"] = arguments }
        return result
    }
}

extension SnippetDocument {
    var allSnippets: [SnippetBridgeSnippet] {
        categories.flatMap { category in category.snippets.map { .init(category: category.name, name: $0.name, body: $0.body, action: $0.action) } }
    }
}

struct SnippetBridgeResponse {
    let action: String
    var snippets: [SnippetBridgeSnippet] = []
    var executable: String?
    var arguments: [String]?
    var acknowledged: Bool = false

    func encode() throws -> Data {
        var result: [String: Any] = ["schemaVersion": SnippetBridgeProtocol.schemaVersion, "product": SnippetBridgeProtocol.product, "ok": true, "action": action]
        if ["list", "add", "update", "delete"].contains(action) { result["snippets"] = snippets.map(\.jsonObject) }
        if let executable { result["executable"] = executable }
        if let arguments { result["arguments"] = arguments }
        if acknowledged { result["acknowledged"] = true }
        let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
        guard data.count <= SnippetBridgeProtocol.maximumResponseBytes else { throw SnippetBridgeError.responseTooLarge }
        return data
    }
}

@MainActor
struct SnippetBridgeService {
    var document: SnippetDocument
    let executor: SnippetMacroExecutor

    init(document: SnippetDocument, executor: SnippetMacroExecutor = .init()) {
        self.document = document
        self.executor = executor
    }

    mutating func handle(_ request: SnippetBridgeRequest) async throws -> SnippetBridgeResponse {
        switch request.action {
        case "list": return .init(action: "list", snippets: document.allSnippets)
        case "add":
            try document.addSnippet(category: required(request.category), name: required(request.name), body: required(request.body), action: request.macro ?? .copy)
        case "update":
            try document.updateSnippet(category: required(request.category), originalName: required(request.name), newCategory: required(request.newCategory), newName: required(request.newName), body: required(request.body), action: request.macro ?? .copy)
        case "delete": try document.deleteSnippet(category: required(request.category), name: required(request.name))
        case "copy":
            guard request.confirmed else { throw SnippetBridgeError.executionRequiresConfirmation }
            let snippet = try lookup(request)
            guard case .copy = snippet.action else { throw SnippetBridgeError.wrongMacroAction }
            executor.copy(snippet.body)
            return .init(action: "copy", acknowledged: true)
        case "paste":
            guard request.confirmed else { throw SnippetBridgeError.executionRequiresConfirmation }
            let snippet = try lookup(request)
            guard case .paste = snippet.action else { throw SnippetBridgeError.wrongMacroAction }
            try await executor.paste(snippet.body, targetBundleIdentifier: required(request.targetBundleIdentifier))
            return .init(action: "paste", acknowledged: true)
        case "execute":
            guard request.confirmed else { throw SnippetBridgeError.executionRequiresConfirmation }
            let snippet = try lookup(request)
            guard case let .execute(executable, arguments) = snippet.action else { throw SnippetBridgeError.wrongMacroAction }
            try executor.execute(executable: executable, arguments: arguments)
            return .init(action: "execute", acknowledged: true)
        case "preview-execute":
            let snippet = try lookup(request)
            guard case let .execute(executable, arguments) = snippet.action else { throw SnippetBridgeError.wrongMacroAction }
            return .init(action: "preview-execute", executable: executable, arguments: arguments)
        default: throw SnippetBridgeError.unsupportedAction
        }
        return .init(action: request.action, snippets: document.allSnippets)
    }

    private func lookup(_ request: SnippetBridgeRequest) throws -> SnippetDocument.Snippet {
        let category = try required(request.category)
        let name = try required(request.name)
        guard let snippet = document.categories.first(where: { $0.name == category })?.snippets.first(where: { $0.name == name }) else {
            throw SnippetBridgeError.snippetNotFound
        }
        return snippet
    }

    private func required(_ value: String?) throws -> String {
        guard let value else { throw SnippetBridgeError.invalidRequest }
        return value
    }
}

enum SnippetBridgeCommand {
    /// Exit: 0 success, 64 rejected request, 65 storage/domain failure.
    @MainActor static func run() async -> Never {
        do {
            // Bound allocation while reading, not after an unbounded read-to-EOF.
            // One extra byte proves oversize even when the sender never closes stdin.
            var input = Data()
            let limit = SnippetBridgeProtocol.maximumRequestBytes
            while input.count <= limit {
                let chunk = try FileHandle.standardInput.read(upToCount: min(64 * 1024, limit + 1 - input.count)) ?? Data()
                if chunk.isEmpty { break }
                input.append(chunk)
            }
            let request = try SnippetBridgeRequest.decode(input)
            let root = try SnippetDataLocation.directory(environment: ProcessInfo.processInfo.environment, fileManager: .default)
            guard let defaults = Bundle.main.url(forResource: "snippets", withExtension: "json") else { throw AppModelError.missingDefaults }
            let repository = SnippetRepository(userURL: root.appending(path: "snippets.json"), defaultsURL: defaults)
            let mutates = ["add", "update", "delete"].contains(request.action)
            // Rejected requests must not seed a file or commit an unreportable mutation.
            let original = try repository.loadForReadOnlyBridge()
            var service = SnippetBridgeService(document: original)
            let response = try await service.handle(request)
            let output = try response.encode()
            if mutates { try repository.save(service.document, replacing: original) }
            try FileHandle.standardOutput.write(contentsOf: output)
            exit(0)
        } catch is SnippetBridgeError {
            FileHandle.standardError.write(Data("bridge request rejected\n".utf8)); exit(64)
        } catch {
            FileHandle.standardError.write(Data("bridge operation failed\n".utf8)); exit(65)
        }
    }
}
