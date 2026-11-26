#ifndef C_SNIPPET_BAR_LINUX_H
#define C_SNIPPET_BAR_LINUX_H

// Linux-only system calls the switch supervisor needs and Swift cannot call
// directly (variadic prctl, raw pidfd syscalls, fork-and-exec). Built only by
// the Linux package manifest.

#include <sys/types.h>

/// Blocks SIGTERM, SIGINT, SIGHUP and SIGCHLD in the calling thread (call it
/// before any other thread exists, so every later thread inherits the mask)
/// and resets SIGCHLD to its default action. 0 on success, -1 with errno.
int sb_block_supervisor_signals(void);

/// Closes every descriptor from `first` up: a long-lived supervisor must not
/// keep pipes or files its starter inherited (a caller reading our output
/// would otherwise never see EOF).
void sb_close_inherited_descriptors(int first);

/// PR_SET_CHILD_SUBREAPER: orphaned descendants are re-parented to this
/// process, so it can wait for all of them. 0, or -1 with errno.
int sb_become_subreaper(void);

/// The guardian's one blocking wait (signalfd + poll, no timer). Reaps
/// adopted orphans meanwhile, never `child`. Returns 1 once `child` has
/// exited by itself, 2 on SIGTERM/SIGINT/SIGHUP, 3 when `control_fd` becomes
/// readable or hung up (the supervisor stopped it or died), -1 on failure.
int sb_guardian_wait(int control_fd, pid_t child);

/// Ends the command's whole group: SIGTERM, one second, SIGKILL, then a
/// blocking wait until every process of the group is reaped (ECHILD).
/// Returns the leader's wait status, or -1 if it was not seen.
int sb_guardian_finish(pid_t child);

/// Sleeps until one of the blocked signals arrives and returns its number
/// (sigwaitinfo, retried on EINTR). -1 with errno on failure.
int sb_wait_supervisor_signal(void);

/// Forks `/bin/sh -c command` as the leader of a new process group, with
/// stdin/stdout/stderr on /dev/null, an empty signal mask and
/// PR_SET_PDEATHSIG(SIGKILL), so the leader dies with this process even if
/// it is killed with SIGKILL (the rest of its group is the guardian's job,
/// see sb_guardian_finish). Returns the child's PID, or -1 with errno.
pid_t sb_spawn_switch_command(const char *command, char *const envp[]);

/// 1 once `child` has exited (observed with WNOWAIT, so it stays unreaped and
/// its PID keeps reserving the group ID), 0 while it runs. A failing waitid
/// counts as exited.
int sb_has_exited(pid_t child);

/// pidfd_open(2). -1 with errno (ESRCH: no such process; ENOSYS: kernel < 5.3).
int sb_pidfd_open(pid_t pid);

/// pidfd_send_signal(2). -1 with errno (ESRCH: that process has exited).
int sb_pidfd_send_signal(int pidfd, int signal);

/// pipe2(fds, O_CLOEXEC). 0, or -1 with errno.
int sb_pipe_cloexec(int fds[2]);

/// posix_spawnattr flag that starts the child in a new session.
short sb_posix_spawn_setsid(void);

#endif
