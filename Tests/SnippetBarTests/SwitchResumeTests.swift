import Darwin
import Foundation
import XCTest
@testable import SnippetBar

/// #11: a switch left on comes back after a quit, crash or update, once,
/// until the user turns it off. Real supervisor processes, disposable
/// fixture commands and a temporary folder only.
@MainActor
final class SwitchResumeTests: XCTestCase {
    private let sourceRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    private var helper: URL {
        let swiftPM = sourceRoot.appending(path: ".build/debug/SnippetBar")
        return FileManager.default.isExecutableFile(atPath: swiftPM.path) ? swiftPM : sourceRoot.appending(path: ".build/out/Products/Debug/SnippetBar")
    }

    private func fixture() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appending(path: "SwitchResumeTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        addTeardownBlock { try? FileManager.default.removeItem(at: root) }
        return root
    }

    private func eventually(_ condition: () -> Bool, timeout: TimeInterval = 6) async -> Bool {
        let end = Date().addingTimeInterval(timeout)
        while Date() < end {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return condition()
    }

    private func pid(_ file: URL) -> Int32? {
        (try? String(contentsOf: file, encoding: .utf8)).flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private func exists(_ pid: Int32) -> Bool { kill(pid, 0) == 0 || errno == EPERM }

    /// How many times the fixture command has started.
    private func starts(_ counter: URL) -> Int {
        ((try? String(contentsOf: counter, encoding: .utf8)) ?? "").split(separator: "\n").count
    }

    /// A command that records each start and its PID, then stays running.
    private func command(_ root: URL) -> String {
        "echo $$ > '\(root.appending(path: "child.pid").path)'; echo start >> '\(root.appending(path: "starts").path)'; exec /bin/sleep 30"
    }

    private func document(switches: [(category: String, name: String, body: String)], text: [(String, String)] = []) throws -> SnippetDocument {
        var document = SnippetDocument(categories: [], switchMigrationCompleted: true)
        for item in switches { try document.addSnippet(category: item.category, name: item.name, body: item.body, kind: .switch) }
        for (category, name) in text { try document.addSnippet(category: category, name: name, body: "plain text") }
        return document
    }

    /// Kills whatever the fixture command left behind, whatever the test did.
    private func reap(_ root: URL, _ controllers: [SwitchController]) {
        controllers.forEach { $0.stopAllForQuit() }
        if let child = pid(root.appending(path: "child.pid")), exists(child) { kill(child, SIGKILL) }
    }

    // MARK: Saved file

    func testStoreRoundTripsOwnerOnlyAndFailsClosed() throws {
        let root = try fixture()
        let store = SwitchResumeStore(directory: root)
        XCTAssertEqual(store.url.lastPathComponent, "running-switches.json")
        XCTAssertEqual(store.load(), [], "no file: nothing resumes")
        let records = [SwitchResumeRecord(category: "Mac", name: "Keep Mac Awake", command: "caffeinate", supervisor: 123),
                       SwitchResumeRecord(category: "Dev", name: "watch", command: "printf 'a b'; sleep 10", supervisor: nil)]
        try store.save(records)
        XCTAssertEqual(store.load(), records)
        let mode = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: store.url.path)[.posixPermissions] as? NSNumber)
        XCTAssertEqual(mode.intValue & 0o777, 0o600)
        try store.save([])
        XCTAssertEqual(store.load(), [])

        let fp = SwitchResumeRecord.fingerprint(category: "A", name: "B", command: "sleep 10")
        let valid = #"{"running":[{"fingerprint":"\#(fp)"}],"version":1}"#
        try Data(valid.utf8).write(to: store.url)
        XCTAssertEqual(store.load(), [SwitchResumeRecord(fingerprint: fp, supervisor: nil)])
        for bad in [#"{"running":[{"fingerprint":"\#(fp)"}],"version":2}"#,
                    #"{"running":[{"category":"A","name":"B","command":"sleep 10"}],"version":1}"#,
                    "not json", ""] {
            try Data(bad.utf8).write(to: store.url)
            XCTAssertEqual(store.load(), [], bad)
        }
        try Data((valid + String(repeating: " ", count: SwitchResumeStore.maximumBytes)).utf8).write(to: store.url)
        XCTAssertEqual(store.load(), [], "oversized")
        try FileManager.default.removeItem(at: store.url)
        let elsewhere = root.appending(path: "elsewhere.json")
        try Data(valid.utf8).write(to: elsewhere)
        try FileManager.default.createSymbolicLink(at: store.url, withDestinationURL: elsewhere)
        XCTAssertEqual(store.load(), [], "a symlink is never followed")
    }

