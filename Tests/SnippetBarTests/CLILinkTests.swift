#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif
import XCTest
@testable import SnippetBar

/// The ~/.local/bin/snippet-bar link (#21), always in a temporary HOME with a
/// fake app bundle: never the user's home, link or defaults.
final class CLILinkTests: XCTestCase {
    private var root: URL!
    private var home: String!
    private var helper: String!
    private var memory: MemoryLinkMemory!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("CLILinkTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        home = root.appendingPathComponent("home").path
        try FileManager.default.createDirectory(atPath: home, withIntermediateDirectories: true)
        helper = try makeHelper(in: root.appendingPathComponent("Applications").path)
        memory = MemoryLinkMemory()
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: root)
    }

    /// `<folder>/Snippet Bar.app/Contents/Helpers/snippet-bar`, executable,
    /// with an Info.plist carrying `identifier` (nil: no Info.plist at all).
    private func makeHelper(in folder: String, app: String = "Snippet Bar.app",
                            identifier: String? = CLILink.bundleIdentifier) throws -> String {
        let contents = (folder as NSString).appendingPathComponent("\(app)/Contents")
        let helpers = (contents as NSString).appendingPathComponent("Helpers")
        try FileManager.default.createDirectory(atPath: helpers, withIntermediateDirectories: true)
        if let identifier {
            let plist = try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": identifier], format: .xml, options: 0)
            try plist.write(to: URL(fileURLWithPath: (contents as NSString).appendingPathComponent("Info.plist")))
        }
        let path = (helpers as NSString).appendingPathComponent("snippet-bar")
        try Data("#!/bin/sh\n".utf8).write(to: URL(fileURLWithPath: path))
        XCTAssertEqual(chmod(path, 0o755), 0)
        return path
    }

    private func link(helper: String? = nil, home: String? = nil) -> CLILink {
        CLILink(home: home ?? self.home, helperPath: helper ?? self.helper, memory: memory)
    }

    private var linkPath: String { (home as NSString).appendingPathComponent(".local/bin/snippet-bar") }
    private var binPath: String { (home as NSString).appendingPathComponent(".local/bin") }

    private func makeBin() throws {
        try FileManager.default.createDirectory(atPath: binPath, withIntermediateDirectories: true)
    }

    private func readLink() -> String? { try? FileManager.default.destinationOfSymbolicLink(atPath: linkPath) }

    private func inode(_ path: String) -> UInt64? {
        var info = stat()
        return lstat(path, &info) == 0 ? UInt64(info.st_ino) : nil
    }

    // MARK: Launch

    func testFreePathCreatesTheBinFolderAndLinksAtLaunch() throws {
        XCTAssertFalse(FileManager.default.fileExists(atPath: binPath))
        XCTAssertEqual(link().state(), .missing)
        XCTAssertEqual(link().ensureAtLaunch(), .linked)
        XCTAssertEqual(readLink(), helper)
        XCTAssertEqual(link().state(), .installed)
        var info = stat()
        XCTAssertEqual(stat(binPath, &info), 0)
        XCTAssertEqual(info.st_mode & 0o777, 0o755)
        XCTAssertEqual(link().ensureAtLaunch(), .alreadyLinked, "a second launch changes nothing")
    }

    func testOurLinkIsLeftAsIs() throws {
        try makeBin()
        XCTAssertEqual(symlink(helper, linkPath), 0)
        let before = inode(linkPath)
        XCTAssertEqual(link().ensureAtLaunch(), .alreadyLinked)
        XCTAssertEqual(inode(linkPath), before, "not recreated")
    }

    func testWorkingLinkToAnotherCopyIsLeftAloneAtLaunchButInstallRetargetsIt() throws {
        try makeBin()
        let other = try makeHelper(in: root.appendingPathComponent("Downloads").path, app: "Snippet Bar 2.app")
        XCTAssertEqual(symlink(other, linkPath), 0)
        XCTAssertEqual(link().state(), .otherCopy(target: other))
        XCTAssertEqual(link().ensureAtLaunch(), .leftAlone(.otherCopy(target: other)))
        XCTAssertEqual(readLink(), other)
        XCTAssertEqual(try link().install(), .installed)
        XCTAssertEqual(readLink(), helper)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: binPath)
        XCTAssertEqual(leftovers, ["snippet-bar"], "no temporary link left behind")
    }

    func testBrokenLinkOfOursIsReplacedAtLaunch() throws {
        try makeBin()
        let gone = root.appendingPathComponent("Gone/Snippet Bar.app/Contents/Helpers/snippet-bar").path
        XCTAssertEqual(symlink(gone, linkPath), 0)
        XCTAssertEqual(link().state(), .otherCopy(target: gone))
        XCTAssertEqual(link().ensureAtLaunch(), .linked)
        XCTAssertEqual(readLink(), helper)
    }

    func testRelativeLinkIntoTheAppCountsAsOurs() throws {
        try makeBin()
        let relative = "../../../Applications/Snippet Bar.app/Contents/Helpers/snippet-bar"
        XCTAssertEqual(symlink(relative, linkPath), 0)
        XCTAssertEqual(link().state(), .installed)
    }

    func testForeignFileIsNeverOverwrittenOrRemoved() throws {
        try makeBin()
        try Data("mine".utf8).write(to: URL(fileURLWithPath: linkPath))
        XCTAssertEqual(link().state(), .foreignFile)
        XCTAssertEqual(link().ensureAtLaunch(), .leftAlone(.foreignFile))
        XCTAssertThrowsError(try link().install()) { XCTAssertEqual(($0 as? CLILink.Failure)?.kind, .foreign) }
        XCTAssertThrowsError(try link().remove()) { XCTAssertEqual(($0 as? CLILink.Failure)?.kind, .foreign) }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: linkPath)), Data("mine".utf8))
        XCTAssertFalse(memory.removed(link: linkPath), "a refused remove remembers nothing")
    }

    func testForeignFolderIsLeftAlone() throws {
        try FileManager.default.createDirectory(atPath: linkPath, withIntermediateDirectories: true)
        XCTAssertEqual(link().ensureAtLaunch(), .leftAlone(.foreignFile))
        XCTAssertThrowsError(try link().install())
        var isDirectory: ObjCBool = false
        XCTAssertTrue(FileManager.default.fileExists(atPath: linkPath, isDirectory: &isDirectory) && isDirectory.boolValue)
    }

    func testForeignSymlinkIsNeverFollowedReplacedOrRemoved() throws {
        try makeBin()
        let target = root.appendingPathComponent("someone-elses-tool").path
        try Data("theirs".utf8).write(to: URL(fileURLWithPath: target))
        XCTAssertEqual(symlink(target, linkPath), 0)
        XCTAssertEqual(link().state(), .foreignLink(target: target))
        XCTAssertEqual(link().ensureAtLaunch(), .leftAlone(.foreignLink(target: target)))
        XCTAssertThrowsError(try link().install()) { XCTAssertEqual(($0 as? CLILink.Failure)?.kind, .foreign) }
        XCTAssertThrowsError(try link().remove()) { XCTAssertEqual(($0 as? CLILink.Failure)?.kind, .foreign) }
        XCTAssertEqual(readLink(), target)
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: target)), Data("theirs".utf8), "the target is untouched")
    }

    func testDanglingForeignSymlinkIsNotTreatedAsOurs() throws {
        try makeBin()
        XCTAssertEqual(symlink("/nonexistent/snippet-bar", linkPath), 0)
        XCTAssertEqual(link().ensureAtLaunch(), .leftAlone(.foreignLink(target: "/nonexistent/snippet-bar")))
        XCTAssertEqual(readLink(), "/nonexistent/snippet-bar")
    }

    // MARK: Other apps' helpers are not ours (launch, install and remove)

    /// A link that must survive launch, install and remove untouched.
    private func assertLeftAloneEverywhere(_ target: String, file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertEqual(link().state(), .foreignLink(target: target), file: file, line: line)
        XCTAssertEqual(link().ensureAtLaunch(), .leftAlone(.foreignLink(target: target)), "launch", file: file, line: line)
        XCTAssertThrowsError(try link().install(), "install", file: file, line: line) {
            XCTAssertEqual(($0 as? CLILink.Failure)?.kind, .foreign, file: file, line: line)
        }
        XCTAssertThrowsError(try link().remove(), "remove", file: file, line: line) {
            XCTAssertEqual(($0 as? CLILink.Failure)?.kind, .foreign, file: file, line: line)
        }
        XCTAssertEqual(readLink(), target, "the link is exactly as it was", file: file, line: line)
        XCTAssertFalse(memory.removed(link: linkPath), "a refused remove remembers nothing", file: file, line: line)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: binPath)) ?? [], ["snippet-bar"],
                       "no temporary link left behind", file: file, line: line)
    }

    func testDanglingLinkIntoAnUnrelatedAppIsLeftAloneOnAllPaths() throws {
        try makeBin()
        let target = root.appendingPathComponent("Gone/Unrelated.app/Contents/Helpers/snippet-bar").path
        XCTAssertEqual(symlink(target, linkPath), 0)
        assertLeftAloneEverywhere(target)
    }

    func testWorkingLinkIntoAnotherAppsHelperIsLeftAloneOnAllPaths() throws {
        try makeBin()
        // A real bundle with another identifier, and one with no Info.plist.
        let other = try makeHelper(in: root.appendingPathComponent("Other").path, app: "Other.app", identifier: "com.example.other")
        XCTAssertEqual(symlink(other, linkPath), 0)
        assertLeftAloneEverywhere(other)
        XCTAssertEqual(unlink(linkPath), 0)
        let bare = try makeHelper(in: root.appendingPathComponent("Bare").path, app: "Other.app", identifier: nil)
        XCTAssertEqual(symlink(bare, linkPath), 0)
        assertLeftAloneEverywhere(bare)
    }

    func testAnotherAppNamedLikeOursIsStillAnotherApp() throws {
        try makeBin()
        let impostor = try makeHelper(in: root.appendingPathComponent("Impostor").path, app: "Snippet Bar.app", identifier: "com.example.notours")
        XCTAssertEqual(symlink(impostor, linkPath), 0)
        assertLeftAloneEverywhere(impostor)
    }

    func testUnreadableInfoPlistIsNotOurs() throws {
        try makeBin()
        let bundle = try makeHelper(in: root.appendingPathComponent("Broken").path, app: "Snippet Bar.app", identifier: nil)
        let plist = (bundle as NSString).deletingLastPathComponent + "/../Info.plist"
        try Data("not a plist".utf8).write(to: URL(fileURLWithPath: plist))
        XCTAssertEqual(symlink(bundle, linkPath), 0)
        assertLeftAloneEverywhere(bundle)
    }

    func testRenamedSnippetBarIsRecognisedByItsIdentifier() throws {
        try makeBin()
        let renamed = try makeHelper(in: root.appendingPathComponent("Tools").path, app: "My Snippets.app")
        XCTAssertEqual(symlink(renamed, linkPath), 0)
        XCTAssertEqual(link().state(), .otherCopy(target: renamed))
        XCTAssertEqual(link().ensureAtLaunch(), .leftAlone(.otherCopy(target: renamed)), "a working copy stays")
        XCTAssertEqual(try link().install(), .installed)
        XCTAssertEqual(readLink(), helper)
    }

    func testRemovingALinkIntoASnippetBarCopyStillWorks() throws {
        try makeBin()
        let copy = try makeHelper(in: root.appendingPathComponent("Downloads").path, app: "Snippet Bar 2.app")
        XCTAssertEqual(symlink(copy, linkPath), 0)
        XCTAssertEqual(try link().remove(), .missing)
        XCTAssertTrue(memory.removed(link: linkPath))
    }

    func testBrokenLinkIntoARenamedOrDeletedSnippetBarIsRepairedAtLaunch() throws {
        try makeBin()
        for name in ["SnippetBar.app", "Snippet Bar copy.app", "Snippet Bar (1).app"] {
            let gone = root.appendingPathComponent("Gone/\(name)/Contents/Helpers/snippet-bar").path
            XCTAssertEqual(symlink(gone, linkPath), 0, name)
            XCTAssertEqual(link().ensureAtLaunch(), .linked, name)
            XCTAssertEqual(readLink(), helper, name)
            XCTAssertEqual(unlink(linkPath), 0)
        }
    }

    func testBundleIdentifierMatchesTheAppsInfoPlist() throws {
        // This file is Tests/SnippetBarTests/CLILinkTests.swift: Config/ is beside Tests/.
        let plist = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Config/Info.plist")
        let object = try PropertyListSerialization.propertyList(from: Data(contentsOf: plist), options: [], format: nil)
        XCTAssertEqual((object as? [String: Any])?["CFBundleIdentifier"] as? String, CLILink.bundleIdentifier)
    }

    // MARK: Removed by the user

    func testRemovalIsRememberedUntilReinstall() throws {
        XCTAssertEqual(link().ensureAtLaunch(), .linked)
        XCTAssertEqual(try link().remove(), .missing)
        XCTAssertNil(readLink())
        XCTAssertTrue(memory.removed(link: linkPath))
        XCTAssertEqual(link().ensureAtLaunch(), .keptRemoved, "a launch does not bring it back")
        XCTAssertNil(readLink())
        XCTAssertEqual(try link().install(), .installed)
        XCTAssertFalse(memory.removed(link: linkPath))
        XCTAssertEqual(link().ensureAtLaunch(), .alreadyLinked)
    }

    func testLinkDeletedByHandIsRecreated() throws {
        XCTAssertEqual(link().ensureAtLaunch(), .linked)
        XCTAssertEqual(unlink(linkPath), 0)
        XCTAssertEqual(link().ensureAtLaunch(), .linked, "only Remove is remembered")
    }

    func testRemovalIsRememberedPerLinkPath() throws {
        XCTAssertEqual(try link().remove(), .missing)
        let other = root.appendingPathComponent("other-home").path
        try FileManager.default.createDirectory(atPath: other, withIntermediateDirectories: true)
        XCTAssertEqual(link(home: other).ensureAtLaunch(), .linked, "a test HOME is not the real one")
        XCTAssertEqual(link().ensureAtLaunch(), .keptRemoved)
    }

    func testRemovingAnotherCopysLinkWorks() throws {
        try makeBin()
        let gone = "/gone/Snippet Bar.app/Contents/Helpers/snippet-bar"
        XCTAssertEqual(symlink(gone, linkPath), 0)
        XCTAssertEqual(try link().remove(), .missing)
    }

    // MARK: Failures never fail the launch

    func testNoHelperLinksNothing() {
        let missing = root.appendingPathComponent("dev/SnippetBar").path
        XCTAssertEqual(link(helper: missing).ensureAtLaunch(), .noHelper)
        XCTAssertFalse(FileManager.default.fileExists(atPath: binPath), "no folder created for a development build")
        XCTAssertThrowsError(try link(helper: missing).install()) { XCTAssertEqual(($0 as? CLILink.Failure)?.kind, .noHelper) }
    }

    func testBinThatIsAFileFailsQuietly() throws {
        try FileManager.default.createDirectory(atPath: (home as NSString).appendingPathComponent(".local"), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: URL(fileURLWithPath: binPath))
        guard case .failed = link().ensureAtLaunch() else { return XCTFail("expected .failed") }
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: binPath)), Data("x".utf8))
    }

    // MARK: Pieces

    func testPointsIntoApp() {
        XCTAssertTrue(CLILink.pointsIntoApp("/Applications/Snippet Bar.app/Contents/Helpers/snippet-bar", from: "/h/.local/bin"))
        XCTAssertTrue(CLILink.pointsIntoApp("/x/SnippetBar.app/Contents/Helpers/./snippet-bar", from: "/"))
        XCTAssertFalse(CLILink.pointsIntoApp("/usr/local/bin/snippet-bar", from: "/"))
        XCTAssertFalse(CLILink.pointsIntoApp("/x/Snippet Bar.app/Contents/MacOS/SnippetBar", from: "/"))
        XCTAssertFalse(CLILink.pointsIntoApp("/.app/Contents/Helpers/snippet-bar", from: "/"))
        XCTAssertFalse(CLILink.pointsIntoApp("/x/Snippet Bar.app/Contents/Helpers/snippet-bar/../../../../evil", from: "/"))
        // The bundle layout alone proves nothing: another app's helper is not ours.
        XCTAssertFalse(CLILink.pointsIntoApp("/Applications/Unrelated.app/Contents/Helpers/snippet-bar", from: "/"))
        XCTAssertFalse(CLILink.pointsIntoApp("/x/Other.app/Contents/Helpers/snippet-bar", from: "/"))
        XCTAssertFalse(CLILink.pointsIntoApp("/x/Snippet Barber.app/Contents/Helpers/snippet-bar", from: "/"))
    }

    func testSnippetBarNames() {
        for name in ["Snippet Bar.app", "SnippetBar.app", "Snippet Bar 2.app", "Snippet Bar copy.app", "Snippet Bar copy 2.app",
                     "SnippetBar (1).app"] {
            XCTAssertTrue(CLILink.isSnippetBarName(name), name)
        }
        for name in ["Unrelated.app", "Other.app", "Snippet.app", "Snippet Bars.app", "Snippet Bar Pro.app", "Snippet Bar.app.app.zip",
                     "snippet bar.app", "Snippet Bar", ".app", "Snippet Bar ().app"] {
            XCTAssertFalse(CLILink.isSnippetBarName(name), name)
        }
    }

    func testIsOnPath() {
        XCTAssertTrue(CLILink.isOnPath("/h/.local/bin", path: "/usr/bin:/h/.local/bin/:/bin"))
        XCTAssertTrue(CLILink.isOnPath("/h/.local/bin", path: "/h//.local/bin"))
        XCTAssertFalse(CLILink.isOnPath("/h/.local/bin", path: "/usr/bin::/bin"))
        XCTAssertFalse(CLILink.isOnPath("/h/.local/bin", path: nil))
    }

    func testProbeOutputIgnoresWhatStartupFilesPrint() {
        let output = "Welcome!\n\(CLILink.pathMarker)/fake\nnoise\n\(CLILink.pathMarker)/usr/bin:/h/.local/bin\n"
        XCTAssertEqual(CLILink.parseProbe(output), "/usr/bin:/h/.local/bin")
        XCTAssertNil(CLILink.parseProbe("no marker"))
    }

    func testHomeUsesAnAbsoluteHOME() {
        XCTAssertEqual(CLILink.home(environment: ["HOME": "/tmp/test-home"]), "/tmp/test-home")
        XCTAssertEqual(CLILink.home(environment: ["HOME": "relative"]), NSHomeDirectory())
        XCTAssertEqual(CLILink.helperPath(bundleURL: URL(fileURLWithPath: "/A/Snippet Bar.app")),
                       "/A/Snippet Bar.app/Contents/Helpers/snippet-bar")
    }

    #if os(macOS)
    func testDefaultsMemoryIsKeyedByLinkPath() throws {
        let (defaults, suite) = ThrowawayDefaults.make("CLILinkTests")
        defer { ThrowawayDefaults.remove(suite) }
        let memory = DefaultsCLILinkMemory(defaults: defaults)
        memory.setRemoved(true, link: "/a/.local/bin/snippet-bar")
        XCTAssertTrue(memory.removed(link: "/a/.local/bin/snippet-bar"))
        XCTAssertFalse(memory.removed(link: "/b/.local/bin/snippet-bar"))
        memory.setRemoved(false, link: "/a/.local/bin/snippet-bar")
        XCTAssertNil(defaults.object(forKey: DefaultsCLILinkMemory.key))
    }
    #endif

    // MARK: snippet-bar cli

    private func cli(path: String? = nil) throws -> SnippetCLI {
        let data = root.appendingPathComponent("data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let file = data.appendingPathComponent("snippets.json")
        let repository = SnippetRepository(userURL: file, defaultsURL: file, builtInDefaults: Data("{}".utf8))
        var cli = SnippetCLI(storage: RepositoryCLIStorage(repository: repository, attempts: 3, pause: { _ in }))
        cli.link = link()
        cli.environment = ["PATH": path ?? "/usr/bin:\(binPath)"]
        return cli
    }

    private func json(_ output: SnippetCLI.Output) throws -> [String: Any] {
        XCTAssertEqual(output.stderr, "")
        return try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any])
    }

    func testCLIStatusInstallRemove() throws {
        var output = try cli().run(["cli", "status", "--json"])
        var result = try XCTUnwrap(try json(output)["result"] as? [String: Any])
        XCTAssertEqual(result["state"] as? String, "missing")
        XCTAssertEqual(result["link"] as? String, linkPath)
        XCTAssertEqual(result["onPath"] as? Bool, true)

        output = try cli(path: "/usr/bin").run(["cli", "install", "--json"])
        result = try XCTUnwrap(try json(output)["result"] as? [String: Any])
        XCTAssertEqual(result["state"] as? String, "installed")
        XCTAssertEqual(result["onPath"] as? Bool, false)
        XCTAssertEqual(readLink(), helper)

        output = try cli().run(["cli", "remove"])
        XCTAssertEqual(output.exit, .ok)
        XCTAssertTrue(output.stdout.contains("removed by you"), output.stdout)
        XCTAssertNil(readLink())
        XCTAssertTrue(memory.removed(link: linkPath))

        output = try cli().run(["cli"])
        XCTAssertTrue(output.stdout.contains("removed by you"), "status is the default")
    }

    func testCLIRefusesForeignFile() throws {
        try makeBin()
        try Data("mine".utf8).write(to: URL(fileURLWithPath: linkPath))
        let output = try cli().run(["cli", "install", "--json"])
        XCTAssertEqual(output.exit, .refused)
        let error = try XCTUnwrap(try json(output)["error"] as? [String: Any])
        XCTAssertEqual(error["code"] as? String, "foreign_file")
        XCTAssertEqual(try Data(contentsOf: URL(fileURLWithPath: linkPath)), Data("mine".utf8))
    }

    func testCLIWithoutAnAppRefuses() throws {
        var subject = try cli()
        subject.link = nil
        let output = subject.run(["cli", "status", "--json"])
        XCTAssertEqual(output.exit, .refused)
        XCTAssertEqual((try json(output)["error"] as? [String: Any])?["code"] as? String, "no_app")
    }

    func testCLIUnknownSubcommand() throws {
        XCTAssertEqual(try cli().run(["cli", "fix"]).exit, .usage)
    }
}

final class MemoryLinkMemory: CLILinkMemory {
    private var paths: Set<String> = []
    func removed(link: String) -> Bool { paths.contains(link) }
    func setRemoved(_ removed: Bool, link: String) {
        if removed { paths.insert(link) } else { paths.remove(link) }
    }
}
