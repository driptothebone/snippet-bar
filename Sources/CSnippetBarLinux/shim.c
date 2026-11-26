#ifdef __linux__
#define _GNU_SOURCE
#include "CSnippetBarLinux.h"

#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>
#include <poll.h>
#include <sys/prctl.h>
#include <sys/signalfd.h>
#include <sys/syscall.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#ifndef SYS_pidfd_open
#define SYS_pidfd_open 434
#endif
#ifndef SYS_pidfd_send_signal
#define SYS_pidfd_send_signal 424
#endif
#ifndef SYS_close_range
#define SYS_close_range 436
#endif

static void supervisor_signals(sigset_t *set) {
    sigemptyset(set);
    sigaddset(set, SIGTERM);
    sigaddset(set, SIGINT);
    sigaddset(set, SIGHUP);
    sigaddset(set, SIGCHLD);
}

int sb_block_supervisor_signals(void) {
    // An inherited SIG_IGN for SIGCHLD would auto-reap the command and break waitid.
    if (signal(SIGCHLD, SIG_DFL) == SIG_ERR) return -1;
    sigset_t set;
    supervisor_signals(&set);
    int result = pthread_sigmask(SIG_BLOCK, &set, NULL);
    if (result != 0) {
        errno = result;
        return -1;
    }
    return 0;
}

void sb_close_inherited_descriptors(int first) {
    if (first < 0) first = 0;
    if (syscall(SYS_close_range, (unsigned int)first, ~0U, 0U) == 0) return;
    long limit = sysconf(_SC_OPEN_MAX); // kernels before 5.9
    if (limit < 0 || limit > 65536) limit = 65536;
    for (int fd = first; fd < limit; fd++) close(fd);
}

int sb_become_subreaper(void) { return prctl(PR_SET_CHILD_SUBREAPER, 1L, 0L, 0L, 0L); }

int sb_wait_supervisor_signal(void) {
    sigset_t set;
    supervisor_signals(&set);
    for (;;) {
        siginfo_t info;
        int signal_number = sigwaitinfo(&set, &info);
        if (signal_number >= 0) return signal_number;
        if (errno != EINTR) return -1;
    }
}

pid_t sb_spawn_switch_command(const char *command, char *const envp[]) {
    pid_t parent = getpid();
    pid_t child = fork();
    if (child != 0) {
        // Also set in the parent, so the group exists before anyone signals it.
        if (child > 0) (void)setpgid(child, child);
        return child;
    }
    // Child: only async-signal-safe calls until execve.
    if (setpgid(0, 0) != 0) _exit(126);
    if (prctl(PR_SET_PDEATHSIG, SIGKILL) != 0) _exit(126);
    // The supervisor died before PR_SET_PDEATHSIG took effect: never run unwatched.
    if (getppid() != parent) _exit(126);
    int null_fd = open("/dev/null", O_RDWR | O_CLOEXEC);
    if (null_fd < 0) _exit(126);
    if (dup2(null_fd, 0) < 0 || dup2(null_fd, 1) < 0 || dup2(null_fd, 2) < 0) _exit(126);
    if (null_fd > 2) close(null_fd);
    sigset_t empty;
    sigemptyset(&empty);
    if (sigprocmask(SIG_SETMASK, &empty, NULL) != 0) _exit(126);
    char *const argv[] = {"/bin/sh", "-c", (char *)command, NULL};
    execve("/bin/sh", argv, envp);
    _exit(127);
}

int sb_has_exited(pid_t child) {
    for (;;) {
        siginfo_t info;
        info.si_pid = 0;
        if (waitid(P_PID, (id_t)child, &info, WEXITED | WNOHANG | WNOWAIT) == 0) return info.si_pid == child;
        if (errno != EINTR) return 1;
    }
}

/// Reaps adopted orphans that are not `child`. 1 once `child` has exited (left
/// unreaped, so its PID keeps reserving the group ID), 0 while it runs.
static int leader_exited_reaping_others(pid_t child) {
    for (;;) {
        siginfo_t info;
        info.si_pid = 0;
        if (waitid(P_ALL, 0, &info, WEXITED | WNOHANG | WNOWAIT) != 0) {
            if (errno == EINTR) continue;
            return errno == ECHILD; // no children left: the leader is gone
        }
        if (info.si_pid == 0) return 0;
        if (info.si_pid == child) return 1;
        int ignored;
        while (waitpid(info.si_pid, &ignored, 0) < 0 && errno == EINTR) {}
    }
}

int sb_guardian_wait(int control_fd, pid_t child) {
    sigset_t set;
    supervisor_signals(&set);
    int signals = signalfd(-1, &set, SFD_CLOEXEC);
    if (signals < 0) return -1;
    int result = -1;
    for (;;) {
        if (leader_exited_reaping_others(child)) { result = 1; break; }
        struct pollfd watch[2] = {{signals, POLLIN, 0}, {control_fd, POLLIN, 0}};
        if (poll(watch, 2, -1) < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (watch[1].revents != 0) { result = 3; break; } // supervisor closed it (or died)
        if (watch[0].revents & POLLIN) {
            struct signalfd_siginfo info;
            ssize_t count = read(signals, &info, sizeof info);
            if (count == (ssize_t)sizeof info && info.ssi_signo != SIGCHLD) { result = 2; break; }
        }
    }
    close(signals);
    return result;
}

static void sleep_one_second(void) {
    struct timespec left = {1, 0};
    while (nanosleep(&left, &left) != 0 && errno == EINTR) {}
}

int sb_guardian_finish(pid_t child) {
    // Also removes background processes the command left in its group.
    kill(-child, SIGTERM);
    sleep_one_second();
    kill(-child, SIGKILL);
    // Blocks until every process of the group is reaped (they are our
    // children: we adopt orphans). ECHILD means the group is empty.
    int leader_status = -1;
    for (;;) {
        int status = 0;
        pid_t reaped = waitpid(-child, &status, 0);
        if (reaped < 0) {
            if (errno == EINTR) continue;
            break;
        }
        if (reaped == child) leader_status = status;
    }
    return leader_status;
}

int sb_pidfd_open(pid_t pid) { return (int)syscall(SYS_pidfd_open, pid, 0); }

int sb_pidfd_send_signal(int pidfd, int signal) {
    return (int)syscall(SYS_pidfd_send_signal, pidfd, signal, NULL, 0);
}

int sb_pipe_cloexec(int fds[2]) { return pipe2(fds, O_CLOEXEC); }

short sb_posix_spawn_setsid(void) { return POSIX_SPAWN_SETSID; }
#endif
