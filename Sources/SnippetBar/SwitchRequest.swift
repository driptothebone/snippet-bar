import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// `snippet-bar switch on|off` on macOS (#21). Switches run inside the app
/// (their lifetime is tied to it, docs/SWITCHES.md), so the command asks the
/// running app: it drops a small request file into the snippets folder, which
/// the app already watches. A request names a switch only by the fingerprint
/// of its category, name and exact command (as `running-switches.json` does),
/// so it can only turn on a switch saved in snippets.json, never carry a
/// command. The folder is owner-only and the app reads only regular,
/// owner-owned, small files, so only the same account can ask.
struct SwitchRequest: Codable, Equatable {
    static let formatVersion = 1
    var version = SwitchRequest.formatVersion
    var fingerprint: String
    var on: Bool
    /// Seconds since 1970. The app drops requests older than `SwitchRequestBox.maximumAge`.
    var created: Double
}

enum SwitchRequestBox {
    static let prefix = "switch-request-"
    static let suffix = ".json"
    static let maximumBytes = 4096
    /// A request the app has not taken by then is stale (the command gave up).
    static let maximumAge: TimeInterval = 30

    /// Writes a request (owner-only, atomic) and returns its file.
    static func post(_ request: SwitchRequest, in directory: URL) throws -> URL {
        let url = directory.appendingPathComponent(prefix + UUID().uuidString + suffix)
        try SnippetRepository.writeOwnerOnlyAtomically(try JSONEncoder().encode(request), to: url)
        return url
    }

    /// Removes a request file. True when this call removed it, so the request
    /// is either taken by exactly one side (the app) or withdrawn (the command).
    static func remove(_ url: URL) -> Bool { unlink(url.path) == 0 }

    static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// The requests waiting in `directory`, oldest first. Anything that is not
    /// a small regular file owned by this account, or does not decode, is skipped.
    static func pending(in directory: URL) -> [(url: URL, request: SwitchRequest)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(suffix) }.compactMap { name in
            let url = directory.appendingPathComponent(name)
            var info = stat()
            guard lstat(url.path, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid(),
                  info.st_size <= maximumBytes, let data = try? Data(contentsOf: url), data.count <= maximumBytes,
                  let request = try? JSONDecoder().decode(SwitchRequest.self, from: data),
                  request.version == SwitchRequest.formatVersion else { return nil }
            return (url, request)
        }.sorted { $0.request.created < $1.request.created }
    }

    /// The switch in `document` a request names, if it is still saved as is.
    static func match(_ request: SwitchRequest, in document: SnippetDocument) -> (selection: Selection, command: String)? {
        for category in document.categories {
            for snippet in category.snippets where snippet.kind == .switch {
                if SwitchResumeRecord.fingerprint(category: category.name, name: snippet.name, command: snippet.body)
                    == request.fingerprint {
                    return (Selection(category: category.name, name: snippet.name), snippet.body)
                }
            }
        }
        return nil
    }

    static func isStale(_ request: SwitchRequest, now: Date) -> Bool {
        abs(now.timeIntervalSince1970 - request.created) > maximumAge
    }
}

/// The command's side: post a request, wait for the app to take it, then
/// report the switch as `running-switches.json` shows it.
struct AppSwitchClient {
    let directory: URL
    /// How long the app has to take the request (it reacts within ~0.2 s).
    var answerTimeout: TimeInterval = 5
    /// How long to wait for the saved state to show the change.
    var settleTimeout: TimeInterval = 3
    var pollInterval: TimeInterval = 0.05
    var isAlive: (Int32) -> Bool = { kill($0, 0) == 0 || errno == EPERM }
    var now: () -> Date = Date.init

    struct Row: Equatable {
        let category: String
        let name: String
        let command: String
        /// Saved as on and its supervisor is running.
        let on: Bool
        /// Saved as on: the app keeps it on (or turns it back on at its next launch).
        let resumes: Bool
        let supervisor: Int32?
    }

    enum Failure: Error, Equatable {
        /// Nobody took the request: the app is not running (or still starting).
        case noAnswer
    }

    func request(_ on: Bool, category: String, name: String, command: String) throws -> Row {
        let fingerprint = SwitchResumeRecord.fingerprint(category: category, name: name, command: command)
        let url = try SwitchRequestBox.post(SwitchRequest(fingerprint: fingerprint, on: on,
                                                          created: now().timeIntervalSince1970), in: directory)
        let deadline = now().addingTimeInterval(answerTimeout)
        while SwitchRequestBox.exists(url), now() < deadline { pause() }
        // Still there: withdraw it. If the app took it at the last moment, carry on.
        if SwitchRequestBox.exists(url), SwitchRequestBox.remove(url) { throw Failure.noAnswer }
        let settle = now().addingTimeInterval(settleTimeout)
        var row = status(category: category, name: name, command: command)
        while row.resumes != on, now() < settle {
            pause()
            row = status(category: category, name: name, command: command)
        }
        return row
    }

    func status(category: String, name: String, command: String) -> Row {
        let fingerprint = SwitchResumeRecord.fingerprint(category: category, name: name, command: command)
        let record = SwitchResumeStore(directory: directory).load().first { $0.fingerprint == fingerprint }
        // Spelled out: `record?.supervisor.map { … } ?? false` is Bool?? on the macOS compiler.
        let pid = record?.supervisor ?? 0
        let alive = pid > 0 && isAlive(pid)
        return Row(category: category, name: name, command: command, on: alive, resumes: record != nil,
                   supervisor: alive ? record?.supervisor : nil)
    }

    func status(in document: SnippetDocument) -> [Row] {
        document.categories.flatMap { category in
            category.snippets.filter { $0.kind == .switch }.map {
                status(category: category.name, name: $0.name, command: $0.body)
            }
        }
    }

    private func pause() { usleep(useconds_t(pollInterval * 1_000_000)) }
}
