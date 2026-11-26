import CSnippetBarLinux
import Foundation
import Glibc

/// Switches on Linux (docs/SWITCHES.md, "Linux"). There is no app to own a
/// switch, so `snippet-bar switch on` starts a supervisor, a copy of this
/// executable in its own session, that outlives the CLI. The contract is the
/// macOS one: the command is `/bin/sh -c COMMAND` in its own process group
/// with stdin/stdout/stderr on /dev/null; ending means SIGTERM to the whole
/// group, a one-second grace, SIGKILL to the whole group, then reaping it.
///
/// The supervisor does not run the command itself. It starts a guardian (the
/// same executable again, `--switch-guardian`, in its own process group) that
/// runs the command, adopts every orphan the command leaves behind
/// (PR_SET_CHILD_SUBREAPER) and ends the whole group. The supervisor sleeps
/// in one blocking `sigwaitinfo` (no timer, no polling) until the guardian
/// finishes or it is told to stop (SIGTERM, SIGINT or SIGHUP: `switch off`,
/// or the end of the session). If the supervisor dies, even by SIGKILL, the
/// guardian sees the end of its control pipe and ends the group the same way,
/// so nothing the command started outlives it. The group is gone once the
/// guardian, and then the supervisor, have exited.
///
/// Which switches are on is kept in `running-switches.json` (the macOS file
/// and format: fingerprints and supervisor PIDs, never commands). A switch
/// whose command exits by itself is removed from it; a supervisor stopped by
/// a signal keeps its record, so `snippet-bar resume` (at login) turns that
/// switch back on. A process is signalled only through a pidfd, after /proc
/// shows it is our own supervisor or guardian for that exact switch, and a
/// switch is never started while a supervisor or guardian from its previous
/// run is still alive (even when `off` or the record have already forgotten it).
enum LinuxSwitchSupervisor {
    static let flag = "--switch-supervisor"

    /// `snippet-bar --switch-supervisor DATA_DIRECTORY FINGERPRINT COMMAND`.
    /// Must run before anything else in the process, so no other thread
    /// exists when the stop signals are blocked.
    static func run(_ arguments: [String]) -> Never {
        guard sb_block_supervisor_signals() == 0, arguments.count == 3 else { exit(126) }
        sb_close_inherited_descriptors(3)
        let (directory, fingerprint, command) = (arguments[0], arguments[1], arguments[2])
        do { try SnippetDocument.validateSwitchCommand(command) } catch { exit(126) }
        guard let guardian = startGuardian(directory: directory, fingerprint: fingerprint, command: command) else { exit(126) }
        // Started: tell `switch on` (our stdout is its pipe), then let go of it.
        var ready: UInt8 = 0x31
        _ = Glibc.write(STDOUT_FILENO, &ready, 1)
        let null = open("/dev/null", O_WRONLY | O_CLOEXEC)
        if null >= 0 { _ = dup2(null, STDOUT_FILENO); close(null) }

        var stopRequested = false
        while true {
            let signal = sb_wait_supervisor_signal()
            if signal == SIGCHLD {
                guard sb_has_exited(guardian.pid) != 0 else { continue } // stopped or continued
            } else {
                stopRequested = true
            }
            break // the guardian finished, a stop signal, or the wait failed: stop rather than run unwatched
        }
        // Closing the control pipe tells the guardian to end the group (a no-op
        // if it is done); it exits only once every process of the group is reaped.
        close(guardian.control)
        var status: Int32 = 0
        while waitpid(guardian.pid, &status, 0) < 0 && errno == EINTR {}
        let signal = status & 0x7f
        if signal != 0 {
            // The guardian itself was killed: end what it left, best effort.
            kill(-guardian.leader, SIGTERM)
            usleep(1_000_000)
            kill(-guardian.leader, SIGKILL)
        }
        if !stopRequested && signal == 0 {
            let switches = LinuxSwitches(directory: URL(fileURLWithPath: directory, isDirectory: true), helperPath: "")
            try? switches.forget(fingerprint: fingerprint, supervisor: getpid())
        }
        exit(signal == 0 ? (status >> 8) & 0xff : 128 + signal)
    }

