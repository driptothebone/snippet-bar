import Darwin
import Foundation
import Observation

/// One user-command switch. A separate copy of this executable supervises an
/// isolated command process group, even if the UI process is killed with
/// SIGKILL. No dependency, shell interpolation or login shell. Whether it is on
/// is reported through `onEvent`; `SwitchController` saves that, so a switch
/// left on comes back after a relaunch (#11).
@MainActor
@Observable
final class SwitchRunner {
    /// What the controller saves: on with this command and supervisor, or off
    /// (turned off, edited, deleted, failed to start, or exited by itself).
    enum Event: Equatable {
        case started(command: String, supervisor: Int32)
        case stopped
    }

    private(set) var since: Date?
    private(set) var lastError: String?
    var isOn: Bool { since != nil }
    var isStopping: Bool { process != nil && !isOn }
    /// Coming back on after a relaunch, waiting for the old copy to finish.
    var isResuming: Bool { resuming != nil }
    @ObservationIgnored var onEvent: ((Event) -> Void)?
    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var lifetime: FileHandle?
    @ObservationIgnored private var resuming: Task<Void, Never>?
    /// The previous app's supervisor for this switch, until it has ended. Kept
    /// when the switch is turned off while waiting, so turning it back on
    /// waits again instead of starting alongside it (#11).
    @ObservationIgnored private var previousOwner: PreviousOwner?
    @ObservationIgnored private var launchCount = 0

    private struct PreviousOwner {
        let pid: Int32
        let wait: Duration
        let isAlive: @Sendable (Int32) -> Bool
    }
    @ObservationIgnored private let helperURL: URL

    init(helperURL: URL = Bundle.main.executableURL!) { self.helperURL = helperURL }

    var detail: String {
        if let lastError { return lastError }
        guard let since else { return L("Off") }
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm"
        return L("On since %@", String(describing: formatter.string(from: since)))
    }

    func set(_ on: Bool, command: String) { on ? start(command) : stop() }
    func toggle(command: String) { set(!isOn, command: command) }

    /// Turns a switch that was on when the app last quit or crashed back on.
    /// The previous app's supervisor for it normally ends within about a
    /// second of that app ending (EOF, TERM, one-second grace, KILL). While it
    /// is still alive this waits, showing the switch as on, and starts the
    /// command only once that supervisor is gone, so the old and the new
    /// command never run at the same time. If it is still there after `wait`
    /// the switch keeps showing on with a "waiting" message and keeps
    /// checking (slower), never starting alongside it; turning the switch off
    /// cancels. Turning it back on before that supervisor has ended waits
    /// again the same way. The saved PID is only tested for existence, never
    /// signalled.
    func resume(command: String, after previous: Int32?, wait: Duration = .seconds(3),
                isAlive: @escaping @Sendable (Int32) -> Bool = SwitchRunner.processExists) {
        guard process == nil, since == nil, resuming == nil else { return }
        if let previous, previous > 0, previous != getpid() {
            previousOwner = PreviousOwner(pid: previous, wait: wait, isAlive: isAlive)
        }
        start(command)
    }

