import Darwin
import Foundation
import XCTest
@testable import SnippetBar

@MainActor
final class SwitchSnippetTests: XCTestCase {
    private let sourceRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private var helper: URL {
        let swiftPM = sourceRoot.appending(path: ".build/debug/SnippetBar")
        return FileManager.default.isExecutableFile(atPath: swiftPM.path) ? swiftPM : sourceRoot.appending(path: ".build/out/Products/Debug/SnippetBar")
    }

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "SwitchTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return root
    }

    private func eventually(_ condition: () -> Bool, timeout: TimeInterval = 5) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    private func alive(_ pid: Int32) -> Bool {
        // A zombie no longer runs. Check the kernel's actual state, not Process.isRunning.
        var info = proc_bsdinfo()
        let count = proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdinfo>.size))
        return count > 0 && info.pbi_status != UInt32(SZOMB)
    }

    private func pid(_ file: URL) -> Int32? {
        (try? String(contentsOf: file, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// The supervisor launched the way `SwitchRunner` launches it: stdin is a
    /// lifetime pipe whose only write end the test holds.
    private func launchSupervisor(_ command: String) throws -> (process: Process, lifetime: FileHandle) {
        let process = Process()
        let pipe = Pipe()
        _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
        process.executableURL = helper
        process.arguments = ["--switch-runner", command]
        process.standardInput = pipe
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        pipe.fileHandleForReading.closeFile()
        return (process, pipe.fileHandleForWriting)
    }

    /// User + system CPU time the process has used, in seconds.
    private func cpuSeconds(_ pid: Int32) -> Double? {
        var info = proc_taskinfo()
        let size = Int32(MemoryLayout<proc_taskinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTASKINFO, 0, &info, size) == size else { return nil }
        // Mach time units (nanoseconds on Intel, ticks on Apple silicon).
        var timebase = mach_timebase_info_data_t()
        mach_timebase_info(&timebase)
        return Double(info.pti_total_user + info.pti_total_system) * Double(timebase.numer) / Double(timebase.denom) / 1e9
    }

    func testFormatRoundTripAndLegacyAndUnknownKind() throws {
        var document = try SnippetDocument.decode(Data(#"{"Old":{"Text":"unchanged","Paste":{"body":"hi","action":"paste"}}}"#.utf8))
        XCTAssertEqual(document.categories[0].snippets[0].kind, .text)
        try document.addSnippet(category: "Tools", name: "watch", body: "printf 'a b'; sleep 10", kind: .switch)
        document.switchMigrationCompleted = true
        XCTAssertEqual(try SnippetDocument.decode(document.encode()), document)
        XCTAssertThrowsError(try SnippetDocument.decode(Data(#"{"A":{"B":{"body":"sleep 10","kind":"future"}}}"#.utf8)))
        XCTAssertThrowsError(try SnippetDocument.decode(Data(#"{"A":{"B":{"body":"sudo sleep 10","kind":"switch"}}}"#.utf8)))
        XCTAssertThrowsError(try SnippetDocument.decode(Data(#"{"A":{"B":{"body":"sleep 10","kind":"switch","action":"paste"}}}"#.utf8)))
    }

    func testMigrationMetadataCannotConsumeLegacyCategoryAndRoundTripsCollision() throws {
        var document = try SnippetDocument.decode(Data(#"{"$snippetBar":{"switchMigration":"1"},"$snippetBar_":{"switchMigration":"my text"}}"#.utf8))
        XCTAssertFalse(document.switchMigrationCompleted)
        let categories = document.categories
        document.switchMigrationCompleted = true
        let decoded = try SnippetDocument.decode(document.encode())
        XCTAssertTrue(decoded.switchMigrationCompleted)
        XCTAssertEqual(decoded.categories, categories)
    }

    func testMaxThreeAcrossCategoriesAndEditingExisting() throws {
        var document = SnippetDocument(categories: [])
        for i in 1...3 { try document.addSnippet(category: "C\(i)", name: "switch", body: "sleep 10", kind: .switch) }
        let original = document
        XCTAssertThrowsError(try document.addSnippet(category: "D", name: "four", body: "sleep 10", kind: .switch)) { XCTAssertEqual($0 as? SnippetMutationError, .tooManySwitches) }
        XCTAssertEqual(document, original)
        try document.updateSnippet(category: "C1", originalName: "switch", newCategory: "C1", newName: "updated", body: "sleep 20", kind: .switch)
        XCTAssertEqual(document.switchCount, 3)
        try document.addSnippet(category: "D", name: "text", body: "plain text")
        XCTAssertThrowsError(try document.updateSnippet(category: "D", originalName: "text", newCategory: "D", newName: "text", body: "sleep 10", kind: .switch))
        XCTAssertThrowsError(try SnippetDocument.decode(Data(#"{"A":{"1":{"body":"sleep 1","kind":"switch"},"2":{"body":"sleep 1","kind":"switch"},"3":{"body":"sleep 1","kind":"switch"},"4":{"body":"sleep 1","kind":"switch"}}}"#.utf8)))
    }

    func testSudoRefusalAndTextStillAllowed() throws {
        var document = SnippetDocument(categories: [])
        for command in ["sudo sleep 1", " \n\tsudo -n whoami", "sudo"] {
            XCTAssertThrowsError(try document.addSnippet(category: "C", name: "switch", body: command, kind: .switch)) { XCTAssertEqual($0 as? SnippetMutationError, .adminSwitch) }
        }
        XCTAssertThrowsError(try document.addSnippet(category: "C", name: "nul", body: "sleep 10\0ignored", kind: .switch)) { XCTAssertEqual($0 as? SnippetMutationError, .invalidSwitchCommand) }
        try document.addSnippet(category: "C", name: "normal", body: "sudo whoami")
        XCTAssertThrowsError(try document.updateSnippet(category: "C", originalName: "normal", newCategory: "C", newName: "normal", body: "sudo whoami", kind: .switch))
        XCTAssertThrowsError(try document.addSnippet(category: "C", name: "switch", body: " \n ", kind: .switch))
    }

    func testStarterOnlyOnMissingFileAndMigrationOnce() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = SnippetRepository(userURL: root.appending(path: "snippets.json"), defaultsURL: sourceRoot.appending(path: "Sources/SnippetBar/Resources/snippets.json"))
        let starter = try repository.load()
        XCTAssertEqual(starter.switchCount, 1)
        XCTAssertTrue(starter.switchMigrationCompleted)
        XCTAssertEqual(starter.snippet(category: "Mac", name: "Keep Mac Awake")?.body, "caffeinate")
        XCTAssertGreaterThan(starter.categories.flatMap(\.snippets).count, 3)
        var existing = SnippetDocument(categories: [])
        try existing.addSnippet(category: "Custom", name: "mine", body: "keep me exactly")
        try repository.save(existing)
        let bytes = try Data(contentsOf: repository.userURL)
        XCTAssertEqual(try repository.load(), existing)
        XCTAssertEqual(try Data(contentsOf: repository.userURL), bytes, "repository loading never modifies existing data")
        let store = try SnippetStore(persistence: repository)
        try store.migrateSwitchesIfNeeded()
        XCTAssertTrue(store.flushPendingWrites())
        XCTAssertEqual(store.document.snippet(category: "Custom", name: "mine"), existing.categories[0].snippets[0])
        XCTAssertEqual(store.document.switchCount, 1)
        try store.deleteSnippet(category: "Mac", name: "Keep Mac Awake")
        XCTAssertTrue(store.flushPendingWrites())
        let relaunched = try SnippetStore(persistence: repository)
        try relaunched.migrateSwitchesIfNeeded()
        XCTAssertTrue(relaunched.flushPendingWrites())
        XCTAssertEqual(relaunched.document.switchCount, 0)
        XCTAssertTrue(relaunched.document.switchMigrationCompleted)
        XCTAssertEqual(try repository.load(), relaunched.document)
    }

    func testMigrationWithExistingSwitchDoesNotAppendAndNameCollisionDoesNotOverwrite() throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let repository = SnippetRepository(userURL: root.appending(path: "snippets.json"), defaultsURL: sourceRoot.appending(path: "Sources/SnippetBar/Resources/snippets.json"))
        var document = SnippetDocument(categories: [])
        try document.addSnippet(category: "Mac", name: "Keep Mac Awake", body: "my own text")
        try repository.save(document)
        var store = try SnippetStore(persistence: repository)
        try store.migrateSwitchesIfNeeded()
        XCTAssertTrue(store.flushPendingWrites())
        XCTAssertEqual(store.document.snippet(category: "Mac", name: "Keep Mac Awake")?.body, "my own text")
        XCTAssertEqual(store.document.snippet(category: "Mac 2", name: "Keep Mac Awake")?.kind, .switch)
        document = SnippetDocument(categories: [])
        try document.addSnippet(category: "Custom", name: "own switch", body: "sleep 10", kind: .switch)
        try repository.save(document)
        store = try SnippetStore(persistence: repository)
        try store.migrateSwitchesIfNeeded()
        XCTAssertTrue(store.flushPendingWrites())
        XCTAssertEqual(store.document.switchCount, 1)
        XCTAssertEqual(store.document.categories, document.categories)
    }

    func testRunnerStartStopOneInstanceAndRelaunchOff() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let pidFile = root.appending(path: "child.pid")
        let counter = root.appending(path: "launches")
        let runner = SwitchRunner(helperURL: helper)
        XCTAssertFalse(runner.isOn)
        XCTAssertEqual(runner.detail, "Off")
        let command = "echo $$ > '\(pidFile.path)'; echo start >> '\(counter.path)'; exec /bin/sleep 30"
        runner.set(true, command: command)
        runner.set(true, command: command)
        XCTAssertTrue(runner.isOn)
        XCTAssertTrue(runner.detail.hasPrefix("On since "))
        let ready = await eventually { self.pid(pidFile) != nil }
        XCTAssertTrue(ready)
        let child = try XCTUnwrap(pid(pidFile))
        defer { if alive(child) { kill(child, SIGKILL) } }
        XCTAssertTrue(alive(child))
        XCTAssertEqual(try String(contentsOf: counter, encoding: .utf8), "start\n")
        runner.stop()
        XCTAssertFalse(runner.isOn)
        let stopped = await eventually { !self.alive(child) }
        XCTAssertTrue(stopped)
        XCTAssertFalse(SwitchRunner(helperURL: helper).isOn)
    }

    func testEditingAndDeletingRunningSwitchStopBeforeDocumentChange() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let defaults = root.appending(path: "defaults.json")
        let pidFile = root.appending(path: "child.pid")
        let command = "echo $$ > '\(pidFile.path)'; exec /bin/sleep 30"
        var document = SnippetDocument(categories: [], switchMigrationCompleted: true)
        try document.addSnippet(category: "Test", name: "switch", body: command, kind: .switch)
        try document.encode().write(to: defaults)
        let controller = SwitchController(helperURL: helper)
        let model = AppModel(environment: ["SNIPPETBAR_DATA_DIRECTORY": root.appending(path: "data").path],
                             defaultsURL: defaults, actions: SnippetActions(observeWorkspace: false),
                             panelCloser: .inertForTests(), switches: controller)
        let store = try XCTUnwrap(model.store)
        let selection = Selection(category: "Test", name: "switch")
        let runner = controller.runner(for: selection)
        XCTAssertTrue(runner === controller.runner(for: selection))
        runner.set(true, command: command)
        let ready = await eventually { self.pid(pidFile) != nil }
        XCTAssertTrue(ready)
        let first = try XCTUnwrap(pid(pidFile))
        defer { if alive(first) { kill(first, SIGKILL) } }
        var stoppedBeforeChange = false
        store.onChange = { _ in stoppedBeforeChange = !runner.isOn }
        try store.updateSnippet(category: "Test", originalName: "switch", newCategory: "Test", newName: "switch", body: command + "; :", kind: .switch)
        XCTAssertTrue(stoppedBeforeChange)
        XCTAssertFalse(runner.isOn)
        let stopped = await eventually { !self.alive(first) }
        XCTAssertTrue(stopped)
        let drained = await eventually { !runner.isStopping }
        XCTAssertTrue(drained)
        try FileManager.default.removeItem(at: pidFile)
        runner.set(true, command: command)
        let readyAgain = await eventually { self.pid(pidFile) != nil }
        XCTAssertTrue(readyAgain)
        let second = try XCTUnwrap(pid(pidFile))
        defer { if alive(second) { kill(second, SIGKILL) } }
        stoppedBeforeChange = false
        try store.deleteSnippet(category: "Test", name: "switch")
        XCTAssertTrue(stoppedBeforeChange)
        XCTAssertFalse(runner.isOn)
        let deleted = await eventually { !self.alive(second) }
        XCTAssertTrue(deleted)
        XCTAssertTrue(model.flushPendingWrites())
        XCTAssertEqual(store.document.switchCount, 0)
    }

    /// #11 wiring: the saved list lives in the app's own data folder, editing
    /// a running switch clears it, and `resumeSwitches` turns saved ones back on.
    func testAppModelKeepsSwitchStateInItsDataFolderAndResumes() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let data = root.appending(path: "data")
        let defaults = root.appending(path: "defaults.json")
        let pidFile = root.appending(path: "child.pid")
        let command = "echo $$ > '\(pidFile.path)'; exec /bin/sleep 30"
        var document = SnippetDocument(categories: [], switchMigrationCompleted: true)
        try document.addSnippet(category: "Test", name: "switch", body: command, kind: .switch)
        try document.encode().write(to: defaults)
        let environment = ["SNIPPETBAR_DATA_DIRECTORY": data.path]
        let plain = AppModel(environment: environment, defaultsURL: defaults, actions: SnippetActions(observeWorkspace: false),
                             panelCloser: .inertForTests())
        XCTAssertEqual(plain.switches.resumeStore?.url.standardizedFileURL.path,
                       data.appending(path: "running-switches.json").standardizedFileURL.path)

        let store = SwitchResumeStore(directory: data)
        let controller = SwitchController(helperURL: helper, resumeStore: store)
        let model = AppModel(environment: environment, defaultsURL: defaults, actions: SnippetActions(observeWorkspace: false),
                             panelCloser: .inertForTests(), switches: controller)
        defer { controller.stopAllForQuit() }
        model.resumeSwitches()
        let selection = Selection(category: "Test", name: "switch")
        XCTAssertFalse(controller.runner(for: selection).isOn, "nothing saved: nothing starts")
        controller.runner(for: selection).set(true, command: command)
        XCTAssertEqual(store.load().map(\.fingerprint),
                       [SwitchResumeRecord.fingerprint(category: "Test", name: "switch", command: command)])
        let ready = await eventually { self.pid(pidFile) != nil }
        XCTAssertTrue(ready)
        let first = try XCTUnwrap(pid(pidFile))
        defer { if alive(first) { kill(first, SIGKILL) } }
        let edited = command + "; :"
        try XCTUnwrap(model.store).updateSnippet(category: "Test", originalName: "switch", newCategory: "Test", newName: "switch",
                                                 body: edited, kind: .switch)
        XCTAssertEqual(store.load(), [], "editing a running switch turns it off for good")
        let stopped = await eventually { !self.alive(first) }
        XCTAssertTrue(stopped)
        XCTAssertTrue(model.flushPendingWrites())

        // Next launch with the edited switch saved as on (as a quit leaves it).
        try FileManager.default.removeItem(at: pidFile)
        try store.save([SwitchResumeRecord(category: "Test", name: "switch", command: edited, supervisor: nil)])
        let relaunched = SwitchController(helperURL: helper, resumeStore: store)
        defer { relaunched.stopAllForQuit() }
        let next = AppModel(environment: environment, defaultsURL: defaults, actions: SnippetActions(observeWorkspace: false),
                            panelCloser: .inertForTests(), switches: relaunched)
        next.resumeSwitches()
        XCTAssertTrue(relaunched.runner(for: selection).isOn)
        let resumed = await eventually { self.pid(pidFile) != nil }
        XCTAssertTrue(resumed)
        let second = try XCTUnwrap(pid(pidFile))
        defer { if alive(second) { kill(second, SIGKILL) } }
        XCTAssertTrue(alive(second))
    }

    func testRunnerSelfExitAndFailureAndStaleStop() async throws {
        let runner = SwitchRunner(helperURL: helper)
        runner.set(true, command: "exit 1")
        let ended = await eventually { !runner.isOn }
        XCTAssertTrue(ended)
        XCTAssertEqual(runner.detail, "Stopped (exit 1)")
        runner.set(true, command: "exit 0")
        let endedAgain = await eventually { !runner.isOn }
        XCTAssertTrue(endedAgain)
        XCTAssertEqual(runner.detail, "Stopped (exit 0)")
        let missing = SwitchRunner(helperURL: URL(fileURLWithPath: "/nonexistent/SwitchHelper"))
        missing.set(true, command: "sleep 1")
        XCTAssertFalse(missing.isOn)
        XCTAssertTrue(missing.detail.hasPrefix("Could not start:"))
        runner.set(true, command: " sudo sleep 1")
        XCTAssertFalse(runner.isOn)
        XCTAssertTrue(runner.detail.contains("Admin commands"))
    }

    func testStopKillsTermIgnoringLeaderAndDescendant() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let leaderFile = root.appending(path: "leader.pid")
        let descendantFile = root.appending(path: "descendant.pid")
        let runner = SwitchRunner(helperURL: helper)
        // `wait` would return once TERM kills the background sleep, letting the
        // leader exit on its own; loop instead so the leader truly outlives TERM.
        runner.set(true, command: "trap '' TERM; echo $$ > '\(leaderFile.path)'; /bin/sleep 30 & echo $! > '\(descendantFile.path)'; while :; do /bin/sleep 0.1; done")
        let ready = await eventually { self.pid(descendantFile) != nil }
        XCTAssertTrue(ready)
        let leader = try XCTUnwrap(pid(leaderFile))
        let descendant = try XCTUnwrap(pid(descendantFile))
        defer { for p in [leader, descendant] where alive(p) { kill(p, SIGKILL) } }
        runner.stop()
        XCTAssertTrue(runner.isStopping)
        runner.set(true, command: "exit 99")
        XCTAssertFalse(runner.isOn, "re-enabling during teardown cannot overlap another command")
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(alive(leader), "TERM-ignoring leader gets a grace, not immediate KILL")
        let stopped = await eventually { !self.alive(leader) && !self.alive(descendant) }
        XCTAssertTrue(stopped, "SIGKILL must finish a TERM-ignoring group")
    }

    func testSelfExitCleansBackgroundDescendantAndReportsStatus() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let descendantFile = root.appending(path: "descendant.pid")
        let runner = SwitchRunner(helperURL: helper)
        runner.set(true, command: "/bin/sleep 30 & echo $! > '\(descendantFile.path)'; /bin/sleep 0.3; exit 7")
        let ready = await eventually { self.pid(descendantFile) != nil }
        XCTAssertTrue(ready)
        let descendant = try XCTUnwrap(pid(descendantFile))
        defer { if alive(descendant) { kill(descendant, SIGKILL) } }
        XCTAssertTrue(alive(descendant))
        let stopped = await eventually { !runner.isOn && !self.alive(descendant) }
        XCTAssertTrue(stopped)
        XCTAssertEqual(runner.detail, "Stopped (exit 7)")
    }

    func testRealOwnerSIGKILLCleansChildAndDescendant() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let leaderFile = root.appending(path: "leader.pid")
        let descendantFile = root.appending(path: "descendant.pid")
        let supervisorFile = root.appending(path: "supervisor.pid")
        // Only a disposable Python owner is killed, never XCTest or the installed app.
        let owner = Process()
        owner.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        owner.arguments = ["-c", """
        import os, subprocess, sys, time
        r, w = os.pipe()
        command = "trap '' TERM; echo $$ > '" + sys.argv[2] + "'; /bin/sleep 30 & echo $! > '" + sys.argv[3] + "'; wait"
        child = subprocess.Popen([sys.argv[1], '--switch-runner', command], stdin=r, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, close_fds=True)
        os.close(r)
        with open(sys.argv[4], 'w') as f: f.write(str(child.pid))
        time.sleep(30)
        """, helper.path, leaderFile.path, descendantFile.path, supervisorFile.path]
        owner.standardOutput = FileHandle.nullDevice
        owner.standardError = FileHandle.nullDevice
        try owner.run()
        defer { if owner.isRunning { owner.terminate(); owner.waitUntilExit() } }
        let ready = await eventually { self.pid(descendantFile) != nil && self.pid(supervisorFile) != nil }
        XCTAssertTrue(ready)
        let leader = try XCTUnwrap(pid(leaderFile))
        let descendant = try XCTUnwrap(pid(descendantFile))
        let supervisor = try XCTUnwrap(pid(supervisorFile))
        defer { for p in [leader, descendant, supervisor] where alive(p) { kill(p, SIGKILL) } }
        XCTAssertTrue(alive(leader))
        XCTAssertTrue(alive(descendant))
        kill(owner.processIdentifier, SIGKILL)
        owner.waitUntilExit()
        let stopped = await eventually { !self.alive(leader) && !self.alive(descendant) && !self.alive(supervisor) }
        XCTAssertTrue(stopped, "owner SIGKILL must stop both command and descendants without app cleanup")
    }

    // #14: the supervisor sleeps in one kevent wait instead of a 50 ms poll.
    // These launch it directly so they can time it and read its exit code.

    func testSupervisorEndsPromptlyWhenCommandExitsAndRemovesDescendant() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let descendantFile = root.appending(path: "descendant.pid")
        let started = Date()
        let (supervisor, lifetime) = try launchSupervisor("/bin/sleep 30 & echo $! > '\(descendantFile.path)'; exit 7")
        defer { if supervisor.isRunning { supervisor.terminate() } }
        let ended = await eventually { !supervisor.isRunning }
        let elapsed = Date().timeIntervalSince(started)
        withExtendedLifetime(lifetime) {}  // the pipe stayed open: the command's own exit ended it
        XCTAssertTrue(ended)
        guard ended else { return }
        XCTAssertEqual(supervisor.terminationStatus, 7)
        // The one-second grace after the command ends is unchanged; the exit
        // itself is seen at once (well within 0.5 s on top of the grace).
        XCTAssertGreaterThanOrEqual(elapsed, 0.9)
        XCTAssertLessThan(elapsed, 1.5)
        let descendant = try XCTUnwrap(pid(descendantFile))
        defer { if alive(descendant) { kill(descendant, SIGKILL) } }
        XCTAssertFalse(alive(descendant), "a background descendant in the group is removed")
    }

    func testSupervisorClosedLifetimeTermsThenKillsWholeGroup() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let leaderFile = root.appending(path: "leader.pid")
        let descendantFile = root.appending(path: "descendant.pid")
        let termFile = root.appending(path: "term")
        // The leader notes TERM and keeps going, so only KILL ends it.
        let (supervisor, lifetime) = try launchSupervisor(
            "trap 'echo term >> \"\(termFile.path)\"' TERM; echo $$ > '\(leaderFile.path)'; /bin/sleep 30 & echo $! > '\(descendantFile.path)'; while :; do /bin/sleep 0.1; done")
        defer { if supervisor.isRunning { supervisor.terminate() } }
        let ready = await eventually { self.pid(descendantFile) != nil }
        XCTAssertTrue(ready)
        let leader = try XCTUnwrap(pid(leaderFile))
        let descendant = try XCTUnwrap(pid(descendantFile))
        defer { for p in [leader, descendant] where alive(p) { kill(p, SIGKILL) } }
        let closed = Date()
        lifetime.closeFile()
        let ended = await eventually { !supervisor.isRunning }
        XCTAssertTrue(ended)
        guard ended else { return }
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(closed), 0.9, "TERM, then a one-second grace")
        XCTAssertEqual(supervisor.terminationStatus, 128 + SIGKILL)
        XCTAssertEqual(try? String(contentsOf: termFile, encoding: .utf8), "term\n")
        XCTAssertFalse(alive(leader))
        XCTAssertFalse(alive(descendant))
    }

    func testSupervisorReparentedWithLifetimeStillOpenStopsGroup() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let leaderFile = root.appending(path: "leader.pid")
        let descendantFile = root.appending(path: "descendant.pid")
        let supervisorFile = root.appending(path: "supervisor.pid")
        let holderFile = root.appending(path: "holder.pid")
        // A disposable Python owner; a separate `sleep` keeps the lifetime
        // pipe's write end open, so only the owner's exit can end the switch.
        let owner = Process()
        owner.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        owner.arguments = ["-c", """
        import os, subprocess, sys, time
        r, w = os.pipe()
        command = "trap '' TERM; echo $$ > '" + sys.argv[2] + "'; /bin/sleep 30 & echo $! > '" + sys.argv[3] + "'; wait"
        child = subprocess.Popen([sys.argv[1], '--switch-runner', command], stdin=r, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, close_fds=True)
        holder = subprocess.Popen(['/bin/sleep', '30'], stdin=w, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, close_fds=True)
        os.close(r)
        os.close(w)
        with open(sys.argv[5], 'w') as f: f.write(str(holder.pid))
        with open(sys.argv[4], 'w') as f: f.write(str(child.pid))
        time.sleep(30)
        """, helper.path, leaderFile.path, descendantFile.path, supervisorFile.path, holderFile.path]
        owner.standardOutput = FileHandle.nullDevice
        owner.standardError = FileHandle.nullDevice
        try owner.run()
        defer { if owner.isRunning { owner.terminate(); owner.waitUntilExit() } }
        let ready = await eventually { self.pid(descendantFile) != nil && self.pid(supervisorFile) != nil }
        XCTAssertTrue(ready)
        let leader = try XCTUnwrap(pid(leaderFile))
        let descendant = try XCTUnwrap(pid(descendantFile))
        let supervisor = try XCTUnwrap(pid(supervisorFile))
        let holder = try XCTUnwrap(pid(holderFile))
        defer { for p in [leader, descendant, supervisor, holder] where alive(p) { kill(p, SIGKILL) } }
        XCTAssertTrue(alive(leader))
        XCTAssertTrue(alive(holder))
        kill(owner.processIdentifier, SIGKILL)
        owner.waitUntilExit()
        let stopped = await eventually { !self.alive(leader) && !self.alive(descendant) && !self.alive(supervisor) }
        XCTAssertTrue(stopped, "the owner's exit alone ends the switch, even with the lifetime pipe still open")
        XCTAssertTrue(alive(holder), "the pipe stayed open throughout")
    }

    func testSupervisorUsesNoCPUWhileIdleAndIgnoresLifetimeBytes() async throws {
        let root = try fixture()
        defer { try? FileManager.default.removeItem(at: root) }
        let pidFile = root.appending(path: "child.pid")
        let (supervisor, lifetime) = try launchSupervisor("echo $$ > '\(pidFile.path)'; exec /bin/sleep 30")
        defer { if supervisor.isRunning { supervisor.terminate() } }
        let ready = await eventually { self.pid(pidFile) != nil }
        XCTAssertTrue(ready)
        let child = try XCTUnwrap(pid(pidFile))
        defer { if alive(child) { kill(child, SIGKILL) } }
        // Bytes on the lifetime pipe are read and ignored, as before; if they
        // were left unread the wait would spin and the CPU check would fail.
        lifetime.write(Data(repeating: 0x78, count: 200))
        try await Task.sleep(for: .milliseconds(300))
        let before = try XCTUnwrap(cpuSeconds(supervisor.processIdentifier))
        try await Task.sleep(for: .seconds(3))
        let after = try XCTUnwrap(cpuSeconds(supervisor.processIdentifier))
        XCTAssertTrue(supervisor.isRunning)
        XCTAssertTrue(alive(child))
        XCTAssertLessThan(after - before, 0.05, "an idle supervisor sleeps in kevent instead of polling")
        lifetime.closeFile()
        let ended = await eventually { !supervisor.isRunning }
        XCTAssertTrue(ended)
        guard ended else { return }
        XCTAssertEqual(supervisor.terminationStatus, 128 + SIGTERM)
        XCTAssertFalse(alive(child))
    }
}
