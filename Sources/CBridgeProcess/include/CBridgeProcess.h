#ifndef CBRIDGEPROCESS_H
#define CBRIDGEPROCESS_H

#include <stdbool.h>
#include <stdint.h>
#include <sys/types.h>

/// What the kernel reports about a process on this machine. Works for any process
/// owned by the same user, without root.
typedef struct {
  bool exists;
  /// A debugger is attached (`P_TRACED`).
  bool traced;
  /// The Mach task's suspend count, or -1 if it couldn't be read. A debugger
  /// suspends the task whenever it has it stopped (at a breakpoint, after an
  /// interrupt, right after attaching), as does SIGSTOP.
  int32_t suspendCount;
} CBPProcessInfo;

CBPProcessInfo cbp_process_info(pid_t pid);

/// Blocks until the child `pid` ends, and leaves it unreaped (a zombie), so its
/// pid can't be reused until the caller calls `waitpid` (which may take a moment
/// more to see it). Returns 0, or an errno.
int cbp_wait_for_exit(pid_t pid);

/// Whether `signal` still has its default action in this process. (In C because
/// `struct sigaction`'s handler field is named differently on every platform.)
bool cbp_signal_is_default(int signal);

#endif