    /// Starts `--switch-guardian` with the read end of a control pipe as its
    /// descriptor 3 and a pipe for its start-up report as its stdout. Returns
    /// the guardian's PID, our end of the control pipe and the command's PID
    /// (its process group), or nil if the command did not start.
    private static func startGuardian(directory: String, fingerprint: String, command: String)
        -> (pid: pid_t, control: Int32, leader: pid_t)? {
        var control: [Int32] = [-1, -1]
        var report: [Int32] = [-1, -1]
        guard sb_pipe_cloexec(&control) == 0, sb_pipe_cloexec(&report) == 0,
              let executable = try? FileManager.default.destinationOfSymbolicLink(atPath: "/proc/self/exe") else { return nil }
        var actions = posix_spawn_file_actions_t()
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, report[1], STDOUT_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, control[0], LinuxSwitchGuardian.controlDescriptor)
        var attributes = posix_spawnattr_t()
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for signal in [SIGPIPE, SIGCHLD, SIGTERM, SIGINT, SIGHUP] { sigaddset(&defaults, signal) }
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGMASK) | Int16(POSIX_SPAWN_SETSIGDEF)
            | Int16(POSIX_SPAWN_SETPGROUP))
        let words = [executable, LinuxSwitchGuardian.flag, directory, fingerprint, String(getpid()), command].map { strdup($0) }
        defer { words.forEach { free($0) } }
        var argv = words + [nil]
        var pid: pid_t = 0
        let result = posix_spawn(&pid, executable, &actions, &attributes, &argv, environ)
        close(control[0])
        close(report[1])
        guard result == 0 else {
            close(control[1])
            close(report[0])
            return nil
        }
        // "1 LEADER_PID\n" once the command runs; end of file if it did not start.
        var line: [UInt8] = []
        var byte: UInt8 = 0
        while line.count < 32 {
            let count = read(report[0], &byte, 1)
            if count < 0 && errno == EINTR { continue }
            if count != 1 || byte == 0x0a { break }
            line.append(byte)
        }
        close(report[0])
        let fields = String(decoding: line, as: UTF8.self).split(separator: " ")
        guard fields.count == 2, fields[0] == "1", let leader = pid_t(fields[1]), leader > 0 else {
            close(control[1])
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            return nil
        }
        return (pid, control[1], leader)
    }
}

/// The process that owns one run of a switch's command: it runs it, adopts
/// what it leaves behind and ends the whole group, whether the command
/// exited, it was told to stop, or its supervisor is gone.
enum LinuxSwitchGuardian {
    static let flag = "--switch-guardian"
    /// The read end of the control pipe; any event on it (the supervisor
    /// closed it or died) means "stop".
    static let controlDescriptor: Int32 = 3

    /// `snippet-bar --switch-guardian DATA_DIRECTORY FINGERPRINT SUPERVISOR_PID COMMAND`.
    static func run(_ arguments: [String]) -> Never {
        guard sb_block_supervisor_signals() == 0, arguments.count == 4, Int32(arguments[2]) != nil else { exit(126) }
        sb_close_inherited_descriptors(controlDescriptor + 1)
        do { try SnippetDocument.validateSwitchCommand(arguments[3]) } catch { exit(126) }
        guard sb_become_subreaper() == 0 else { exit(126) }
        let child = arguments[3].withCString { sb_spawn_switch_command($0, environ) }
        guard child > 0 else { exit(126) }
        // Only now: the command must not inherit an ignored SIGPIPE.
        signal(SIGPIPE, SIG_IGN)
        let report = Array("1 \(child)\n".utf8)
        _ = report.withUnsafeBytes { Glibc.write(STDOUT_FILENO, $0.baseAddress, $0.count) }
        let null = open("/dev/null", O_WRONLY | O_CLOEXEC)
        if null >= 0 { _ = dup2(null, STDOUT_FILENO); close(null) }

        // One blocking wait: the command exits, a stop signal arrives, or the
        // supervisor closes (or loses) the control pipe. Whatever it was, end
        // the group; this returns once every process of it has been reaped.
        _ = sb_guardian_wait(controlDescriptor, child)
        let status = sb_guardian_finish(child)
        if status < 0 { exit(128 + SIGKILL) }
        let signal = status & 0x7f
        exit(signal == 0 ? (status >> 8) & 0xff : 128 + signal)
    }
}

/// Starts, stops and reports switches for one data folder.
struct LinuxSwitches {
    struct Row: Equatable {
        let category: String
        let name: String
        let command: String
        /// Its supervisor is running now.
        let on: Bool
        /// Recorded as on: `resume` starts it if it is not running.
        let resumes: Bool
        let supervisor: Int32?
    }