    func testPlanResumesOnlyUnchangedSwitchesOnce() throws {
        let document = try document(switches: [("Mac", "Awake", "caffeinate"), ("Dev", "watch", "sleep 10")],
                                    text: [("Notes", "text")])
        let awake = SwitchResumeRecord(category: "Mac", name: "Awake", command: "caffeinate", supervisor: 1)
        let records = [
            awake,
            SwitchResumeRecord(category: "Dev", name: "watch", command: "sleep 99", supervisor: 2),   // command edited
            SwitchResumeRecord(category: "Notes", name: "text", command: "plain text", supervisor: 3), // not a switch
            SwitchResumeRecord(category: "Gone", name: "x", command: "sleep 10", supervisor: 4),     // deleted
            SwitchResumeRecord(category: "Mac", name: "Awake", command: "caffeinate", supervisor: 5), // duplicate
        ]
        let plan = SwitchResumePlan.resumable(records, in: document)
        XCTAssertEqual(plan.map(\.record), [awake])
        XCTAssertEqual(plan.map(\.selection), [Selection(category: "Mac", name: "Awake")])
        XCTAssertEqual(plan.map(\.command), ["caffeinate"])
        XCTAssertEqual(SwitchResumePlan.resumable([], in: document), [])
    }

    // MARK: What is saved

    func testStartStopSelfExitAndFailureUpdateTheSavedList() async throws {
        let root = try fixture()
        let store = SwitchResumeStore(directory: root)
        let controller = SwitchController(helperURL: helper, resumeStore: store)
        defer { reap(root, [controller]) }
        let selection = Selection(category: "Mac", name: "Awake")
        let runner = controller.runner(for: selection)
        let command = command(root)
        runner.set(true, command: command)
        XCTAssertTrue(runner.isOn)
        let saved = try XCTUnwrap(store.load().first)
        XCTAssertEqual(store.load().count, 1)
        XCTAssertEqual(saved.fingerprint, SwitchResumeRecord.fingerprint(category: "Mac", name: "Awake", command: command))
        XCTAssertGreaterThan(saved.supervisor ?? 0, 0)
        runner.stop()
        XCTAssertEqual(store.load(), [], "turning a switch off is remembered at once")
        let drained = await eventually { !runner.isStopping }
        XCTAssertTrue(drained)

        let exits = controller.runner(for: Selection(category: "Dev", name: "exits"))
        exits.set(true, command: "/bin/sleep 0.3; exit 3")
        XCTAssertEqual(store.load().count, 1)
        let ended = await eventually { !exits.isOn }
        XCTAssertTrue(ended)
        XCTAssertEqual(exits.detail, "Stopped (exit 3)")
        XCTAssertEqual(store.load(), [], "a command that ends by itself is off and stays off")

        let refused = controller.runner(for: Selection(category: "Dev", name: "admin"))
        refused.set(true, command: "sudo sleep 10")
        XCTAssertFalse(refused.isOn)
        XCTAssertEqual(store.load(), [])
        let missing = SwitchController(helperURL: URL(fileURLWithPath: "/nonexistent/SwitchHelper"), resumeStore: store)
        missing.runner(for: selection).set(true, command: "sleep 10")
        XCTAssertEqual(store.load(), [], "a switch that could not start is not saved as on")

        // A saved switch that cannot start again at launch shows why and is dropped.
        try store.save([SwitchResumeRecord(category: "Mac", name: "Awake", command: "sleep 10", supervisor: nil)])
        let relaunched = SwitchController(helperURL: URL(fileURLWithPath: "/nonexistent/SwitchHelper"), resumeStore: store)
        relaunched.resume(in: try document(switches: [("Mac", "Awake", "sleep 10")]))
        XCTAssertFalse(relaunched.runner(for: selection).isOn)
        XCTAssertTrue(relaunched.runner(for: selection).detail.hasPrefix("Could not start:"))
        XCTAssertEqual(store.load(), [], "not retried on every launch once it failed")
    }

