import CSnippetBarLinux
import Foundation
import Glibc
import XCTest
@testable import SnippetBar

/// Switch supervisor lifetime on Linux, through the real `snippet-bar`
/// executable (build it first: `swift build && swift test`). Every command is
/// a disposable `sleep` that reports its PIDs into a private temp folder;
/// tearDown stops anything still running for that folder only.
final class LinuxSwitchTests: XCTestCase {
    private var root: URL!
    private var data: URL!
    private var helper: String!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appending(path: "LinuxSwitchTests-\(UUID().uuidString)")
        data = root.appending(path: "data")
        try FileManager.default.createDirectory(at: data, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let runner = URL(fileURLWithPath: CommandLine.arguments[0]).deletingLastPathComponent()
        let candidates = [runner.appending(path: "snippet-bar").path,
                          URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
                              .deletingLastPathComponent().deletingLastPathComponent().appending(path: ".build/debug/snippet-bar").path]
        helper = try XCTUnwrap(candidates.first { FileManager.default.isExecutableFile(atPath: $0) },
                               "Build the executable first: swift build && swift test")
    }

    override func tearDown() {
        // Anything still running for this test's folder: supervisors first (their
        // groups follow), then any leftover group a killed supervisor left.
        for pid in Self.processes(matching: data.path) { kill(pid, SIGKILL) }
        for file in ["leader", "background"] {
            if let pid = pid(file) { kill(-pid, SIGKILL); kill(pid, SIGKILL) }
        }
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: Helpers

    @discardableResult
    private func sb(_ arguments: [String]) throws -> (status: Int32, stdout: String) {
        let process = command(arguments)
        let out = Pipe()
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        try process.run()
        let stdout = out.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: stdout, as: UTF8.self))
    }

    private func command(_ arguments: [String]) -> Process {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: helper)
        process.arguments = arguments
        process.environment = ["SNIPPETBAR_DATA_DIRECTORY": data.path, "PATH": "/usr/bin:/bin", "HOME": root.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        return process
    }

    private func switchRow(_ category: String = "Linux", _ name: String = "Sleeper") throws -> [String: Any] {
        let output = try sb(["--json", "switch", "status", category, name])
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(output.stdout.utf8)) as? [String: Any])
        return try XCTUnwrap((object["result"] as? [String: Any])?["switch"] as? [String: Any], output.stdout)
    }

    private func supervisor() throws -> Int32? { (try switchRow()["supervisor"] as? Int).map(Int32.init) }

    /// A switch whose leader and one background process write their PIDs.
    @discardableResult
    private func addSleeper(_ command: String? = nil) throws -> String {
        let leader = root.appending(path: "leader").path
        let background = root.appending(path: "background").path
        let body = command ?? "echo $$ > '\(leader)'; sleep 300 & echo $! > '\(background)'; wait"
        XCTAssertEqual(try sb(["add", "Linux", "Sleeper", "--kind", "switch", "--body", body]).status, 0)
        return body
    }

    /// Supervisors (not their guardians) running for this test's folder.
    private func supervisors() -> [Int32] {
        Self.processes(matching: data.path).filter { pid in
            LinuxSwitches.readProcFile("/proc/\(pid)/cmdline").map { String(decoding: $0, as: UTF8.self).contains(LinuxSwitchSupervisor.flag) } ?? false
        }
    }

    private func removePIDFiles() {
        for file in ["leader", "background"] { try? FileManager.default.removeItem(at: root.appending(path: file)) }
    }

    private func pid(_ file: String) -> Int32? {
        (try? String(contentsOf: root.appending(path: file), encoding: .utf8))
            .flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    private func waitForPID(_ file: String) throws -> Int32 {
        try waitUntil("\(file) PID written") { pid(file) != nil }
        return try XCTUnwrap(pid(file))
    }

    private struct TimedOut: Error, CustomStringConvertible {
        let description: String
    }

    /// Test-side wait for another process (the code under test never polls).
    private func waitUntil(_ what: String, timeout: TimeInterval = 5, _ condition: () -> Bool) throws {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition() {
            guard Date() < deadline else { throw TimedOut(description: "timed out waiting: \(what)") }
            usleep(20_000)
        }
    }

    /// Fields after "pid (comm)" in /proc/PID/stat; nil once reaped.
    private static func stat(_ pid: Int32) -> [Substring]? {
        guard let text = LinuxSwitches.readProcFile("/proc/\(pid)/stat").map({ String(decoding: $0, as: UTF8.self) }),
              let close = text.lastIndex(of: ")") else { return nil }
        return text[text.index(after: close)...].split(separator: " ")
    }

    /// Running: exists and is not a zombie.
    private static func alive(_ pid: Int32) -> Bool {
        guard let fields = stat(pid), let state = fields.first else { return false }
        return state != "Z" && state != "X"
    }

    private static func processGroup(_ pid: Int32) -> Int32? { stat(pid).flatMap { Int32($0[2]) } }

    private static func processes(matching text: String) -> [Int32] {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? []
        return entries.compactMap(Int32.init).filter { pid in
            guard let data = LinuxSwitches.readProcFile("/proc/\(pid)/cmdline") else { return false }
            return String(decoding: data, as: UTF8.self).contains(text)
        }
    }

    // MARK: Lifetime

    func testOnRunsTheCommandInItsOwnGroupAndOffStopsTheWholeGroup() throws {
        try addSleeper()
        XCTAssertEqual(try sb(["switch", "on", "Linux", "Sleeper", "--yes"]).status, 0)
        let supervisor = try XCTUnwrap(try supervisor())
        let leader = try waitForPID("leader")
        let background = try waitForPID("background")
        XCTAssertTrue(Self.alive(supervisor) && Self.alive(leader) && Self.alive(background))
        XCTAssertEqual(Self.processGroup(leader), leader, "the command leads its own process group")
        XCTAssertEqual(Self.processGroup(background), leader, "background processes stay in that group")
        XCTAssertNotEqual(Self.processGroup(supervisor), leader)
        let row = try switchRow()
        XCTAssertEqual(row["on"] as? Bool, true)
        XCTAssertEqual(row["resumes"] as? Bool, true)
        XCTAssertEqual(try sb(["switch", "on", "Linux", "Sleeper", "--yes"]).status, 0, "already on")
        XCTAssertEqual(try self.supervisor(), supervisor, "on twice starts nothing twice")

        let started = Date()
        XCTAssertEqual(try sb(["switch", "off", "Linux", "Sleeper"]).status, 0)
        XCTAssertGreaterThanOrEqual(Date().timeIntervalSince(started), 0.9, "TERM, one second, KILL")
        // `off` returns once the supervisor has ended, after it killed the group.
        XCTAssertFalse(Self.alive(supervisor))
        XCTAssertFalse(Self.alive(leader))
        XCTAssertFalse(Self.alive(background))
        let off = try switchRow()
        XCTAssertEqual(off["on"] as? Bool, false)
        XCTAssertEqual(off["resumes"] as? Bool, false, "turned off: resume leaves it off")
        XCTAssertEqual(try sb(["resume", "--yes"]).stdout, "Nothing to resume.\n")
    }

    // MARK: Confirmation (#21: starting a command grants control)

    func testSwitchOnWithoutYesRefusesAndStartsNothing() throws {
        try addSleeper()
        let refused = try sb(["--json", "switch", "on", "Linux", "Sleeper"])
        XCTAssertEqual(refused.status, 2, refused.stdout)
        XCTAssertTrue(refused.stdout.contains("this grants control: check with the user first"), refused.stdout)
        XCTAssertTrue(refused.stdout.contains("Nothing was started"), refused.stdout)
        usleep(300_000) // a command that had been started would have written its PID by now
        XCTAssertNil(pid("leader"), "the saved command never ran")
        XCTAssertTrue(supervisors().isEmpty)
        XCTAssertTrue(Self.processes(matching: data.path).isEmpty, "no guardian either")
        XCTAssertEqual(SwitchResumeStore(directory: data).load(), [], "nothing recorded as on")
        XCTAssertEqual(try switchRow()["on"] as? Bool, false)

        // Confirmed: it starts. -y is the same as --yes; off never needs it.
        XCTAssertEqual(try sb(["switch", "on", "Linux", "Sleeper", "-y"]).status, 0)
        _ = try waitForPID("leader")
        XCTAssertEqual(try switchRow()["on"] as? Bool, true)
        XCTAssertEqual(try sb(["switch", "off", "Linux", "Sleeper"]).status, 0)
        XCTAssertEqual(try switchRow()["on"] as? Bool, false)
        XCTAssertEqual(try sb(["switch", "off", "Linux", "Sleeper", "--yes"]).status, 0, "--yes is accepted for off too")
    }

    func testResumeWithoutYesRefusesAndStartsNothing() throws {
        let leader = root.appending(path: "leader").path
        try addSleeper("echo $$ > '\(leader)'; exec sleep 300")
        XCTAssertEqual(try sb(["switch", "on", "Linux", "Sleeper", "--yes"]).status, 0)
        let first = try XCTUnwrap(try supervisor())
        let firstLeader = try waitForPID("leader")
        XCTAssertEqual(kill(first, SIGKILL), 0)
        try waitUntil("leader dies with its supervisor") { !Self.alive(firstLeader) }
        try FileManager.default.removeItem(at: root.appending(path: "leader"))

        let refused = try sb(["--json", "resume"])
        XCTAssertEqual(refused.status, 2, refused.stdout)
        XCTAssertTrue(refused.stdout.contains("this grants control: check with the user first"), refused.stdout)
        usleep(300_000)
        XCTAssertNil(pid("leader"), "nothing was resumed")
        XCTAssertTrue(supervisors().isEmpty)
        XCTAssertEqual(try switchRow()["resumes"] as? Bool, true, "it is still saved as on")

        XCTAssertEqual(try sb(["resume", "--yes"]).status, 0)
        XCTAssertEqual(try switchRow()["on"] as? Bool, true)
        XCTAssertEqual(try sb(["switch", "off", "Linux", "Sleeper"]).status, 0)
    }

    func testConvertingARunningSwitchToTextStopsIt() throws {
        try addSleeper()
        XCTAssertEqual(try sb(["switch", "on", "Linux", "Sleeper", "--yes"]).status, 0)
        let first = try XCTUnwrap(try supervisor())
        let leader = try waitForPID("leader")
        XCTAssertEqual(try sb(["edit", "Linux", "Sleeper", "--kind", "text"]).status, 0)
        XCTAssertFalse(Self.alive(first), "the edit returns after the old command stopped")
        XCTAssertFalse(Self.alive(leader))
        XCTAssertEqual(SwitchResumeStore(directory: data).load(), [], "no longer a switch: forgotten")
        XCTAssertEqual(try sb(["switch", "on", "Linux", "Sleeper", "--yes"]).status, 7, "a text snippet is not a switch")
    }

    func testACommandThatExitsByItselfEndsItsGroupAndTheSwitchIsOff() throws {
        let background = root.appending(path: "background").path
        try addSleeper("sleep 300 & echo $! > '\(background)'; sleep 0.3")
        XCTAssertEqual(try sb(["switch", "on", "Linux", "Sleeper", "--yes"]).status, 0)
        let supervisor = try XCTUnwrap(try self.supervisor())
        let straggler = try waitForPID("background")
        try waitUntil("supervisor ends after the leader exits") { !Self.alive(supervisor) }
        XCTAssertFalse(Self.alive(straggler), "the background process left in the group was stopped")
        let row = try switchRow()
        XCTAssertEqual(row["on"] as? Bool, false)
        XCTAssertEqual(row["resumes"] as? Bool, false, "exited by itself: forgotten, as on macOS")
    }

    func testKillingTheSupervisorKillsTheCommandAndResumeBringsItBack() throws {
        let leader = root.appending(path: "leader").path
        try addSleeper("echo $$ > '\(leader)'; exec sleep 300")
        XCTAssertEqual(try sb(["switch", "on", "Linux", "Sleeper", "--yes"]).status, 0)
        let first = try XCTUnwrap(try supervisor())
        let firstLeader = try waitForPID("leader")
        XCTAssertEqual(kill(first, SIGKILL), 0)
        try waitUntil("leader dies with its supervisor (PR_SET_PDEATHSIG)") { !Self.alive(firstLeader) }
        let lost = try switchRow()
        XCTAssertEqual(lost["on"] as? Bool, false)
        XCTAssertEqual(lost["resumes"] as? Bool, true, "it was not turned off")

        try FileManager.default.removeItem(at: root.appending(path: "leader"))
        let resumed = try sb(["resume", "--yes"])
        XCTAssertEqual(resumed.status, 0)
        XCTAssertTrue(resumed.stdout.contains("Turned back on: “Sleeper” (Linux)."), resumed.stdout)
        let second = try XCTUnwrap(try supervisor())
        XCTAssertNotEqual(second, first)
        XCTAssertTrue(Self.alive(try waitForPID("leader")))
        XCTAssertEqual(try sb(["resume", "--yes"]).stdout, "Nothing to resume.\n", "a running switch is left alone")
        XCTAssertEqual(try supervisor(), second)
        XCTAssertEqual(supervisors().count, 1, "one supervisor")
        XCTAssertEqual(try sb(["switch", "off", "Linux", "Sleeper"]).status, 0)
    }

    /// The leader here is a shell that does not exec: PR_SET_PDEATHSIG alone
    /// would end only it, and the `sleep` it started would outlive the
    /// supervisor (and a second copy would be started next to it).
    func testKillingTheSupervisorEndsTheWholeGroupOfANonExecLeader() throws {
        try addSleeper()
        XCTAssertEqual(try sb(["switch", "on", "Linux", "Sleeper", "--yes"]).status, 0)
        let supervisor = try XCTUnwrap(try supervisor())
        let leader = try waitForPID("leader")
        let background = try waitForPID("background")
        XCTAssertEqual(Self.processGroup(background), leader)
        XCTAssertEqual(kill(supervisor, SIGKILL), 0)
        try waitUntil("the whole group ends: leader and background child", timeout: 8) {
            !Self.alive(leader) && !Self.alive(background)
        }
        try waitUntil("the guardian ends too", timeout: 8) { Self.processes(matching: self.data.path).isEmpty }
        XCTAssertEqual(try switchRow()["resumes"] as? Bool, true, "killed, not turned off")
    }

    func testResumeRightAfterAKilledSupervisorWaitsForTheOldGroupAndStartsOneCopy() throws {
        try addSleeper()
        XCTAssertEqual(try sb(["switch", "on", "Linux", "Sleeper", "--yes"]).status, 0)
        let supervisor = try XCTUnwrap(try supervisor())
        let leader = try waitForPID("leader")
        let background = try waitForPID("background")
        XCTAssertEqual(kill(supervisor, SIGKILL), 0)
        removePIDFiles()
        // No waiting here: the guardian is still within its one-second grace.
        let resumed = try sb(["resume", "--yes"])
        XCTAssertEqual(resumed.status, 0)
        XCTAssertTrue(resumed.stdout.contains("Turned back on: “Sleeper” (Linux)."), resumed.stdout)
        XCTAssertFalse(Self.alive(leader))
        XCTAssertFalse(Self.alive(background), "the old child ended before the new group started")
        let newLeader = try waitForPID("leader")
        let newBackground = try waitForPID("background")
        XCTAssertNotEqual(newLeader, leader)
        XCTAssertNotEqual(newBackground, background)
        XCTAssertTrue(Self.alive(newLeader) && Self.alive(newBackground))
        XCTAssertEqual(supervisors().count, 1)
        XCTAssertEqual(try switchRow()["on"] as? Bool, true)
    }

    // MARK: Ownership while stopping

    /// `off` has forgotten the switch but its supervisor has not finished (it is
    /// stopped here, so it cannot): `on` must not start a second group next to it.
    func testOnWhileOffIsStillStoppingWaitsForTheOldGroup() throws {
        try addSleeper()
        XCTAssertEqual(try sb(["switch", "on", "Linux", "Sleeper", "--yes"]).status, 0)
        let first = try XCTUnwrap(try supervisor())
        let leader = try waitForPID("leader")
        let background = try waitForPID("background")
        XCTAssertEqual(kill(first, SIGSTOP), 0)
        let off = command(["switch", "off", "Linux", "Sleeper"])
        try off.run()
        try waitUntil("off forgot the switch") { SwitchResumeStore(directory: self.data).load().isEmpty }
        removePIDFiles()
        let on = command(["switch", "on", "Linux", "Sleeper", "--yes"])
        try on.run()
        usleep(800_000)
        XCTAssertTrue(off.isRunning && on.isRunning, "both wait for the old group")
        XCTAssertTrue(Self.alive(leader) && Self.alive(background))
        XCTAssertNil(pid("leader"), "no second command was started")
        XCTAssertEqual(supervisors(), [first])
        XCTAssertEqual(kill(first, SIGCONT), 0)
        off.waitUntilExit()
        on.waitUntilExit()
        XCTAssertEqual(off.terminationStatus, 0)
        XCTAssertEqual(on.terminationStatus, 0)
        XCTAssertFalse(Self.alive(leader))
        XCTAssertFalse(Self.alive(background))
        let second = try XCTUnwrap(try supervisor())
        XCTAssertNotEqual(second, first)
        XCTAssertNotEqual(try waitForPID("leader"), leader)
        XCTAssertEqual(supervisors(), [second], "exactly one group")
        XCTAssertEqual(try switchRow()["on"] as? Bool, true)
    }

    /// `off` times out on a supervisor that cannot stop, then the user retries.
    func testOffTimeoutKeepsOwnershipUntilTheOldSupervisorExits() throws {
        let body = try addSleeper()
        var switches = LinuxSwitches(directory: data, helperPath: helper)
        switches.stopTimeoutMilliseconds = 400
        _ = try switches.turnOn(category: "Linux", name: "Sleeper", command: body)
        let first = try XCTUnwrap(try supervisor())
        let leader = try waitForPID("leader")
        let background = try waitForPID("background")
        XCTAssertEqual(kill(first, SIGSTOP), 0)
        XCTAssertThrowsError(try switches.turnOff(category: "Linux", name: "Sleeper", command: body), "times out")
        XCTAssertEqual(SwitchResumeStore(directory: data).load(), [], "the user's intent is off")
        removePIDFiles()

        XCTAssertThrowsError(try switches.turnOn(category: "Linux", name: "Sleeper", command: body), "the old one is still stopping")
        XCTAssertThrowsError(try switches.turnOff(category: "Linux", name: "Sleeper", command: body), "off waits for it again")
        XCTAssertNil(pid("leader"), "no second command was started")
        XCTAssertTrue(Self.alive(leader) && Self.alive(background))
        XCTAssertEqual(supervisors(), [first])

        XCTAssertEqual(kill(first, SIGCONT), 0)
        switches.stopTimeoutMilliseconds = 8_000
        let row = try switches.turnOn(category: "Linux", name: "Sleeper", command: body)
        XCTAssertTrue(row.on)
        XCTAssertFalse(Self.alive(first))
        XCTAssertFalse(Self.alive(leader))
        XCTAssertFalse(Self.alive(background))
        XCTAssertNotEqual(row.supervisor, first)
        XCTAssertEqual(supervisors(), [try XCTUnwrap(row.supervisor)], "exactly one group")
        XCTAssertNotEqual(try waitForPID("leader"), leader)
        XCTAssertEqual(try sb(["switch", "off", "Linux", "Sleeper"]).status, 0)
    }

    func testResumeThatCannotSaveStopsWhatItStartedAndKeepsTheIntent() throws {
        let body = try addSleeper()
        let retained = [SwitchResumeRecord(category: "Linux", name: "Sleeper", command: body, supervisor: nil)]
        try SwitchResumeStore(directory: data).save(retained)
        _ = try switchRow() // creates the lock file, so an unwritable folder can still be locked
        XCTAssertNoThrow(try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: data.path))
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: data.path) }

        // The error is only reached once a supervisor was started and its record could not be saved.
        let refused = try sb(["--json", "resume", "--yes"])
        XCTAssertEqual(refused.status, 1)
        XCTAssertTrue(refused.stdout.contains("Could not save which switches are on"), refused.stdout)
        XCTAssertTrue(supervisors().isEmpty, "no supervisor left running")
        XCTAssertTrue(Self.processes(matching: data.path).isEmpty, "no guardian either")
        for file in ["leader", "background"] { if let pid = pid(file) { XCTAssertFalse(Self.alive(pid), file) } }
        XCTAssertEqual(SwitchResumeStore(directory: data).load(), retained, "the previous intent is kept")
        let row = try switchRow()
        XCTAssertEqual(row["on"] as? Bool, false)
        XCTAssertEqual(row["resumes"] as? Bool, true)

        XCTAssertNoThrow(try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: data.path))
        removePIDFiles()
        let resumed = try sb(["resume", "--yes"])
        XCTAssertEqual(resumed.status, 0)
        XCTAssertTrue(resumed.stdout.contains("Turned back on: “Sleeper” (Linux)."), resumed.stdout)
        XCTAssertEqual(supervisors().count, 1)
        XCTAssertEqual(try switchRow()["on"] as? Bool, true)
        XCTAssertEqual(try sb(["switch", "off", "Linux", "Sleeper"]).status, 0)
    }

    func testSessionEndStopsTheGroupButKeepsTheSwitchForResume() throws {
        try addSleeper()
        XCTAssertEqual(try sb(["switch", "on", "Linux", "Sleeper", "--yes"]).status, 0)
        let supervisor = try XCTUnwrap(try supervisor())
        let leader = try waitForPID("leader")
        let background = try waitForPID("background")
        XCTAssertEqual(kill(supervisor, SIGTERM), 0) // logout, or systemctl --user stop
        try waitUntil("supervisor stops") { !Self.alive(supervisor) }
        XCTAssertFalse(Self.alive(leader))
        XCTAssertFalse(Self.alive(background))
        XCTAssertEqual(try switchRow()["resumes"] as? Bool, true)
        let resumed = try sb(["--json", "resume", "--yes"])
        let result = try XCTUnwrap((try JSONSerialization.jsonObject(with: Data(resumed.stdout.utf8)) as? [String: Any])?["result"] as? [String: Any])
        XCTAssertEqual((result["started"] as? [[String: Any]])?.count, 1)
        XCTAssertEqual(try switchRow()["on"] as? Bool, true)
    }

    func testAnIdleSupervisorNeverWakesOrUsesCPU() throws {
        try addSleeper()
        XCTAssertEqual(try sb(["switch", "on", "Linux", "Sleeper", "--yes"]).status, 0)
        let supervisor = try XCTUnwrap(try supervisor())
        _ = try waitForPID("background")
        let guardian = try XCTUnwrap(Self.processes(matching: data.path).first { $0 != supervisor })
        usleep(200_000) // past start-up
        func sample(_ pid: Int32) throws -> (switches: Int, ticks: Int) {
            let status = String(decoding: try XCTUnwrap(LinuxSwitches.readProcFile("/proc/\(pid)/status")), as: UTF8.self)
            let line = try XCTUnwrap(status.split(separator: "\n").first { $0.hasPrefix("voluntary_ctxt_switches:") })
            let fields = try XCTUnwrap(Self.stat(pid))
            return (Int(line.split(separator: "\t").last ?? "") ?? -1, (Int(fields[11]) ?? 0) + (Int(fields[12]) ?? 0))
        }
        let before = try [sample(supervisor), sample(guardian)]
        sleep(2)
        let after = try [sample(supervisor), sample(guardian)]
        for (index, who) in ["supervisor", "guardian"].enumerated() {
            XCTAssertEqual(after[index].switches - before[index].switches, 0, "\(who): a polling loop would wake many times in 2 s")
            XCTAssertLessThanOrEqual(after[index].ticks - before[index].ticks, 0, "\(who): no CPU time while idle")
        }
    }

    // MARK: Safety and bookkeeping

    func testARecordedPIDThatIsNotOurSupervisorIsNeverSignalled() throws {
        try addSleeper()
        let stranger = Process()
        stranger.executableURL = URL(fileURLWithPath: "/bin/sleep")
        stranger.arguments = ["300"]
        try stranger.run()
        defer { stranger.terminate(); stranger.waitUntilExit() }
        let document = try SnippetRepository(userURL: data.appending(path: "snippets.json"), defaultsURL: data,
                                             builtInDefaults: LinuxCommands.starterDocument).load()
        let command = try XCTUnwrap(document.snippet(category: "Linux", name: "Sleeper")?.body)
        try SwitchResumeStore(directory: data).save([SwitchResumeRecord(category: "Linux", name: "Sleeper", command: command,
                                                                         supervisor: stranger.processIdentifier)])
        let row = try switchRow()
        XCTAssertEqual(row["on"] as? Bool, false, "a PID that is not our supervisor is not this switch")
        XCTAssertTrue(row["supervisor"] is NSNull)
        XCTAssertEqual(try sb(["switch", "off", "Linux", "Sleeper"]).status, 0)
        XCTAssertTrue(Self.alive(stranger.processIdentifier), "never signalled")
        XCTAssertEqual(try switchRow()["resumes"] as? Bool, false)
    }

    func testEditingOrRemovingARunningSwitchStopsIt() throws {
        try addSleeper()
        XCTAssertEqual(try sb(["switch", "on", "Linux", "Sleeper", "--yes"]).status, 0)
        let first = try XCTUnwrap(try supervisor())
        let leader = try waitForPID("leader")
        XCTAssertEqual(try sb(["edit", "Linux", "Sleeper", "--body", "sleep 299"]).status, 0)
        XCTAssertFalse(Self.alive(first), "edit returns after the old command stopped")
        XCTAssertFalse(Self.alive(leader))
        XCTAssertEqual(try switchRow()["resumes"] as? Bool, false)

        XCTAssertEqual(try sb(["switch", "on", "Linux", "Sleeper", "--yes"]).status, 0)
        let second = try XCTUnwrap(try supervisor())
        XCTAssertEqual(try sb(["remove", "Linux", "Sleeper", "--yes"]).status, 0)
        XCTAssertFalse(Self.alive(second))
        XCTAssertEqual(SwitchResumeStore(directory: data).load(), [])
    }

    func testConcurrentOnStartsOneSupervisor() throws {
        try addSleeper()
        let racers = (0..<4).map { _ in command(["switch", "on", "Linux", "Sleeper", "--yes"]) }
        for racer in racers { try racer.run() }
        for racer in racers {
            racer.waitUntilExit()
            XCTAssertEqual(racer.terminationStatus, 0)
        }
        XCTAssertEqual(supervisors().count, 1)
        XCTAssertEqual(SwitchResumeStore(directory: data).load().count, 1)
    }

    func testAFailedStartRecordsNothing() throws {
        let switches = LinuxSwitches(directory: data, helperPath: "/nonexistent/snippet-bar")
        XCTAssertThrowsError(try switches.turnOn(category: "Linux", name: "Sleeper", command: "sleep 300"))
        XCTAssertEqual(SwitchResumeStore(directory: data).load(), [])
        XCTAssertEqual(try sb(["switch", "on", "Linux", "Missing"]).status, 6)
        XCTAssertEqual(try sb(["add", "Everyday", "Greeting", "--body", "Hello"]).status, 0)
        XCTAssertEqual(try sb(["switch", "on", "Everyday", "Greeting"]).status, 7, "not a switch")
    }

    func testSupervisorRefusesBadArgumentsWithoutRunningAnything() throws {
        for arguments in [[LinuxSwitchSupervisor.flag], [LinuxSwitchSupervisor.flag, data.path, "fingerprint", "sudo true"],
                          [LinuxSwitchGuardian.flag], [LinuxSwitchGuardian.flag, data.path, "fingerprint", "1", "sudo true"]] {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: helper)
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            XCTAssertEqual(process.terminationStatus, 126)
        }
    }
}
