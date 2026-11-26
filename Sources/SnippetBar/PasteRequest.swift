import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// `snippet-bar paste` on macOS (#21). Pasting types into another app, which
/// needs the Accessibility permission *Snippet Bar* was given (the command
/// runs as part of your terminal, which was not), so the command asks the
/// running app, the way `switch on|off` does (SwitchRequest.swift): it drops a
/// small request file into the snippets folder, the app takes it and pastes
/// with the very guards the menu, panel and Dashboard use (Accessibility, no
/// Secure Input, the named target frontmost and not Snippet Bar itself), then
/// writes a small result file the command reads back. A request names the
/// snippet only by the fingerprint of its category, name and exact text, and
/// the target app by its bundle identifier, so it can only paste a Paste
/// snippet saved in snippets.json into an app that was named; it never
/// carries text and never pastes into whatever happens to be in front.
struct PasteRequest: Codable, Equatable {
    static let formatVersion = 1
    var version = PasteRequest.formatVersion
    /// Names the request, so the result file can be told from any other.
    var id: String
    var fingerprint: String
    /// The bundle identifier of the app to paste into.
    var target: String
    /// Seconds since 1970. The app drops requests older than `PasteRequestBox.maximumAge`.
    var created: Double
}

/// What the app did with a request.
struct PasteResult: Codable, Equatable {
    var version = PasteRequest.formatVersion
    var id: String
    var ok: Bool
    /// Why it did not paste (the app's own message), or empty.
    var message: String
}

enum PasteRequestBox {
    static let requestPrefix = "paste-request-"
    static let resultPrefix = "paste-result-"
    static let suffix = ".json"
    static let maximumBytes = 4096
    /// A request the app has not taken by then is stale (the command gave up).
    static let maximumAge: TimeInterval = 30

    static func fingerprint(category: String, name: String, body: String) -> String {
        var message = Array("snippet-bar.paste.v1".utf8)
        for field in [category, name, body] {
            let bytes = Array(field.utf8)
            message.append(0)
            withUnsafeBytes(of: UInt64(bytes.count).bigEndian) { message.append(contentsOf: $0) }
            message.append(contentsOf: bytes)
        }
        return SHA256Hash.hex(message)
    }

    /// A bundle identifier as macOS spells it: letters, digits, `.`, `-`, `_`.
    static func isValidTarget(_ target: String) -> Bool {
        guard !target.isEmpty, target.utf8.count <= 255 else { return false }
        return target.unicodeScalars.allSatisfy { scalar in
            switch scalar.value {
            case 48...57, 65...90, 97...122, 45, 46, 95: true // 0-9 A-Z a-z - . _
            default: false
            }
        }
    }

    static func requestURL(id: String, in directory: URL) -> URL {
        directory.appendingPathComponent(requestPrefix + id + suffix)
    }

    static func resultURL(id: String, in directory: URL) -> URL {
        directory.appendingPathComponent(resultPrefix + id + suffix)
    }

    /// Writes a request (owner-only, atomic) and returns its file.
    static func post(_ request: PasteRequest, in directory: URL) throws -> URL {
        let url = requestURL(id: request.id, in: directory)
        try SnippetRepository.writeOwnerOnlyAtomically(try JSONEncoder().encode(request), to: url)
        return url
    }