    // MARK: Relaunch

    func testQuitKeepsSwitchOnAndRelaunchStartsItOnceShownAsOn() async throws {
        let root = try fixture()
        let pidFile = root.appending(path: "child.pid")
        let counter = root.appending(path: "starts")
        let command = command(root)
        let document = try document(switches: [("Mac", "Awake", command)])
        let selection = Selection(category: "Mac", name: "Awake")

        let first = SwitchController(helperURL: helper, resumeStore: SwitchResumeStore(directory: root))
        defer { reap(root, [first]) }
        first.runner(for: selection).set(true, command: command)
        let ready = await eventually { self.pid(pidFile) != nil }
        XCTAssertTrue(ready)
        let firstChild = try XCTUnwrap(pid(pidFile))
        let firstSupervisor = try XCTUnwrap(SwitchResumeStore(directory: root).load().first?.supervisor)

        // Quit (menu, update): commands stop, the saved list stays.
        first.stopAllForQuit()
        XCTAssertEqual(SwitchResumeStore(directory: root).load().map(\.fingerprint),
                       [SwitchResumeRecord.fingerprint(category: "Mac", name: "Awake", command: command)])
        let stopped = await eventually { !self.exists(firstChild) }
        XCTAssertTrue(stopped, "quitting still stops the command")
        try FileManager.default.removeItem(at: pidFile)

        // Relaunch: a new controller reading the same folder. Resuming twice
        // (or the UI asking for the runner first) still starts it once.
        let second = SwitchController(helperURL: helper, resumeStore: SwitchResumeStore(directory: root))
        defer { reap(root, [second]) }
        _ = second.runner(for: selection)
        second.resume(in: document)
        second.resume(in: document)
        let runner = second.runner(for: selection)
        XCTAssertTrue(runner.isOn, "shown as on right away")
        let resumed = await eventually { self.pid(pidFile) != nil }
        XCTAssertTrue(resumed)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(starts(counter), 2, "one start per launch, no duplicate")
        XCTAssertTrue(runner.isOn)
        XCTAssertFalse(runner.isResuming)
        let saved = try XCTUnwrap(SwitchResumeStore(directory: root).load().first)
        XCTAssertEqual(saved.fingerprint, SwitchResumeRecord.fingerprint(category: "Mac", name: "Awake", command: command))
        XCTAssertNotEqual(saved.supervisor, firstSupervisor, "the saved supervisor is the new one")

        // The user turns it off: the next launch leaves it off.
        runner.stop()
        let secondChild = try XCTUnwrap(pid(pidFile))
        let off = await eventually { !self.exists(secondChild) }
        XCTAssertTrue(off)
        let third = SwitchController(helperURL: helper, resumeStore: SwitchResumeStore(directory: root))
        defer { reap(root, [third]) }
        third.resume(in: document)
        XCTAssertFalse(third.runner(for: selection).isOn)
        try await Task.sleep(for: .milliseconds(500))
        XCTAssertEqual(starts(counter), 2, "a stopped switch stays stopped")
    }

