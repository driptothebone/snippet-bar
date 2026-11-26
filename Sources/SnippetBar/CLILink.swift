import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// `~/.local/bin/snippet-bar`, a symlink to the app's bundled
/// `Contents/Helpers/snippet-bar` (#21). The app makes it by itself at launch
/// when the path is free (or holds a broken link of ours); `snippet-bar cli`
/// and Settings › Agents show, remove and reinstall it.
///
/// Rules: the link is only ever created where nothing exists, or replaced
/// when it is already a symlink into a Snippet Bar app bundle (see
/// `isSnippetBarApp`: a bundle with Snippet Bar's identifier, or, where the
/// bundle is gone or has no Info.plist, one named Snippet Bar). A file, a
/// folder or a symlink to anything else, including a link into another
/// app's `Contents/Helpers/snippet-bar`, working or dangling, is someone
/// else's and is never overwritten, followed or removed. When the user removes the link, that is
/// remembered for this link path, so the next launch does not bring it back;
/// installing it again (Reinstall, `cli install`) forgets that.
struct CLILink {
    enum State: Equatable {
        /// A symlink to this copy's helper.
        case installed
        /// Nothing at the path.
        case missing
        /// A symlink into another Snippet Bar app (the target as written).
        case otherCopy(target: String)
        /// A symlink to anything else.
        case foreignLink(target: String)
        /// A file, folder or anything that is not a symlink.
        case foreignFile

        var isOurs: Bool {
            switch self {
            case .installed, .otherCopy: true
            default: false
            }
        }

        var name: String {
            switch self {
            case .installed: "installed"
            case .missing: "missing"
            case .otherCopy: "other_copy"
            case .foreignLink: "foreign_link"
            case .foreignFile: "foreign_file"
            }
        }
    }

    /// What `ensureAtLaunch` did. It never throws: the launch must not fail.
    enum LaunchOutcome: Equatable {
        case linked
        case alreadyLinked
        /// The user removed the link; it stays removed.
        case keptRemoved
        /// This copy has no bundled helper (a development build): nothing to link.
        case noHelper
        /// Someone else's file, or a working link to another copy: left alone.
        case leftAlone(State)
        case failed(String)
    }

    struct Failure: Error, Equatable {
        enum Kind: Equatable { case foreign, noHelper, failed }
        let kind: Kind
        let message: String
    }

    let linkPath: String
    let helperPath: String
    let memory: any CLILinkMemory

    init(home: String, helperPath: String, memory: any CLILinkMemory) {
        linkPath = (home as NSString).appendingPathComponent(".local/bin/snippet-bar")
        self.helperPath = helperPath
        self.memory = memory
    }

    var binDirectory: String { (linkPath as NSString).deletingLastPathComponent }

    /// The home folder: an absolute `$HOME` (so a test copy started with a
    /// temporary HOME links there), else the account's home folder.
    static func home(environment: [String: String]) -> String {
        if let home = environment["HOME"], home.hasPrefix("/") { return home }
        return NSHomeDirectory()
    }

    /// `<App>.app/Contents/Helpers/snippet-bar` of the bundle at `bundleURL`.
    static func helperPath(bundleURL: URL) -> String {
        bundleURL.appendingPathComponent("Contents/Helpers/snippet-bar").path
    }

    // MARK: State

    /// Reads the path without following it.
    func state() -> State {
        var info = stat()
        guard lstat(linkPath, &info) == 0 else { return .missing }
        guard (info.st_mode & S_IFMT) == S_IFLNK else { return .foreignFile }
        guard let target = try? FileManager.default.destinationOfSymbolicLink(atPath: linkPath) else { return .foreignFile }
        // This copy's own helper is ours whatever its bundle is called.
        if Self.resolve(target, from: binDirectory) == Self.standardized(helperPath) { return .installed }
        return Self.pointsIntoApp(target, from: binDirectory) ? .otherCopy(target: target) : .foreignLink(target: target)
    }

    var removedByUser: Bool { memory.removed(link: linkPath) }

    /// The helper this copy would link to exists and is executable.
    var helperExists: Bool { access(helperPath, X_OK) == 0 }

    /// Snippet Bar's bundle identifier (Config/Info.plist, checked by a test).
    static let bundleIdentifier = "com.driptothebone.snippetbar"