    /// Shows the switch as on and starts `command` only once `owner` has
    /// ended. Cancelling (turning the switch off) keeps `previousOwner`.
    private func waitForPreviousOwner(_ owner: PreviousOwner, then command: String) {
        since = Date()
        lastError = nil
        // Saved as on with the previous supervisor, so a quit while waiting
        // still resumes it next launch and that launch waits for it too.
        onEvent?(.started(command: command, supervisor: owner.pid))
        resuming = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            let deadline = clock.now + owner.wait
            var slow = false
            while owner.isAlive(owner.pid) {
                guard !Task.isCancelled, let runner = self else { return }
                if !slow, clock.now >= deadline {
                    slow = true
                    runner.lastError = L("Waiting for the previous copy to finish")
                }
                do { try await Task.sleep(for: slow ? .seconds(1) : .milliseconds(50)) } catch { return }
            }
            guard !Task.isCancelled, let self else { return }
            self.previousOwner = nil
            self.resuming = nil
            self.since = nil
            self.lastError = nil
            self.start(command)
        }
    }

    /// kill(pid, 0): the process exists (EPERM: it exists but is not ours).
    nonisolated static func processExists(_ pid: Int32) -> Bool {
        kill(pid, 0) == 0 || errno == EPERM
    }

    private func start(_ command: String) {
        // Stopping is asynchronous: do not overlap a new command with one draining.
        // A pending resume starts the command itself once the old copy is gone.
        guard process == nil, resuming == nil else { return }
        // Never alongside the previous app's copy, however the switch got here
        // (relaunch, or turned off and on again while still waiting for it).
        if let owner = previousOwner {
            if owner.isAlive(owner.pid) {
                waitForPreviousOwner(owner, then: command)
                return
            }
            previousOwner = nil
        }
        do {
            try SnippetDocument.validateSwitchCommand(command)
            let child = Process()
            let pipe = Pipe()
            _ = fcntl(pipe.fileHandleForWriting.fileDescriptor, F_SETFD, FD_CLOEXEC)
            child.executableURL = helperURL
            child.arguments = ["--switch-runner", command]
            child.standardInput = pipe
            child.standardOutput = FileHandle.nullDevice
            child.standardError = FileHandle.nullDevice
            launchCount += 1
            let launch = launchCount
            child.terminationHandler = { [weak self] child in
                let status = child.terminationStatus
                Task { @MainActor in self?.ended(launch: launch, status: status) }
            }
            try child.run()
            pipe.fileHandleForReading.closeFile()
            lifetime = pipe.fileHandleForWriting
            process = child
            since = Date()
            lastError = nil
            onEvent?(.started(command: command, supervisor: child.processIdentifier))
        } catch {
            since = nil
            lastError = L("Could not start: %@", String(describing: error.localizedDescription))
            onEvent?(.stopped)
        }
    }

    func stop() {
        resuming?.cancel()
        resuming = nil
        since = nil
        lastError = nil
        lifetime?.closeFile()
        lifetime = nil
        // Keep ownership until the supervisor has reaped the old command.
        onEvent?(.stopped)
    }

    private func ended(launch: Int, status: Int32) {
        guard launch == launchCount, process != nil else { return }
        let wasOn = isOn
        lifetime?.closeFile()
        lifetime = nil
        process = nil
        since = nil
        if wasOn {
            lastError = L("Stopped (exit %@)", String(describing: status))
            onEvent?(.stopped)
        }
    }

    deinit {
        resuming?.cancel()
        lifetime?.closeFile()
    }
}