    func testCrashLeavesSwitchOnAndEditedOrDeletedSwitchesDoNotResume() async throws {
        let root = try fixture()
        let counter = root.appending(path: "starts")
        let command = command(root)
        let store = SwitchResumeStore(directory: root)
        // As left by a crash: the saved list was never cleared.
        try store.save([SwitchResumeRecord(category: "Mac", name: "Awake", command: command, supervisor: nil),
                        SwitchResumeRecord(category: "Dev", name: "edited", command: "sleep 10", supervisor: nil),
                        SwitchResumeRecord(category: "Dev", name: "deleted", command: "sleep 10", supervisor: nil)])
        let document = try document(switches: [("Mac", "Awake", command), ("Dev", "edited", "sleep 20")])
        let controller = SwitchController(helperURL: helper, resumeStore: store)
        defer { reap(root, [controller]) }
        controller.resume(in: document)
        XCTAssertTrue(controller.runner(for: Selection(category: "Mac", name: "Awake")).isOn)
        XCTAssertFalse(controller.runner(for: Selection(category: "Dev", name: "edited")).isOn,
                       "a switch whose command changed while Snippet Bar was closed is not run")
        XCTAssertNil(controller.runners[Selection(category: "Dev", name: "deleted")])
        XCTAssertEqual(store.load().map(\.fingerprint),
                       [SwitchResumeRecord.fingerprint(category: "Mac", name: "Awake", command: command)],
                       "records that no longer match are dropped")
        let started = await eventually { self.starts(counter) == 1 }
        XCTAssertTrue(started)
    }

    func testResumeWaitsForThePreviousCopyAndCanBeTurnedOff() async throws {
        let root = try fixture()
        let counter = root.appending(path: "starts")
        let command = command(root)
        let document = try document(switches: [("Mac", "Awake", command)])
        let selection = Selection(category: "Mac", name: "Awake")
        let previous = AliveFlag(true)
        let store = SwitchResumeStore(directory: root)
        try store.save([SwitchResumeRecord(category: "Mac", name: "Awake", command: command, supervisor: 4_000_000)])

        // The old supervisor is still finishing: shown on, not started yet.
        let waiting = SwitchController(helperURL: helper, resumeStore: store)
        defer { reap(root, [waiting]) }
        waiting.resume(in: document, isAlive: { _ in previous.value })
        let runner = waiting.runner(for: selection)
        XCTAssertTrue(runner.isOn)
        XCTAssertTrue(runner.isResuming)
        runner.set(true, command: command)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(starts(counter), 0, "never overlaps the previous copy")
        XCTAssertEqual(store.load().first?.supervisor, 4_000_000, "still saved while waiting")
        previous.value = false
        let started = await eventually { self.starts(counter) == 1 && !runner.isResuming }
        XCTAssertTrue(started)
        XCTAssertTrue(runner.isOn)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(starts(counter), 1)
        runner.stop()
        let drained = await eventually { !runner.isStopping }
        XCTAssertTrue(drained)

        // Turned off while waiting: it never starts and stays off.
        previous.value = true
        try store.save([SwitchResumeRecord(category: "Mac", name: "Awake", command: command, supervisor: 4_000_000)])
        let cancelled = SwitchController(helperURL: helper, resumeStore: store)
        defer { reap(root, [cancelled]) }
        cancelled.resume(in: document, isAlive: { _ in previous.value })
        cancelled.runner(for: selection).toggle(command: command)
        XCTAssertFalse(cancelled.runner(for: selection).isOn)
        XCTAssertEqual(store.load(), [])
        previous.value = false
        try await Task.sleep(for: .milliseconds(400))
        XCTAssertEqual(starts(counter), 1, "turned off while resuming: not started")

        // A previous copy that never goes away is never overlapped, not even
        // after the wait: the switch stays on with a waiting message, nothing
        // starts, and turning it off cancels. Once the copy ends it starts.
        previous.value = true
        try store.save([SwitchResumeRecord(category: "Mac", name: "Awake", command: command, supervisor: 4_000_000)])
        let stuck = SwitchController(helperURL: helper, resumeStore: store)
        defer { reap(root, [stuck]) }
        stuck.resume(in: document, wait: .milliseconds(200), isAlive: { _ in previous.value })
        let stuckRunner = stuck.runner(for: selection)
        let warned = await eventually { stuckRunner.detail == "Waiting for the previous copy to finish" }
        XCTAssertTrue(warned, "after the wait the switch says why it is not running yet")
        try await Task.sleep(for: .milliseconds(1_500))
        XCTAssertEqual(starts(counter), 1, "no second command while the previous copy is alive, past the deadline")
        XCTAssertTrue(stuckRunner.isOn)
        XCTAssertTrue(stuckRunner.isResuming)
        XCTAssertEqual(store.load().first?.supervisor, 4_000_000, "still saved while waiting")
        stuckRunner.set(true, command: command)
        XCTAssertEqual(starts(counter), 1, "start is refused while the resume is pending")

        previous.value = false
        let late = await eventually { self.starts(counter) == 2 && !stuckRunner.isResuming }
        XCTAssertTrue(late, "starts once the previous copy has actually ended")
        XCTAssertTrue(stuckRunner.isOn)
        XCTAssertTrue(stuckRunner.detail.hasPrefix("On since"))
        stuckRunner.stop()
        let drainedStuck = await eventually { !stuckRunner.isStopping }
        XCTAssertTrue(drainedStuck)

        // Turned off after the wait ran out: it never starts, even when the copy ends.
        previous.value = true
        try store.save([SwitchResumeRecord(category: "Mac", name: "Awake", command: command, supervisor: 4_000_000)])
        let offLate = SwitchController(helperURL: helper, resumeStore: store)
        defer { reap(root, [offLate]) }
        offLate.resume(in: document, wait: .milliseconds(100), isAlive: { _ in previous.value })
        let offRunner = offLate.runner(for: selection)
        let warnedAgain = await eventually { offRunner.detail == "Waiting for the previous copy to finish" }
        XCTAssertTrue(warnedAgain)
        offRunner.toggle(command: command)
        XCTAssertFalse(offRunner.isOn)
        XCTAssertFalse(offRunner.isResuming)
        XCTAssertEqual(offRunner.detail, "Off")
        XCTAssertEqual(store.load(), [])
        previous.value = false
        try await Task.sleep(for: .milliseconds(1_500))
        XCTAssertEqual(starts(counter), 2, "turned off while waiting past the deadline: never started")
    }