    /// A live supervisor or guardian of ours for one switch, held by pidfd.
    private struct Owner {
        let pidfd: Int32
        /// The supervisor's PID: its own, or the one a guardian belongs to.
        let supervisor: Int32
        let isGuardian: Bool
    }

    private enum Attempt {
        case done(Row)
        /// Processes of an earlier run are still ending: wait (outside the lock), then try again.
        case waiting([Int32])
    }

    let directory: URL
    /// The executable started as the supervisor (this one, normally).
    let helperPath: String
    /// How long `off` waits for a supervisor to finish (it needs about 1 s).
    var stopTimeoutMilliseconds: Int32 = 10_000
    static let lockName = "running-switches.lock"

    init(directory: URL, helperPath: String) {
        self.directory = directory.standardizedFileURL
        self.helperPath = helperPath
    }

    private var store: SwitchResumeStore { SwitchResumeStore(directory: directory) }
    var directoryPath: String { directory.path }

    // MARK: Commands

    func status(in document: SnippetDocument) throws -> [Row] {
        let records = try withLock { store.load() }
        return Self.switches(in: document).map { row(for: $0, records: records) }
    }

    /// Never starts a second group: while a supervisor or guardian of an
    /// earlier run (one `off` stopped, or that lost its record) is still
    /// ending, it waits for it, and gives up with an error after the timeout.
    func turnOn(category: String, name: String, command: String) throws -> Row {
        let fingerprint = SwitchResumeRecord.fingerprint(category: category, name: name, command: command)
        let selection = (category: category, name: name, command: command)
        for _ in 0..<3 {
            let attempt = try withLock { () throws -> Attempt in
                var records = store.load()
                let running = records.first(where: { $0.fingerprint == fingerprint })?.supervisor
                    .flatMap { isRunningSupervisor($0, fingerprint: fingerprint) ? $0 : nil }
                let ending = signalOwners(fingerprint, keeping: running)
                if !ending.isEmpty { return .waiting(ending) }
                if running != nil { return .done(row(for: selection, records: records)) }
                let supervisor = try startSupervisor(fingerprint: fingerprint, command: command)
                records.removeAll { $0.fingerprint == fingerprint }
                records.append(SwitchResumeRecord(fingerprint: fingerprint, supervisor: supervisor))
                do { try store.save(records) } catch {
                    _ = stopSupervisor(supervisor, fingerprint: fingerprint)
                    throw CLIError.failed("Could not save which switches are on; the switch was turned off again.")
                }
                return .done(row(for: selection, records: records))
            }
            switch attempt {
            case .done(let row): return row
            case .waiting(let ending):
                if !waitForAll(ending) { throw stillEnding }
            }
        }
        throw stillEnding
    }

    private var stillEnding: CLIError {
        CLIError.failed("The switch's previous command is still stopping (\(stopTimeoutMilliseconds / 1000) s passed); try again.")
    }

    /// Forgets the switch (so `resume` leaves it off) and stops its
    /// supervisor and guardian. The stop is not finished until they exited:
    /// after a timeout, `on`, `resume` and `off` itself still wait for them.
    func turnOff(category: String, name: String, command: String) throws -> Row {
        let fingerprint = SwitchResumeRecord.fingerprint(category: category, name: name, command: command)
        let stopping = try withLock { () throws -> [Int32] in
            var records = store.load()
            let hadRecord = records.contains { $0.fingerprint == fingerprint }
            records.removeAll { $0.fingerprint == fingerprint }
            if hadRecord { try store.save(records) }
            return signalOwners(fingerprint, keeping: nil)
        }
        if !waitForAll(stopping) {
            throw CLIError.failed("The switch's command did not stop within \(stopTimeoutMilliseconds / 1000) s.")
        }
        return try withLock { row(for: (category, name, command), records: store.load()) }
    }