/// Early executable mode, before AppModel/NSApplication. stdin is a lifetime
/// pipe owned solely by the app. EOF and reparenting detect quit/crash without
/// relying on kill-0 / recycled parent PIDs. Commands cannot inherit this pipe.
/// TERM the whole group, wait a one-second grace, then KILL the whole group and
/// reap its leader. Children deliberately daemonizing/escaping their group are
/// outside this contract (switches are foreground commands, not service managers).
enum SwitchSupervisor {
    static func run(command: String) -> Never {
        do { try SnippetDocument.validateSwitchCommand(command) } catch { exit(126) }
        let owner = getppid()
        guard fcntl(STDIN_FILENO, F_SETFL, O_NONBLOCK) == 0,
              fcntl(STDIN_FILENO, F_SETFD, FD_CLOEXEC) == 0 else { exit(126) }
        // Made before the command starts, so failing here runs nothing.
        let queue = kqueue()
        guard queue >= 0, fcntl(queue, F_SETFD, FD_CLOEXEC) == 0 else { exit(126) }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { exit(126) }
        defer { posix_spawnattr_destroy(&attributes) }
        guard posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETPGROUP)) == 0,
              posix_spawnattr_setpgroup(&attributes, 0) == 0 else { exit(126) }
        var actions: posix_spawn_file_actions_t?
        guard posix_spawn_file_actions_init(&actions) == 0 else { exit(126) }
        defer { posix_spawn_file_actions_destroy(&actions) }
        guard posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0) == 0,
              posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, "/dev/null", O_WRONLY, 0) == 0 else { exit(126) }
        let strings = ["/bin/zsh", "-c", command].map { argument in
            argument.withCString { strdup($0) }
        }
        defer { strings.forEach { free($0) } }
        var argv = strings + [nil]
        let environment = ProcessInfo.processInfo.environment.map { entry in
            "\(entry.key)=\(entry.value)".withCString { strdup($0) }
        }
        defer { environment.forEach { free($0) } }
        var envp = environment + [nil]
        var child: pid_t = 0
        let result = argv.withUnsafeMutableBufferPointer {
            let arguments = $0.baseAddress!
            return envp.withUnsafeMutableBufferPointer {
                posix_spawn(&child, "/bin/zsh", &actions, &attributes, arguments, $0.baseAddress!)
            }
        }
        guard result == 0 else { exit(126) }
        var status: Int32 = 0
        waitForEnd(of: child, owner: owner, queue: queue)
        close(queue)
        // Also remove surviving background descendants when the command exits.
        kill(-child, SIGTERM)
        usleep(1_000_000)
        kill(-child, SIGKILL)
        while waitpid(child, &status, 0) < 0 && errno == EINTR {}
        let signal = status & 0x7f
        exit(signal == 0 ? (status >> 8) & 0xff : 128 + signal)
    }

    /// `kevent(2)` with no timeout. `kevent` names both the struct and the
    /// call, so the call goes through a function-typed binding.
    private static func keventCall(_ queue: Int32, _ changes: UnsafePointer<kevent>?, _ changeCount: Int32,
                                   _ events: UnsafeMutablePointer<kevent>?, _ eventCount: Int32) -> Int32 {
        let call: (Int32, UnsafePointer<kevent>?, Int32, UnsafeMutablePointer<kevent>?, Int32,
                   UnsafePointer<timespec>?) -> Int32 = kevent
        return call(queue, changes, changeCount, events, eventCount, nil)
    }

    /// Sleeps in one `kevent` wait, with no timeout, until the switch has to
    /// end: the command's leader exited, the lifetime pipe reached EOF (or
    /// failed), or the owner is gone (exited, or this process was reparented).
    /// The leader is observed, never reaped, so its PID keeps reserving the
    /// group ID until after the last signal. Every watch is registered before
    /// the state is checked again, so an exit just before registering is not
    /// missed (ESRCH: already gone). If anything cannot be watched it returns,
    /// so the command is stopped rather than left running unwatched.
    private static func waitForEnd(of child: pid_t, owner: pid_t, queue: Int32) {
        let exitNote = UInt32(truncatingIfNeeded: NOTE_EXIT)
        guard watch(queue, UInt(STDIN_FILENO), filter: EVFILT_READ, fflags: 0),
              watch(queue, UInt(owner), filter: EVFILT_PROC, fflags: exitNote),
              watch(queue, UInt(child), filter: EVFILT_PROC, fflags: exitNote),
              getppid() == owner, !hasExited(child) else { return }
        var events: [kevent] = Array(repeating: kevent(), count: 3)
        while true {
            let count = events.withUnsafeMutableBufferPointer {
                keventCall(queue, nil, 0, $0.baseAddress, Int32($0.count))
            }
            if count < 0 {
                if errno == EINTR { continue }
                return
            }
            for event in events.prefix(Int(count)) {
                if event.flags & UInt16(truncatingIfNeeded: EV_ERROR) != 0 { return }
                // NOTE_EXIT of the leader or the owner.
                if event.filter != Int16(truncatingIfNeeded: EVFILT_READ) { return }
                if !lifetimePipeOpen() { return }
            }
            if getppid() != owner { return }
        }
    }

    /// Adds one watch. False if it cannot be added (ESRCH: the process is gone).
    private static func watch(_ queue: Int32, _ ident: UInt, filter: Int32, fflags: UInt32) -> Bool {
        var change = kevent(ident: ident, filter: Int16(truncatingIfNeeded: filter),
                            flags: UInt16(truncatingIfNeeded: EV_ADD | EV_ENABLE),
                            fflags: fflags, data: 0, udata: nil)
        while keventCall(queue, &change, 1, nil, 0) < 0 {
            if errno != EINTR { return false }
        }
        return true
    }

    /// The leader has exited, observed without reaping (WNOWAIT). A failing
    /// `waitid` counts as exited, as before.
    private static func hasExited(_ child: pid_t) -> Bool {
        while true {
            var info = siginfo_t()
            let result = waitid(P_PID, id_t(child), &info, WEXITED | WNOHANG | WNOWAIT)
            if result == 0 { return info.si_pid == child }
            if errno != EINTR { return true }
        }
    }

    /// One read of the lifetime pipe; whatever the owner wrote is ignored.
    /// False at EOF or on a read error.
    private static func lifetimePipeOpen() -> Bool {
        var buffer = [UInt8](repeating: 0, count: 64)
        let count = buffer.withUnsafeMutableBytes { Darwin.read(STDIN_FILENO, $0.baseAddress, $0.count) }
        if count > 0 { return true }
        if count == 0 { return false }
        return errno == EAGAIN || errno == EINTR
    }
}