    /// The overlap that review pass 1 reproduced: the old supervisor is really
    /// alive (suspended, so it cannot finish) past the wait. Real process, real
    /// saved PID, the default liveness check; nothing is signalled but our own
    /// fixture.
    func testSuspendedPreviousSupervisorIsNeverOverlappedPastTheWait() async throws {
        let root = try fixture()
        let pidFile = root.appending(path: "child.pid")
        let counter = root.appending(path: "starts")
        let command = command(root)
        let document = try document(switches: [("Mac", "Awake", command)])
        let selection = Selection(category: "Mac", name: "Awake")

        let first = SwitchController(helperURL: helper, resumeStore: SwitchResumeStore(directory: root))
        defer { reap(root, [first]) }
        first.runner(for: selection).set(true, command: command)
        let ready = await eventually { self.pid(pidFile) != nil }
        XCTAssertTrue(ready)
        let supervisor = try XCTUnwrap(SwitchResumeStore(directory: root).load().first?.supervisor)
        kill(supervisor, SIGSTOP)
        // Only SIGCONT on cleanup: it lets our own fixture supervisor finish
        // and cannot harm anything if the PID has since been reused.
        defer { kill(supervisor, SIGCONT) }
        first.stopAllForQuit()

        let second = SwitchController(helperURL: helper, resumeStore: SwitchResumeStore(directory: root))
        defer { reap(root, [second]) }
        second.resume(in: document, wait: .milliseconds(300))
        let runner = second.runner(for: selection)
        let warned = await eventually { runner.detail == "Waiting for the previous copy to finish" }
        XCTAssertTrue(warned)
        try await Task.sleep(for: .milliseconds(1_500))
        XCTAssertEqual(starts(counter), 1, "the suspended previous supervisor is still alive: nothing new starts")
        XCTAssertTrue(exists(supervisor))
        XCTAssertTrue(runner.isOn)

        // Review pass 2: Off then On again while it is still alive must wait
        // again, never start a second live command.
        runner.set(false, command: command)
        XCTAssertFalse(runner.isOn)
        runner.set(true, command: command)
        XCTAssertTrue(runner.isOn)
        XCTAssertTrue(runner.isResuming)
        try await Task.sleep(for: .milliseconds(1_000))
        XCTAssertEqual(starts(counter), 1, "Off→On while the previous supervisor is alive: nothing new starts")
        XCTAssertTrue(exists(supervisor))

        kill(supervisor, SIGCONT)   // lets the old supervisor finish on its own
        let started = await eventually { self.starts(counter) == 2 && !runner.isResuming }
        XCTAssertTrue(started, "starts once the old supervisor has ended")
        XCTAssertTrue(runner.isOn)
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(starts(counter), 2, "started once")
    }

