import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif

struct SnippetRepository: SnippetPersistence, Sendable {
    let userURL: URL
    let defaultsURL: URL
    /// The starter document when there is no app bundle to hold
    /// `defaultsURL` (the Linux command line); `defaultsURL` is then unused.
    var builtInDefaults: Data? = nil

    func load() throws -> SnippetDocument {
        if let data = try Self.readValidatedUserFile(at: userURL) {
            return try SnippetDocument.decode(data)
        }

        return try withWriteLock {
            // Another process may have seeded or saved since our first read.
            if let data = try Self.readValidatedUserFile(at: userURL) {
                return try SnippetDocument.decode(data)
            }
            let document = try SnippetDocument.decode(defaultsData())
            try Self.writeOwnerOnlyAtomically(try encoded(document), to: userURL)
            return document
        }
    }

    func loadCurrent() throws -> SnippetDocument { try loadForReadOnlyBridge() }

    func loadForReadOnlyBridge() throws -> SnippetDocument {
        if let data = try Self.readValidatedUserFile(at: userURL) { return try SnippetDocument.decode(data) }
        return try SnippetDocument.decode(defaultsData())
    }

    private func defaultsData() throws -> Data {
        if let builtInDefaults { return builtInDefaults }
        return try Data(contentsOf: defaultsURL)
    }

    static let maximumDocumentBytes = 16 * 1024 * 1024