    /// A link target is ours when it names
    /// `<something>.app/Contents/Helpers/snippet-bar` and that app is a Snippet
    /// Bar app (`isSnippetBarApp`). The generic bundle layout alone proves nothing.
    static func pointsIntoApp(_ target: String, from directory: String) -> Bool {
        let parts = (resolve(target, from: directory) as NSString).pathComponents
        guard parts.count >= 5 else { return false }
        let tail = Array(parts.suffix(4))
        guard tail[0].hasSuffix(".app") && tail[0].count > 4 && tail[1] == "Contents" && tail[2] == "Helpers"
            && tail[3] == "snippet-bar" else { return false }
        return isSnippetBarApp(NSString.path(withComponents: Array(parts.dropLast(3))))
    }

    /// Whether the app bundle at `path` is Snippet Bar. A bundle with an
    /// Info.plist is decided by its CFBundleIdentifier alone (any name); a
    /// plist that cannot be read as one with that identifier is not ours. With
    /// no Info.plist (the app was deleted or moved, so the link dangles) only
    /// the name can say: `Snippet Bar.app`, `SnippetBar.app` or a copy of them
    /// (`Snippet Bar 2.app`, `Snippet Bar copy.app`). Anything else is
    /// someone else's.
    static func isSnippetBarApp(_ path: String) -> Bool {
        let plist = (path as NSString).appendingPathComponent("Contents/Info.plist")
        var info = stat()
        if lstat(plist, &info) == 0 {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: plist)),
                  let object = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
                  let dictionary = object as? [String: Any] else { return false }
            return dictionary["CFBundleIdentifier"] as? String == bundleIdentifier
        }
        return isSnippetBarName((path as NSString).lastPathComponent)
    }

    static func isSnippetBarName(_ appName: String) -> Bool {
        guard appName.hasSuffix(".app") else { return false }
        let words = appName.dropLast(4).split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard let first = words.first else { return false }
        var rest = words.dropFirst()
        if first == "Snippet" {
            guard rest.first == "Bar" else { return false }
            rest = rest.dropFirst()
        } else if first != "SnippetBar" {
            return false
        }
        // Finder and browsers add " copy", " 2" or " (1)".
        return rest.allSatisfy { word in
            word == "copy" || (!word.isEmpty && word.allSatisfy(\.isNumber))
                || (word.hasPrefix("(") && word.hasSuffix(")") && word.count > 2 && word.dropFirst().dropLast().allSatisfy(\.isNumber))
        }
    }

    private static func resolve(_ target: String, from directory: String) -> String {
        standardized(target.hasPrefix("/") ? target : (directory as NSString).appendingPathComponent(target))
    }

    /// Lexical clean-up only (`.`, `..`, double slashes); never follows links.
    static func standardized(_ path: String) -> String {
        var parts: [String] = []
        for part in path.split(separator: "/", omittingEmptySubsequences: true) {
            switch part {
            case ".": continue
            case "..": if !parts.isEmpty { parts.removeLast() }
            default: parts.append(String(part))
            }
        }
        return "/" + parts.joined(separator: "/")
    }

    // MARK: Changes

    /// At launch: link when the path is free, or when it holds a broken link
    /// into a Snippet Bar app (the app was moved or deleted). Never when the
    /// user removed it, never over someone else's file. Never throws.
    @discardableResult
    func ensureAtLaunch() -> LaunchOutcome {
        guard helperExists else { return .noHelper }
        if removedByUser { return .keptRemoved }
        let current = state()
        switch current {
        case .installed:
            return .alreadyLinked
        case .missing:
            break
        case let .otherCopy(target):
            // A working link to another copy stays; a broken one is ours to fix.
            guard access(Self.resolve(target, from: binDirectory), F_OK) != 0 else { return .leftAlone(current) }
        case .foreignLink, .foreignFile:
            return .leftAlone(current)
        }
        do {
            try link(replacing: current)
            return .linked
        } catch let failure as Failure {
            return .failed(failure.message)
        } catch {
            return .failed(error.localizedDescription)
        }
    }

    /// Settings › Reinstall and `snippet-bar cli install`: link this copy,
    /// replacing a link into any Snippet Bar app, and forget a removal.
    @discardableResult
    func install() throws -> State {
        guard helperExists else {
            throw Failure(kind: .noHelper, message: "This copy of Snippet Bar has no bundled helper at \(helperPath) (a development build?).")
        }
        let current = state()
        switch current {
        case .installed: break
        case .missing, .otherCopy: try link(replacing: current)
        case .foreignLink, .foreignFile: throw foreign()
        }
        memory.setRemoved(false, link: linkPath)
        return state()
    }

    /// Settings › Remove and `snippet-bar cli remove`: remove a link into a
    /// Snippet Bar app and remember that, so launches leave it removed.
    @discardableResult
    func remove() throws -> State {
        let current = state()
        switch current {
        case .installed, .otherCopy:
            guard unlink(linkPath) == 0 || errno == ENOENT else {
                throw Failure(kind: .failed, message: "Could not remove \(linkPath): \(String(cString: strerror(errno))).")
            }
        case .missing: break
        case .foreignLink, .foreignFile: throw foreign()
        }
        memory.setRemoved(true, link: linkPath)
        return state()
    }

    private func foreign() -> Failure {
        Failure(kind: .foreign, message: "\(linkPath) is not Snippet Bar's link (a file, folder or link to something else). It was left alone; move it away first.")
    }

    /// Creates `~/.local/bin` if needed, then the link. A free path uses
    /// symlink(2), which fails rather than replace anything that appeared in
    /// the meantime; a link of ours is replaced in one rename(2).
    private func link(replacing current: State) throws {
        try makeBinDirectory()
        if current == .missing {
            guard symlink(helperPath, linkPath) == 0 else {
                if errno == EEXIST { throw foreign() }
                throw Failure(kind: .failed, message: "Could not create \(linkPath): \(String(cString: strerror(errno))).")
            }
            return
        }
        let temporary = (binDirectory as NSString).appendingPathComponent(".snippet-bar.\(getpid()).\(UUID().uuidString).tmp")
        guard symlink(helperPath, temporary) == 0 else {
            throw Failure(kind: .failed, message: "Could not create a link in \(binDirectory): \(String(cString: strerror(errno))).")
        }
        // Re-check just before replacing: never rename over a file that is not ours.
        let now = state()
        guard now.isOurs || now == .missing else {
            unlink(temporary)
            throw foreign()
        }
        guard rename(temporary, linkPath) == 0 else {
            let error = errno
            unlink(temporary)
            throw Failure(kind: .failed, message: "Could not replace \(linkPath): \(String(cString: strerror(error))).")
        }
    }

    private func makeBinDirectory() throws {
        var info = stat()
        if stat(binDirectory, &info) == 0 {
            guard (info.st_mode & S_IFMT) == S_IFDIR else {
                throw Failure(kind: .failed, message: "\(binDirectory) exists and is not a folder.")
            }
            return
        }
        do {
            try FileManager.default.createDirectory(atPath: binDirectory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o755])
        } catch {
            throw Failure(kind: .failed, message: "Could not create \(binDirectory): \(error.localizedDescription)")
        }
    }

    // MARK: PATH

    /// Whether `directory` is one of the folders in a `PATH` value.
    static func isOnPath(_ directory: String, path: String?) -> Bool {
        guard let path else { return false }
        let wanted = standardized(directory)
        return path.split(separator: ":").contains { !$0.isEmpty && standardized(String($0)) == wanted }
    }

    /// The marker the login-shell probe prints its `PATH` after, so anything
    /// the user's shell startup files print is ignored.
    static let pathMarker = "__SNIPPET_BAR_PATH__="

    /// The `PATH` from the probe's output: the text after the last marker line.
    static func parseProbe(_ output: String) -> String? {
        output.split(whereSeparator: \.isNewline).last { $0.hasPrefix(pathMarker) }
            .map { String($0.dropFirst(pathMarker.count)) }
    }
}

/// Which link paths the user removed (Settings › Remove, `cli remove`).
protocol CLILinkMemory {
    func removed(link: String) -> Bool
    func setRemoved(_ removed: Bool, link: String)
}

/// Stored in the app's defaults, keyed by link path, so a test copy started
/// with a temporary HOME never changes what the real link remembers.
struct DefaultsCLILinkMemory: CLILinkMemory {
    static let key = "cli.removedLinks"
    var defaults: UserDefaults = .standard

    func removed(link: String) -> Bool { paths.contains(link) }

    func setRemoved(_ removed: Bool, link: String) {
        var paths = self.paths.filter { $0 != link }
        if removed { paths.append(link) }
        if paths.isEmpty { defaults.removeObject(forKey: Self.key) } else { defaults.set(paths, forKey: Self.key) }
    }

    private var paths: [String] { defaults.stringArray(forKey: Self.key) ?? [] }
}