    /// Review pass 2: turning a waiting switch off and on again, before or
    /// after the wait ran out, keeps waiting for the previous copy; it is
    /// saved as on meanwhile, and starts exactly once when that copy ends.
    /// Once the previous copy has ended, Off→On starts at once as usual.
    func testOffOnWhileWaitingStillWaitsForThePreviousCopy() async throws {
        let root = try fixture()
        let counter = root.appending(path: "starts")
        let command = command(root)
        let document = try document(switches: [("Mac", "Awake", command)])
        let selection = Selection(category: "Mac", name: "Awake")
        let previous = AliveFlag(true)
        let store = SwitchResumeStore(directory: root)
        let fingerprint = SwitchResumeRecord.fingerprint(category: "Mac", name: "Awake", command: command)

        for wait in [Duration.seconds(30), .milliseconds(100)] {   // before / after the deadline
            previous.value = true
            try store.save([SwitchResumeRecord(category: "Mac", name: "Awake", command: command, supervisor: 4_000_000)])
            let before = starts(counter)
            let controller = SwitchController(helperURL: helper, resumeStore: store)
            defer { reap(root, [controller]) }
            controller.resume(in: document, wait: wait, isAlive: { _ in previous.value })
            let runner = controller.runner(for: selection)
            if wait < .seconds(1) {
                let warned = await eventually { runner.detail == "Waiting for the previous copy to finish" }
                XCTAssertTrue(warned)
            }
            for _ in 0..<2 {
                runner.toggle(command: command)
                XCTAssertFalse(runner.isOn)
                XCTAssertEqual(store.load(), [])
                runner.toggle(command: command)
                XCTAssertTrue(runner.isOn)
                XCTAssertTrue(runner.isResuming)
                XCTAssertEqual(store.load().map(\.fingerprint), [fingerprint], "saved as on while waiting")
                XCTAssertEqual(store.load().first?.supervisor, 4_000_000)
            }
            try await Task.sleep(for: .milliseconds(400))
            XCTAssertEqual(starts(counter), before, "Off→On never starts alongside the previous copy")
            previous.value = false
            let started = await eventually { self.starts(counter) == before + 1 && !runner.isResuming }
            XCTAssertTrue(started)
            try await Task.sleep(for: .milliseconds(300))
            XCTAssertEqual(starts(counter), before + 1, "exactly once")
            XCTAssertNotEqual(store.load().first?.supervisor, 4_000_000, "the saved supervisor is the new one")

            // The previous copy is gone: a normal Off→On starts once the
            // switch's own command has drained, without any waiting state.
            runner.stop()
            let drained = await eventually { !runner.isStopping }
            XCTAssertTrue(drained)
            runner.set(true, command: command)
            XCTAssertFalse(runner.isResuming)
            let again = await eventually { self.starts(counter) == before + 2 }
            XCTAssertTrue(again)
            controller.stopAllForQuit()
            let child = pid(root.appending(path: "child.pid"))
            let quiet = await eventually { child.map { !self.exists($0) } ?? true }
            XCTAssertTrue(quiet)
        }
    }

    // MARK: Saved file size