    /// The requests waiting in `directory`, oldest first. Anything that is not
    /// a small regular file owned by this account, or does not decode, is skipped.
    static func pending(in directory: URL) -> [(url: URL, request: PasteRequest)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(requestPrefix) && $0.hasSuffix(suffix) }.compactMap { name in
            let url = directory.appendingPathComponent(name)
            guard let data = readSmallOwnedFile(url),
                  let request = try? JSONDecoder().decode(PasteRequest.self, from: data),
                  request.version == PasteRequest.formatVersion, isValidID(request.id),
                  name == requestPrefix + request.id + suffix else { return nil }
            return (url, request)
        }.sorted { $0.request.created < $1.request.created }
    }

    /// The Paste snippet in `document` a request names, if it is still saved as is.
    static func match(_ request: PasteRequest, in document: SnippetDocument) -> (category: String, snippet: SnippetDocument.Snippet)? {
        for category in document.categories {
            for snippet in category.snippets where snippet.kind == .text && snippet.action == .paste {
                if fingerprint(category: category.name, name: snippet.name, body: snippet.body) == request.fingerprint {
                    return (category.name, snippet)
                }
            }
        }
        return nil
    }

    static func isStale(_ request: PasteRequest, now: Date) -> Bool {
        abs(now.timeIntervalSince1970 - request.created) > maximumAge
    }

    /// Removes a request or result file. True when this call removed it, so a
    /// request is taken by exactly one side (the app) or withdrawn (the command).
    static func remove(_ url: URL) -> Bool { unlink(url.path) == 0 }

    static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// The app's side: report what happened to request `id`.
    static func writeResult(_ result: PasteResult, in directory: URL) throws {
        try SnippetRepository.writeOwnerOnlyAtomically(try JSONEncoder().encode(result),
                                                       to: resultURL(id: result.id, in: directory))
    }

    /// The command's side: the result for `id`, taken (removed) once read.
    static func takeResult(id: String, in directory: URL) -> PasteResult? {
        let url = resultURL(id: id, in: directory)
        guard let data = readSmallOwnedFile(url), let result = try? JSONDecoder().decode(PasteResult.self, from: data),
              result.version == PasteRequest.formatVersion, result.id == id else { return nil }
        _ = remove(url)
        return result
    }

    /// Results nobody collected (the command gave up) and requests nobody took
    /// are removed after a while; `now` is injected for tests.
    static func removeOldFiles(in directory: URL, now: Date = Date()) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        for name in names where name.hasPrefix(resultPrefix) && name.hasSuffix(suffix) {
            let url = directory.appendingPathComponent(name)
            var info = stat()
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(),
                  let modified = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.modificationDate] as? Date,
                  now.timeIntervalSince(modified) > maximumAge * 4 else { continue }
            _ = remove(url)
        }
    }

    static func isValidID(_ id: String) -> Bool {
        id.count == 36 && id.unicodeScalars.allSatisfy { $0.isASCII && ($0.properties.isASCIIHexDigit || $0 == "-") }
    }

    private static func readSmallOwnedFile(_ url: URL) -> Data? {
        var info = stat()
        guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(),
              info.st_size <= maximumBytes, let data = try? Data(contentsOf: url), data.count <= maximumBytes else { return nil }
        return data
    }
}

/// The command's side: post a request, wait for the app to take it, then
/// wait for its result.
struct AppPasteClient {
    let directory: URL
    /// How long the app has to take the request (it reacts within ~0.2 s).
    var answerTimeout: TimeInterval = 5
    /// How long the app has to paste and report (it activates the target first).
    var resultTimeout: TimeInterval = 10
    var pollInterval: TimeInterval = 0.05
    var now: () -> Date = Date.init

    enum Failure: Error, Equatable {
        /// Nobody took the request: the app is not running (or still starting).
        case noAnswer
        /// The app took it but never said how it went.
        case noResult
    }

    func request(category: String, name: String, body: String, target: String) throws -> PasteResult {
        let id = UUID().uuidString
        let request = PasteRequest(id: id, fingerprint: PasteRequestBox.fingerprint(category: category, name: name, body: body),
                                   target: target, created: now().timeIntervalSince1970)
        let url = try PasteRequestBox.post(request, in: directory)
        let deadline = now().addingTimeInterval(answerTimeout)
        while PasteRequestBox.exists(url), now() < deadline { pause() }
        // Still there: withdraw it. If the app took it at the last moment, carry on.
        if PasteRequestBox.exists(url), PasteRequestBox.remove(url) { throw Failure.noAnswer }
        let resultDeadline = now().addingTimeInterval(resultTimeout)
        while now() < resultDeadline {
            if let result = PasteRequestBox.takeResult(id: id, in: directory) { return result }
            pause()
        }
        throw Failure.noResult
    }

    private func pause() { usleep(useconds_t(pollInterval * 1_000_000)) }
}