    private static func readValidatedUserFile(at url: URL) throws -> Data? {
        let parentPath = url.deletingLastPathComponent().path
        let directoryDescriptor = parentPath.withCString {
            open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        }
        if directoryDescriptor < 0 {
            if errno == ENOENT { return nil }
            throw posixError(path: parentPath)
        }
        defer { _ = close(directoryDescriptor) }
        try validatePrivateDirectory(descriptor: directoryDescriptor, path: parentPath)

        let filename = url.lastPathComponent
        let descriptor = filename.withCString {
            openat(directoryDescriptor, $0, O_RDONLY | O_NONBLOCK | O_CLOEXEC | O_NOFOLLOW)
        }
        if descriptor < 0 {
            if errno == ENOENT { return nil }
            if errno == ELOOP { throw SnippetRepositoryError.userFileIsNotRegularFile }
            throw posixError(path: url.path)
        }
        defer { _ = close(descriptor) }

        var info = stat()
        while fstat(descriptor, &info) != 0 {
            if errno == EINTR { continue }
            throw posixError(path: url.path)
        }
        guard (info.st_mode & S_IFMT) == S_IFREG else {
            throw SnippetRepositoryError.userFileIsNotRegularFile
        }
        guard info.st_uid == geteuid() else {
            throw SnippetRepositoryError.userFileHasDifferentOwner
        }
        guard info.st_size >= 0, info.st_size <= maximumDocumentBytes else {
            throw SnippetRepositoryError.userFileIsTooLarge
        }

        var data = Data()
        data.reserveCapacity(Int(info.st_size))
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = buffer.withUnsafeMutableBytes { bytes in
                read(descriptor, bytes.baseAddress, bytes.count)
            }
            if count < 0 {
                if errno == EINTR { continue }
                throw posixError(path: url.path)
            }
            if count == 0 { break }
            guard data.count <= maximumDocumentBytes - count else {
                throw SnippetRepositoryError.userFileIsTooLarge
            }
            data.append(contentsOf: buffer.prefix(count))
        }
        return data
    }

    private static func validatePrivateDirectory(descriptor: Int32, path: String) throws {
        var info = stat()
        while fstat(descriptor, &info) != 0 {
            if errno == EINTR { continue }
            throw posixError(path: path)
        }
        // Darwin cannot atomically replace only a previously validated inode. The
        // owner-controlled directory is therefore the namespace authority: another
        // account must not be able to swap the destination between validation and
        // rename. Read-only/search access for other accounts remains compatible
        // with an existing 0755 Application Support directory.
        guard (info.st_mode & S_IFMT) == S_IFDIR,
              info.st_uid == geteuid(),
              (info.st_mode & 0o022) == 0 else {
            throw SnippetRepositoryError.unsafeParentDirectory
        }
    }

    func save(_ document: SnippetDocument) throws {
        let data = try encoded(document)
        try withWriteLock { try Self.writeOwnerOnlyAtomically(data, to: userURL) }
    }

    func save(_ document: SnippetDocument, replacing expected: SnippetDocument) throws {
        let data = try encoded(document)
        try withWriteLock {
            guard try loadForReadOnlyBridge() == expected else {
                throw SnippetRepositoryError.documentChanged
            }
            try Self.writeOwnerOnlyAtomically(data, to: userURL)
        }
    }

    private func encoded(_ document: SnippetDocument) throws -> Data {
        let data = try document.encode()
        guard data.count <= Self.maximumDocumentBytes else {
            throw SnippetRepositoryError.userFileIsTooLarge
        }
        return data
    }

    /// Lock the stable directory inode, not the file replaced by atomic rename.
    /// Nonblocking: an active writer must never hang the menu-bar main actor.
    /// This coordinates app/bridge writers, not arbitrary external editors.
    private func withWriteLock<T>(_ operation: () throws -> T) throws -> T {
        let manager = FileManager.default
        try manager.createDirectory(
            at: userURL.deletingLastPathComponent(),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let parentPath = userURL.deletingLastPathComponent().path
        let descriptor = parentPath.withCString {
            open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        }
        guard descriptor >= 0 else { throw Self.posixError(path: parentPath) }
        defer { _ = close(descriptor) }
        try Self.validatePrivateDirectory(descriptor: descriptor, path: parentPath)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            if errno == EINTR { continue }
            if errno == EWOULDBLOCK { throw SnippetRepositoryError.writerBusy }
            throw Self.posixError(path: parentPath)
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try operation()
    }

    static func writeOwnerOnlyAtomically(
        _ data: Data,
        to destinationURL: URL,
        renameOperation: (Int32, String, String) -> Int32 = posixRename,
        fsyncOperation: (Int32) -> Int32 = fsync,
        fstatOperation: (Int32, UnsafeMutablePointer<stat>) -> Int32 = fstat,
        closeOperation: (Int32) -> Int32 = close,
        beforePublication: () throws -> Void = {}
    ) throws {
        let parentPath = destinationURL.deletingLastPathComponent().path
        let directoryDescriptor = parentPath.withCString {
            open($0, O_RDONLY | O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW)
        }
        guard directoryDescriptor >= 0 else { throw posixError(path: parentPath) }
        defer { _ = close(directoryDescriptor) }
        try validatePrivateDirectory(descriptor: directoryDescriptor, path: parentPath)

        let destinationName = destinationURL.lastPathComponent
        try validateDestination(named: destinationName, in: directoryDescriptor, displayPath: destinationURL.path)

        let temporaryName = ".\(destinationName).\(UUID().uuidString).tmp"
        let descriptor = temporaryName.withCString {
            openat(
                directoryDescriptor,
                $0,
                O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW,
                0o600
            )
        }
        guard descriptor >= 0 else { throw posixError(path: destinationURL.path) }

        var isOpen = true
        var shouldRemoveTemporary = true
        defer {
            if isOpen { _ = close(descriptor) }
            if shouldRemoveTemporary {
                _ = temporaryName.withCString { unlinkat(directoryDescriptor, $0, 0) }
            }
        }

        try data.withUnsafeBytes { bytes in
            var written = 0
            while written < bytes.count {
                let result = write(
                    descriptor,
                    bytes.baseAddress?.advanced(by: written),
                    bytes.count - written
                )
                if result < 0 {
                    if errno == EINTR { continue }
                    throw posixError(path: destinationURL.path)
                }
                guard result > 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(EIO), userInfo: [NSFilePathErrorKey: destinationURL.path])
                }
                written += result
            }
        }

        while fsyncOperation(descriptor) != 0 {
            if errno == EINTR { continue }
            throw posixError(path: destinationURL.path)
        }

        var temporaryInfo = stat()
        while fstatOperation(descriptor, &temporaryInfo) != 0 {
            if errno == EINTR { continue }
            throw posixError(path: destinationURL.path)
        }
        guard (temporaryInfo.st_mode & S_IFMT) == S_IFREG,
              (temporaryInfo.st_mode & 0o777) == 0o600,
              temporaryInfo.st_uid == geteuid() else {
            throw SnippetRepositoryError.unsafeTemporaryFile
        }

        // close(2) leaves descriptor state unspecified after EINTR. Retire our
        // ownership before the one close attempt so defer never closes a descriptor
        // that the kernel may already have released and reused.
        isOpen = false
        guard closeOperation(descriptor) == 0 else { throw posixError(path: destinationURL.path) }

        try beforePublication()
        try validateDestination(named: destinationName, in: directoryDescriptor, displayPath: destinationURL.path)
        guard renameOperation(directoryDescriptor, temporaryName, destinationName) == 0 else {
            throw posixError(path: destinationURL.path)
        }
        shouldRemoveTemporary = false
    }

    private static func validateDestination(named name: String, in directoryDescriptor: Int32, displayPath: String) throws {
        var info = stat()
        let result = name.withCString {
            fstatat(directoryDescriptor, $0, &info, AT_SYMLINK_NOFOLLOW)
        }
        if result == 0 {
            guard (info.st_mode & S_IFMT) == S_IFREG else {
                throw SnippetRepositoryError.destinationIsNotRegularFile
            }
            guard info.st_uid == geteuid() else {
                throw SnippetRepositoryError.destinationHasDifferentOwner
            }
        } else if errno != ENOENT {
            throw posixError(path: displayPath)
        }
    }

    private static func posixRename(_ directoryDescriptor: Int32, _ source: String, _ destination: String) -> Int32 {
        source.withCString { sourcePointer in
            destination.withCString { destinationPointer in
                #if os(macOS)
                Darwin.renameatx_np(
                    directoryDescriptor,
                    sourcePointer,
                    directoryDescriptor,
                    destinationPointer,
                    UInt32(RENAME_NOFOLLOW_ANY | RENAME_RESOLVE_BENEATH)
                )
                #else
                // Linux: both names are single components resolved in the
                // validated, owner-only directory, and rename(2) never follows
                // a symlink in the last component.
                renameat(directoryDescriptor, sourcePointer, directoryDescriptor, destinationPointer)
                #endif
            }
        }
    }

    private static func posixError(path: String) -> NSError {
        NSError(
            domain: NSPOSIXErrorDomain,
            code: Int(errno),
            userInfo: [NSFilePathErrorKey: path]
        )
    }
}