/// All switch runners, and which of them the user left on (#11). The saved
/// list follows the runners: a switch is recorded when it starts and removed
/// when it is turned off, edited, deleted, fails to start or exits by itself.
/// Quitting stops the commands but keeps the list, so the next launch turns
/// the same switches back on. One-shot actions (copy, paste, execute) are
/// never recorded and never re-run.
@MainActor
@Observable
final class SwitchController {
    private(set) var runners: [Selection: SwitchRunner] = [:]
    @ObservationIgnored private let helperURL: URL
    @ObservationIgnored let resumeStore: SwitchResumeStore?
    @ObservationIgnored private var running: [Selection: SwitchResumeRecord] = [:]
    @ObservationIgnored private var quitting = false
    @ObservationIgnored private var resumed = false

    /// Without a `resumeStore` nothing is saved or resumed.
    init(helperURL: URL = Bundle.main.executableURL!, resumeStore: SwitchResumeStore? = nil) {
        self.helperURL = helperURL
        self.resumeStore = resumeStore
    }

    func runner(for selection: Selection) -> SwitchRunner {
        if let runner = runners[selection] { return runner }
        let runner = SwitchRunner(helperURL: helperURL)
        runner.onEvent = { [weak self] event in self?.record(event, for: selection) }
        runners[selection] = runner
        return runner
    }

    /// Once per launch, after the single-instance check: turns back on every
    /// saved switch that still exists with the same command, each once.
    /// Records that no longer match are dropped from the file.
    func resume(in document: SnippetDocument, wait: Duration = .seconds(3),
                isAlive: @escaping @Sendable (Int32) -> Bool = SwitchRunner.processExists) {
        guard !resumed, !quitting, let resumeStore else { return }
        resumed = true
        let saved = resumeStore.load()
        let plan = SwitchResumePlan.resumable(saved, in: document)
        running = Dictionary(plan.map { ($0.selection, $0.record) }, uniquingKeysWith: { first, _ in first })
        if plan.count != saved.count || Set(plan.map(\.record)) != Set(saved) { persist() }
        for item in plan {
            runner(for: item.selection).resume(command: item.command, after: item.record.supervisor,
                                               wait: wait, isAlive: isAlive)
        }
    }

    /// Application termination: stop every command but keep the saved list;
    /// the user did not turn these switches off.
    func stopAllForQuit() {
        quitting = true
        runners.values.forEach { $0.stop() }
    }

    private func record(_ event: SwitchRunner.Event, for selection: Selection) {
        guard !quitting else { return }
        switch event {
        case let .started(command, supervisor):
            let record = SwitchResumeRecord(category: selection.category, name: selection.name,
                                            command: command, supervisor: supervisor)
            guard running[selection] != record else { return }
            running[selection] = record
        case .stopped:
            guard running.removeValue(forKey: selection) != nil else { return }
        }
        persist()
    }

    private func persist() {
        guard let resumeStore else { return }
        let records = running.values.sorted { $0.fingerprint < $1.fingerprint }
        do { try resumeStore.save(records) } catch {
            // Never log commands or names; the switch itself keeps running.
            NSLog("Snippet Bar: could not save which switches are on (%@).", String(describing: (error as NSError).code))
        }
    }
}