    /// Turns back on every recorded switch whose supervisor is not running
    /// (after a logout, reboot or a killed supervisor), once what is left of
    /// its previous run has ended. Running ones are left alone, so calling it
    /// twice starts nothing twice. Records that no longer match a switch in
    /// `document` are dropped (their supervisors stopped). Returns the rows
    /// it started and those that failed to start. If the new state cannot be
    /// saved, everything it started is stopped again and the records stay as
    /// they were.
    func resume(in document: SnippetDocument) throws -> (started: [Row], failed: [Row]) {
        var started: [Row] = []
        var failed: [Row] = []
        var gaveUp: Set<String> = []
        for _ in 0..<3 {
            var blocking: [String: [Int32]] = [:]
            var leaving: [Int32] = []
            try withLock {
                let records = store.load()
                let plan = SwitchResumePlan.resumable(records, in: document)
                let planned = Set(plan.map(\.record.fingerprint))
                for record in records where !planned.contains(record.fingerprint) {
                    leaving += signalOwners(record.fingerprint, keeping: nil)
                }
                var kept: [SwitchResumeRecord] = []
                var startedNow: [(selection: (String, String, String), fingerprint: String, supervisor: Int32)] = []
                var failedNow: [(String, String, String)] = []
                for item in plan {
                    let fingerprint = item.record.fingerprint
                    let selection = (item.selection.category, item.selection.name, item.command)
                    let running = item.record.supervisor.flatMap { isRunningSupervisor($0, fingerprint: fingerprint) ? $0 : nil }
                    let ending = signalOwners(fingerprint, keeping: running)
                    if !ending.isEmpty {
                        // The previous run is still ending: its record stays, nothing is started over it.
                        kept.append(item.record)
                        if gaveUp.contains(fingerprint) {
                            ending.forEach { close($0) }
                            failedNow.append(selection)
                        } else {
                            blocking[fingerprint] = ending
                        }
                    } else if running != nil {
                        kept.append(item.record)
                    } else if let pid = try? startSupervisor(fingerprint: fingerprint, command: item.command) {
                        kept.append(SwitchResumeRecord(fingerprint: fingerprint, supervisor: pid))
                        startedNow.append((selection, fingerprint, pid))
                    } else {
                        failedNow.append(selection) // as on macOS, a switch that cannot start is off
                    }
                }
                if kept != records {
                    do { try store.save(kept) } catch {
                        for item in startedNow { _ = stopSupervisor(item.supervisor, fingerprint: item.fingerprint) }
                        throw CLIError.failed("Could not save which switches are on; what was started was turned off again, "
                            + "and the earlier state is unchanged.")
                    }
                }
                started += startedNow.map { row(for: $0.selection, records: kept) }
                failed += failedNow.map { row(for: $0, records: kept) }
            }
            _ = waitForAll(leaving)
            if blocking.isEmpty { break }
            for (fingerprint, pidfds) in blocking where !waitForAll(pidfds) { gaveUp.insert(fingerprint) }
        }
        return (started, failed)
    }

    /// After a change to snippets.json: a running switch that was edited,
    /// renamed, moved or removed is stopped and forgotten, as in the app.
    func reconcile(with document: SnippetDocument) throws {
        var stopping: [Int32] = []
        defer { _ = waitForAll(stopping) }
        try withLock {
            let records = store.load()
            let plan = SwitchResumePlan.resumable(records, in: document)
            let planned = Set(plan.map(\.record.fingerprint))
            for record in records where !planned.contains(record.fingerprint) {
                stopping += signalOwners(record.fingerprint, keeping: nil)
            }
            let kept = plan.map(\.record)
            if Set(kept) != Set(records) || kept.count != records.count { try store.save(kept) }
        }
    }

    /// The supervisor's own cleanup when its command exits by itself.
    func forget(fingerprint: String, supervisor: Int32) throws {
        try withLock {
            var records = store.load()
            let before = records.count
            records.removeAll { $0.fingerprint == fingerprint && $0.supervisor == supervisor }
            if records.count != before { try store.save(records) }
        }
    }

    // MARK: Pieces

    static func switches(in document: SnippetDocument) -> [(category: String, name: String, command: String)] {
        document.categories.flatMap { category in
            category.snippets.filter { $0.kind == .switch }.map { (category.name, $0.name, $0.body) }
        }
    }

    private func row(for selection: (category: String, name: String, command: String), records: [SwitchResumeRecord]) -> Row {
        let fingerprint = SwitchResumeRecord.fingerprint(category: selection.category, name: selection.name, command: selection.command)
        let record = records.first(where: { $0.fingerprint == fingerprint })
        let running = record?.supervisor.map { isRunningSupervisor($0, fingerprint: fingerprint) } ?? false
        return Row(category: selection.category, name: selection.name, command: selection.command, on: running,
                   resumes: record != nil, supervisor: running ? record?.supervisor : nil)
    }

