import XCTest
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
@testable import SnippetBar

final class SnippetRepositoryTests: XCTestCase {
    func testFirstLoadSeedsLegacyDefaultsAtExistingSupportPath() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let userURL = root.appending(path: "Application Support/SnippetBar/snippets.json")
        let defaultsURL = root.appending(path: "Bundled/snippets.json")
        try FileManager.default.createDirectory(at: defaultsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let defaults = Data(#"{"Git":{"status":"git status"}}"#.utf8)
        try defaults.write(to: defaultsURL)

        let loaded = try SnippetRepository(userURL: userURL, defaultsURL: defaultsURL).load()

        XCTAssertEqual(loaded.categories.map(\.name), ["Git"])
        XCTAssertEqual(try Data(contentsOf: userURL), try loaded.encode())
    }

    func testMalformedUserFileIsPreservedAndDefaultsAreNotSubstituted() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let userURL = root.appending(path: "snippets.json")
        let defaultsURL = root.appending(path: "defaults.json")
        let malformed = Data("{not json".utf8)
        try malformed.write(to: userURL)
        try Data(#"{"Safe":{"value":"default"}}"#.utf8).write(to: defaultsURL)
        let repository = SnippetRepository(userURL: userURL, defaultsURL: defaultsURL)

        XCTAssertThrowsError(try repository.load())
        XCTAssertEqual(try Data(contentsOf: userURL), malformed)
    }

    func testLoadRejectsSymlinkUserFileWithoutReadingTarget() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let targetURL = root.appending(path: "target.json")
        let userURL = root.appending(path: "snippets.json")
        let defaultsURL = root.appending(path: "defaults.json")
        try Data(#"{"Target":{"secret":"must not load"}}"#.utf8).write(to: targetURL)
        try Data(#"{"Default":{"value":"must not seed"}}"#.utf8).write(to: defaultsURL)
        try FileManager.default.createSymbolicLink(at: userURL, withDestinationURL: targetURL)

        XCTAssertThrowsError(try SnippetRepository(userURL: userURL, defaultsURL: defaultsURL).load()) {
            XCTAssertEqual($0 as? SnippetRepositoryError, .userFileIsNotRegularFile)
        }
        XCTAssertEqual(try Data(contentsOf: targetURL), Data(#"{"Target":{"secret":"must not load"}}"#.utf8))
    }

    func testLoadRejectsFIFOWithoutBlocking() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let userURL = root.appending(path: "snippets.json")
        let defaultsURL = root.appending(path: "defaults.json")
        XCTAssertEqual(mkfifo(userURL.path, 0o600), 0)
        try Data(#"{"Default":{"value":"must not seed"}}"#.utf8).write(to: defaultsURL)

        XCTAssertThrowsError(try SnippetRepository(userURL: userURL, defaultsURL: defaultsURL).load()) {
            XCTAssertEqual($0 as? SnippetRepositoryError, .userFileIsNotRegularFile)
        }

        var info = stat()
        XCTAssertEqual(lstat(userURL.path, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFIFO)
    }

    func testSavePublishesOwnerOnlyFileAcrossCommonUmasks() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let document = SnippetDocument(categories: [
            .init(name: "Private", snippets: [.init(name: "secret", body: "owner only")]),
        ])

        for mask: mode_t in [0o077, 0o022, 0o000] {
            let directory = root.appending(path: String(mask, radix: 8), directoryHint: .isDirectory)
            let userURL = directory.appending(path: "snippets.json")
            let repository = SnippetRepository(userURL: userURL, defaultsURL: root.appending(path: "defaults.json"))
            let previousUmask = umask(mask)
            defer { _ = umask(previousUmask) }

            try repository.save(document)

            let attributes = try FileManager.default.attributesOfItem(atPath: userURL.path)
            XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
            XCTAssertEqual(try Data(contentsOf: userURL), try document.encode())
            _ = umask(previousUmask)
        }
    }

    func testSaveReplacesPermissiveRegularFileWithOwnerOnlyFile() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let userURL = root.appending(path: "snippets.json")
        try Data("old".utf8).write(to: userURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o666], ofItemAtPath: userURL.path)
        let repository = SnippetRepository(userURL: userURL, defaultsURL: root.appending(path: "defaults.json"))
        let document = SnippetDocument(categories: [
            .init(name: "Private", snippets: [.init(name: "secret", body: "replacement")]),
        ])

        try repository.save(document)

        let attributes = try FileManager.default.attributesOfItem(atPath: userURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
        XCTAssertEqual(try Data(contentsOf: userURL), try document.encode())
    }

    func testSaveRejectsOversizedDocumentBeforeCreatingTemporaryFile() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let userURL = root.appending(path: "snippets.json")
        let original = Data(#"{"Existing":{"value":"preserve me"}}"#.utf8)
        try original.write(to: userURL)
        let repository = SnippetRepository(userURL: userURL, defaultsURL: root.appending(path: "defaults.json"))
        let oversized = SnippetDocument(categories: [
            .init(name: "Large", snippets: [
                .init(name: "body", body: String(repeating: "x", count: SnippetRepository.maximumDocumentBytes)),
            ]),
        ])

        XCTAssertThrowsError(try repository.save(oversized)) {
            XCTAssertEqual($0 as? SnippetRepositoryError, .userFileIsTooLarge)
        }
        XCTAssertEqual(try Data(contentsOf: userURL), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["snippets.json"])
    }

    func testLargestAcceptedEncodedDocumentCanBeSavedAndReloaded() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let userURL = root.appending(path: "snippets.json")
        let defaultsURL = root.appending(path: "defaults.json")
        let empty = SnippetDocument(categories: [
            .init(name: "Large", snippets: [.init(name: "body", body: "")]),
        ])
        let overhead = try empty.encode().count
        let document = SnippetDocument(categories: [
            .init(name: "Large", snippets: [
                .init(name: "body", body: String(repeating: "x", count: SnippetRepository.maximumDocumentBytes - overhead)),
            ]),
        ])
        XCTAssertEqual(try document.encode().count, SnippetRepository.maximumDocumentBytes)
        let repository = SnippetRepository(userURL: userURL, defaultsURL: defaultsURL)

        try repository.save(document)

        XCTAssertEqual(try repository.load(), document)
    }

    func testSaveRejectsSymlinkDestinationWithoutChangingTarget() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let targetURL = root.appending(path: "target.json")
        let userURL = root.appending(path: "snippets.json")
        let original = Data("target must survive".utf8)
        try original.write(to: targetURL)
        try FileManager.default.createSymbolicLink(at: userURL, withDestinationURL: targetURL)
        let repository = SnippetRepository(userURL: userURL, defaultsURL: root.appending(path: "defaults.json"))
        let document = SnippetDocument(categories: [
            .init(name: "Private", snippets: [.init(name: "secret", body: "replacement")]),
        ])

        XCTAssertThrowsError(try repository.save(document))
        XCTAssertEqual(try Data(contentsOf: targetURL), original)
        XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: userURL.path), targetURL.path)
    }

    func testSaveRejectsNonRegularDestination() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let userURL = root.appending(path: "snippets.json", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: userURL, withIntermediateDirectories: false)
        let repository = SnippetRepository(userURL: userURL, defaultsURL: root.appending(path: "defaults.json"))
        let document = SnippetDocument(categories: [
            .init(name: "Private", snippets: [.init(name: "secret", body: "replacement")]),
        ])

        XCTAssertThrowsError(try repository.save(document)) {
            XCTAssertEqual($0 as? SnippetRepositoryError, .destinationIsNotRegularFile)
        }
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: userURL.path, isDirectory: &isDirectory))
        XCTAssertTrue(isDirectory.boolValue)
    }

    func testSaveRejectsWorldWritableParentDirectory() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.setAttributes([.posixPermissions: 0o777], ofItemAtPath: root.path)
        let userURL = root.appending(path: "snippets.json")
        let document = SnippetDocument(categories: [
            .init(name: "Private", snippets: [.init(name: "secret", body: "must not publish")]),
        ])

        XCTAssertThrowsError(
            try SnippetRepository.writeOwnerOnlyAtomically(try document.encode(), to: userURL)
        ) {
            XCTAssertEqual($0 as? SnippetRepositoryError, .unsafeParentDirectory)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: userURL.path))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    func testAtomicWriterRetriesInterruptedFsync() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let userURL = root.appending(path: "snippets.json")
        var attempts = 0

        try SnippetRepository.writeOwnerOnlyAtomically(
            Data("new bytes".utf8),
            to: userURL,
            fsyncOperation: { descriptor in
                attempts += 1
                if attempts == 1 {
                    errno = EINTR
                    return -1
                }
                return fsync(descriptor)
            }
        )

        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(try Data(contentsOf: userURL), Data("new bytes".utf8))
    }

    func testAtomicWriterRetriesInterruptedFstat() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let userURL = root.appending(path: "snippets.json")
        var attempts = 0

        try SnippetRepository.writeOwnerOnlyAtomically(
            Data("new bytes".utf8),
            to: userURL,
            fstatOperation: { descriptor, info in
                attempts += 1
                if attempts == 1 {
                    errno = EINTR
                    return -1
                }
                return fstat(descriptor, info)
            }
        )

        XCTAssertEqual(attempts, 2)
        XCTAssertEqual(try Data(contentsOf: userURL), Data("new bytes".utf8))
    }

    func testAtomicWriterDoesNotRetryFailedCloseOrPublish() throws {
        for closeError in [EINTR, EIO] {
            let root = try temporaryDirectory()
            defer { try? FileManager.default.removeItem(at: root) }
            let userURL = root.appending(path: "snippets.json")
            let original = Data("old bytes".utf8)
            try original.write(to: userURL)
            var closeAttempts = 0

            XCTAssertThrowsError(
                try SnippetRepository.writeOwnerOnlyAtomically(
                    Data("new bytes".utf8),
                    to: userURL,
                    closeOperation: { descriptor in
                        closeAttempts += 1
                        _ = close(descriptor)
                        errno = closeError
                        return -1
                    }
                )
            )

            XCTAssertEqual(closeAttempts, 1)
            XCTAssertEqual(try Data(contentsOf: userURL), original)
            XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["snippets.json"])
        }
    }

    func testAtomicWriterRejectsDestinationChangedBeforePublication() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let userURL = root.appending(path: "snippets.json")

        XCTAssertThrowsError(
            try SnippetRepository.writeOwnerOnlyAtomically(
                Data("new bytes".utf8),
                to: userURL,
                beforePublication: {
                    XCTAssertEqual(mkfifo(userURL.path, 0o600), 0)
                }
            )
        ) {
            XCTAssertEqual($0 as? SnippetRepositoryError, .destinationIsNotRegularFile)
        }

        var info = stat()
        XCTAssertEqual(lstat(userURL.path, &info), 0)
        XCTAssertEqual(info.st_mode & S_IFMT, S_IFIFO)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["snippets.json"])
    }

    func testAtomicWriterLeavesOldFileAndCleansTemporaryFileWhenRenameFails() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let userURL = root.appending(path: "snippets.json")
        let original = Data("old committed bytes".utf8)
        try original.write(to: userURL)

        XCTAssertThrowsError(
            try SnippetRepository.writeOwnerOnlyAtomically(
                Data("new bytes".utf8),
                to: userURL,
                renameOperation: { _, _, _ in
                    errno = EIO
                    return -1
                }
            )
        )

        XCTAssertEqual(try Data(contentsOf: userURL), original)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), ["snippets.json"])
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "SnippetBarTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        // Owner-only whatever the umask (Ubuntu's default 002 would make it group-writable).
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        return url
    }
}