enum SnippetRepositoryError: Error, Equatable {
    case destinationIsNotRegularFile
    case destinationHasDifferentOwner
    case unsafeTemporaryFile
    case unsafeParentDirectory
    case userFileIsNotRegularFile
    case userFileHasDifferentOwner
    case userFileIsTooLarge
    case documentChanged
    case writerBusy
}

extension SnippetRepositoryError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case .documentChanged:
            L("Snippets changed in another process (another Snippet Bar window, the dashboard or the snippet-bar command). Your edit was not saved. Snippet Bar now shows the latest snippets; make the edit again.")
        case .writerBusy:
            L("Another process is saving snippets. Your edit was not saved; try again.")
        default:
            L("The snippets file could not be safely read or saved. The existing file was not replaced.")
        }
    }
}

enum SnippetDataLocation {
    /// `SNIPPETBAR_DATA_DIRECTORY` is a test/automation seam. It redirects only
    /// this process; it never migrates, reads, or modifies live user data.
    static func directory(environment: [String: String], fileManager: FileManager) throws -> URL {
        if let override = environment["SNIPPETBAR_DATA_DIRECTORY"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        #if os(Linux)
        // XDG base directories: an absolute $XDG_DATA_HOME, else ~/.local/share.
        if let data = environment["XDG_DATA_HOME"], data.hasPrefix("/") {
            return URL(fileURLWithPath: data, isDirectory: true).appending(path: "snippet-bar", directoryHint: .isDirectory)
        }
        guard let home = environment["HOME"], home.hasPrefix("/") else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSLocalizedDescriptionKey:
                "Neither XDG_DATA_HOME nor HOME is an absolute path; set SNIPPETBAR_DATA_DIRECTORY."])
        }
        return URL(fileURLWithPath: home, isDirectory: true)
            .appending(path: ".local/share/snippet-bar", directoryHint: .isDirectory)
        #else
        return try fileManager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ).appending(path: "SnippetBar", directoryHint: .isDirectory)
        #endif
    }
}