    /// Every live supervisor and guardian of ours for `fingerprint` except
    /// the supervisor `keeping` and its guardian. Supervisors, and guardians
    /// whose supervisor is gone, get SIGTERM (a guardian under a live
    /// supervisor ends when that supervisor does). Returns the pidfds of all
    /// of them, for the caller to wait on: empty means nothing of an earlier
    /// run is left.
    private func signalOwners(_ fingerprint: String, keeping: Int32?) -> [Int32] {
        let found = owners(of: fingerprint)
        let supervisors = Set(found.filter { !$0.isGuardian }.map(\.supervisor))
        var pidfds: [Int32] = []
        for owner in found {
            if owner.supervisor == keeping { close(owner.pidfd); continue }
            if !owner.isGuardian || !supervisors.contains(owner.supervisor) { _ = sb_pidfd_send_signal(owner.pidfd, SIGTERM) }
            pidfds.append(owner.pidfd)
        }
        return pidfds
    }

    /// Scans /proc once (no polling) for our supervisors and guardians of this switch.
    private func owners(of fingerprint: String) -> [Owner] {
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: "/proc")) ?? []
        return entries.compactMap(Int32.init).compactMap { openOwner($0, fingerprint: fingerprint) }
    }

    /// Waits for every pidfd (closing them) within one `stopTimeoutMilliseconds`.
    /// False if any process is still running after that.
    private func waitForAll(_ pidfds: [Int32]) -> Bool {
        var clock = timespec()
        clock_gettime(CLOCK_MONOTONIC, &clock)
        let deadline = Int64(clock.tv_sec) * 1000 + Int64(clock.tv_nsec) / 1_000_000 + Int64(stopTimeoutMilliseconds)
        var all = true
        for pidfd in pidfds {
            clock_gettime(CLOCK_MONOTONIC, &clock)
            let now = Int64(clock.tv_sec) * 1000 + Int64(clock.tv_nsec) / 1_000_000
            if !waitForExit(pidfd, timeoutMilliseconds: Int32(clamping: max(0, deadline - now))) { all = false }
        }
        return all
    }

    /// A blocking `flock` on a lock file next to the records, so two
    /// commands never start the same switch twice. The descriptor is
    /// close-on-exec: a supervisor started under the lock never inherits it.
    private func withLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let path = directory.appending(path: Self.lockName).path
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw CLIError.failed("Could not open \(path) (errno \(errno)).") }
        defer { close(descriptor) }
        var info = stat()
        guard fstat(descriptor, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_uid == geteuid() else {
            throw CLIError.failed("\(path) is not a regular file owned by you.")
        }
        while flock(descriptor, LOCK_EX) != 0 {
            if errno == EINTR { continue }
            throw CLIError.failed("Could not lock \(path) (errno \(errno)).")
        }
        defer { _ = flock(descriptor, LOCK_UN) }
        return try body()
    }

    /// Starts a supervisor in a new session and waits until it has started
    /// the command (it writes one byte, then closes the pipe) or failed (the
    /// pipe closes empty). Returns its PID.
    func startSupervisor(fingerprint: String, command: String) throws -> Int32 {
        try SnippetDocument.validateSwitchCommand(command)
        var pipeEnds: [Int32] = [-1, -1]
        guard sb_pipe_cloexec(&pipeEnds) == 0 else { throw CLIError.failed("Could not start the switch (errno \(errno)).") }
        defer { close(pipeEnds[0]) }
        var actions = posix_spawn_file_actions_t()
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_adddup2(&actions, pipeEnds[1], STDOUT_FILENO)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0)
        var attributes = posix_spawnattr_t()
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var noSignals = sigset_t()
        sigemptyset(&noSignals)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for signal in [SIGPIPE, SIGCHLD, SIGTERM, SIGINT, SIGHUP] { sigaddset(&defaults, signal) }
        posix_spawnattr_setsigmask(&attributes, &noSignals)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setflags(&attributes, sb_posix_spawn_setsid()
            | Int16(POSIX_SPAWN_SETSIGMASK) | Int16(POSIX_SPAWN_SETSIGDEF))
        let words = [helperPath, LinuxSwitchSupervisor.flag, directoryPath, fingerprint, command].map { strdup($0) }
        defer { words.forEach { free($0) } }
        var argv = words + [nil]
        var pid: pid_t = 0
        let result = posix_spawn(&pid, helperPath, &actions, &attributes, &argv, environ)
        close(pipeEnds[1])
        guard result == 0 else {
            throw CLIError.failed("Could not start the switch supervisor \(helperPath) (errno \(result)).")
        }
        var byte: UInt8 = 0
        var count: Int
        repeat { count = read(pipeEnds[0], &byte, 1) } while count < 0 && errno == EINTR
        guard count == 1 else {
            var status: Int32 = 0
            while waitpid(pid, &status, 0) < 0 && errno == EINTR {}
            throw CLIError.failed("The switch's command could not be started.")
        }
        return pid
    }

    /// SIGTERM to our supervisor for `fingerprint`, then a blocking wait on
    /// its pidfd until it has finished (it finishes only after its guardian
    /// ended the whole group). True once it is gone (or was not ours or not
    /// running); false if it is still running after the timeout.
    func stopSupervisor(_ pid: Int32, fingerprint: String) -> Bool {
        guard let pidfd = signalSupervisor(pid, fingerprint: fingerprint) else { return true }
        return waitForExit(pidfd)
    }

    /// Sends SIGTERM through a pidfd if `pid` is our supervisor for
    /// `fingerprint`, and returns that pidfd (nil: not ours, or already gone).
    func signalSupervisor(_ pid: Int32, fingerprint: String) -> Int32? {
        guard let pidfd = openSupervisor(pid, fingerprint: fingerprint) else { return nil }
        guard sb_pidfd_send_signal(pidfd, SIGTERM) == 0 else {
            close(pidfd)
            return nil
        }
        return pidfd
    }

    /// Blocks in poll(2) on the pidfd until that process has exited, at most
    /// `timeoutMilliseconds` (default `stopTimeoutMilliseconds`); closes the
    /// pidfd. False on timeout.
    func waitForExit(_ pidfd: Int32, timeoutMilliseconds: Int32? = nil) -> Bool {
        defer { close(pidfd) }
        var watch = pollfd(fd: pidfd, events: Int16(POLLIN), revents: 0)
        while true {
            let result = poll(&watch, 1, timeoutMilliseconds ?? stopTimeoutMilliseconds)
            if result < 0 && errno == EINTR { continue }
            return result > 0
        }
    }

    func isRunningSupervisor(_ pid: Int32, fingerprint: String) -> Bool {
        guard let pidfd = openSupervisor(pid, fingerprint: fingerprint) else { return false }
        close(pidfd)
        return true
    }

    /// A pidfd for `pid` if it is a live process of ours whose command line is
    /// our supervisor for this data folder and fingerprint (not a guardian).
    func openSupervisor(_ pid: Int32, fingerprint: String) -> Int32? {
        guard let owner = openOwner(pid, fingerprint: fingerprint) else { return nil }
        guard !owner.isGuardian else {
            close(owner.pidfd)
            return nil
        }
        return owner.pidfd
    }

    /// A pidfd for `pid` if it is a live process of ours whose command line is
    /// our supervisor or guardian for this data folder and fingerprint. The
    /// pidfd is opened first, so it cannot later refer to a recycled PID.
    private func openOwner(_ pid: Int32, fingerprint: String) -> Owner? {
        guard pid > 0, pid != getpid() else { return nil }
        let pidfd = sb_pidfd_open(pid)
        guard pidfd >= 0 else { return nil }
        var info = stat()
        guard stat("/proc/\(pid)", &info) == 0, info.st_uid == geteuid(),
              let data = Self.readProcFile("/proc/\(pid)/cmdline") else {
            close(pidfd)
            return nil
        }
        let words = data.split(separator: 0, omittingEmptySubsequences: false).map { String(decoding: $0, as: UTF8.self) }
        if words.count >= 5, words[1] == LinuxSwitchSupervisor.flag, words[2] == directoryPath, words[3] == fingerprint {
            return Owner(pidfd: pidfd, supervisor: pid, isGuardian: false)
        }
        if words.count >= 6, words[1] == LinuxSwitchGuardian.flag, words[2] == directoryPath, words[3] == fingerprint,
           let supervisor = Int32(words[4]) {
            return Owner(pidfd: pidfd, supervisor: supervisor, isGuardian: true)
        }
        close(pidfd)
        return nil
    }

    /// Reads a /proc file with read(2). (/proc files report size 0, which
    /// Foundation's file reading on Linux does not handle reliably.)
    static func readProcFile(_ path: String, limit: Int = 8 << 20) -> Data? {
        let descriptor = open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while data.count < limit {
            let count = buffer.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count < 0 {
                if errno == EINTR { continue }
                return nil
            }
            if count == 0 { return data }
            data.append(contentsOf: buffer.prefix(count))
        }
        return nil
    }
}