    func testSHA256MatchesPublishedVectors() {
        XCTAssertEqual(SHA256Hash.hex([]), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        XCTAssertEqual(SHA256Hash.hex(Array("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(SHA256Hash.hex(Array("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq".utf8)),
                       "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1")
        XCTAssertEqual(SHA256Hash.hex(Array(repeating: UInt8(ascii: "a"), count: 1_000_000)),
                       "cdc76e5c9914fb9281a1c7e284d73e67f1809a48a497200e046d39ccc7112cd0")
    }

    func testFingerprintSeparatesFieldsAndLargeCommandRoundTrips() throws {
        let a = SwitchResumeRecord.fingerprint(category: "ab", name: "c", command: "d")
        XCTAssertNotEqual(a, SwitchResumeRecord.fingerprint(category: "a", name: "bc", command: "d"))
        XCTAssertNotEqual(a, SwitchResumeRecord.fingerprint(category: "ab", name: "cd", command: ""))
        XCTAssertEqual(a.count, 64)

        // A valid command plus 66,000 comment characters makes a document
        // larger than the old 64 KiB resume limit. It must save, load, resume.
        let root = try fixture()
        let store = SwitchResumeStore(directory: root)
        let big = "sleep 30 #" + String(repeating: "x", count: 66_000)
        let document = try document(switches: [("Mac", "Awake", big)])
        XCTAssertGreaterThan(try document.encode().count, SwitchResumeStore.maximumBytes)
        try store.save([SwitchResumeRecord(category: "Mac", name: "Awake", command: big, supervisor: 7)])
        XCTAssertEqual(store.load().count, 1)
        XCTAssertEqual(SwitchResumePlan.resumable(store.load(), in: document).map(\.command), [big])
        XCTAssertLessThan(try Data(contentsOf: store.url).count, 1_024, "the file does not grow with the command")
    }

    func testThreeLargeEscapedSwitchesTogetherRoundTripAndOthersSurviveAnEdit() throws {
        let root = try fixture()
        let store = SwitchResumeStore(directory: root)
        // Worst-case text for JSON escaping: quotes, backslashes, slashes, newlines,
        // control characters, non-ASCII and emoji, past 64 KiB each.
        let odd = "\"\\/\n\t\u{1}\u{1f}é日本😀"
        let commands = (0..<3).map { "echo \($0) # " + String(repeating: odd, count: 20_000) }
        let items = commands.enumerated().map {
            (category: "Dev \"\($0.offset)\"", name: "s\($0.offset)\n/\\", body: $0.element)
        }
        let document = try document(switches: items)
        XCTAssertGreaterThan(try document.encode().count, 3 * SwitchResumeStore.maximumBytes)
        let records = items.enumerated().map {
            SwitchResumeRecord(category: $0.element.category, name: $0.element.name, command: $0.element.body, supervisor: Int32(100 + $0.offset))
        }
        try store.save(records)
        XCTAssertEqual(Set(store.load()), Set(records), "all three combined records survive")
        XCTAssertEqual(SwitchResumePlan.resumable(store.load(), in: document).map(\.command), commands)
        XCTAssertLessThan(try Data(contentsOf: store.url).count, 2_048)

        // One of the three edited: only it drops; the other two still resume.
        var edited = document
        try edited.updateSnippet(category: items[1].category, originalName: items[1].name, newCategory: items[1].category,
                                 newName: items[1].name, body: commands[1] + " ;", kind: .switch)
        XCTAssertEqual(SwitchResumePlan.resumable(store.load(), in: edited).map(\.command), [commands[0], commands[2]])
    }

    func testSaveRefusesWhatLoadWouldRefuse() throws {
        let root = try fixture()
        let store = SwitchResumeStore(directory: root)
        let records = (0..<2_000).map { SwitchResumeRecord(fingerprint: String(repeating: "a", count: 64), supervisor: Int32($0)) }
        XCTAssertThrowsError(try store.save(records))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.url.path))
    }

    func testWithoutStoreNothingIsSavedOrResumed() async throws {
        let root = try fixture()
        let command = command(root)
        let controller = SwitchController(helperURL: helper)
        defer { reap(root, [controller]) }
        controller.resume(in: try document(switches: [("Mac", "Awake", command)]))
        XCTAssertTrue(controller.runners.isEmpty)
        controller.runner(for: Selection(category: "Mac", name: "Awake")).set(true, command: command)
        let started = await eventually { self.starts(root.appending(path: "starts")) == 1 }
        XCTAssertTrue(started)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appending(path: SwitchResumeStore.fileName).path))
    }
}

/// The previous supervisor's liveness, flipped by the test.
private final class AliveFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Bool
    init(_ value: Bool) { stored = value }
    var value: Bool {
        get { lock.lock(); defer { lock.unlock() }; return stored }
        set { lock.lock(); stored = newValue; lock.unlock() }
    }
}
