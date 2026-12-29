// For waitid and sigaction in glibc's strict modes.
#if defined(__linux__) && !defined(_GNU_SOURCE)
#define _GNU_SOURCE
#endif

#include "CBridgeProcess.h"

#include <errno.h>
#include <signal.h>
#include <sys/wait.h>

#if defined(__APPLE__)
#include <sys/event.h>
#include <unistd.h>

// Not waitid(WEXITED | WNOWAIT): on macOS that also returns, at once and every
// time, for a child that's only stopped (CLD_STOPPED).
int cbp_wait_for_exit(pid_t pid) {
  int queue = kqueue();
  if (queue < 0) {
    return errno;
  }
  struct kevent change;
  struct kevent event;
  EV_SET(&change, pid, EVFILT_PROC, EV_ADD | EV_ONESHOT, NOTE_EXIT, 0, NULL);
  int result = 0;
  // ESRCH: it has ended already.
  if (kevent(queue, &change, 1, NULL, 0, NULL) != 0) {
    result = errno == ESRCH ? 0 : errno;
  } else {
    int count;
    do {
      count = kevent(queue, NULL, 0, &event, 1, NULL);
    } while (count < 0 && errno == EINTR);
    result = count < 0 ? errno : 0;
  }
  close(queue);
  return result;
}
#else
int cbp_wait_for_exit(pid_t pid) {
  siginfo_t info;
  while (waitid(P_PID, (id_t)pid, &info, WEXITED | WNOWAIT) != 0) {
    if (errno != EINTR) {
      return errno;
    }
  }
  return 0;
}
#endif

bool cbp_signal_is_default(int signal) {
  struct sigaction current;
  return sigaction(signal, NULL, &current) == 0 && !(current.sa_flags & SA_SIGINFO) &&
         current.sa_handler == SIG_DFL;
}

#if defined(__APPLE__)

#include <mach/mach.h>
#include <sys/sysctl.h>

CBPProcessInfo cbp_process_info(pid_t pid) {
  CBPProcessInfo result = {.exists = false, .traced = false, .suspendCount = -1};
  struct kinfo_proc info;
  size_t size = sizeof info;
  int mib[4] = {CTL_KERN, KERN_PROC, KERN_PROC_PID, pid};
  if (sysctl(mib, 4, &info, &size, NULL, 0) != 0 || size == 0 || info.kp_proc.p_pid != pid ||
      info.kp_proc.p_stat == SZOMB) {
    return result;
  }
  result.exists = true;
  result.traced = (info.kp_proc.p_flag & P_TRACED) != 0;

  // A task name port is enough for task_info, and is available for processes
  // owned by the same user.
  mach_port_t task = MACH_PORT_NULL;
  if (task_name_for_pid(mach_task_self(), pid, &task) == KERN_SUCCESS) {
    struct mach_task_basic_info basic;
    mach_msg_type_number_t count = MACH_TASK_BASIC_INFO_COUNT;
    if (task_info(task, MACH_TASK_BASIC_INFO, (task_info_t)&basic, &count) == KERN_SUCCESS) {
      result.suspendCount = basic.suspend_count;
    }
    mach_port_deallocate(mach_task_self(), task);
  }
  return result;
}

#elif defined(__linux__)

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

// Linux reports both in /proc/<pid>/status: `TracerPid` is the debugger's pid
// (0 for none), and a debugger stops a process in "tracing stop" (`t`), as
// SIGSTOP without one stops it in `T`. Either counts as one suspension.
CBPProcessInfo cbp_process_info(pid_t pid) {
  CBPProcessInfo result = {.exists = false, .traced = false, .suspendCount = -1};
  char path[64];
  snprintf(path, sizeof path, "/proc/%d/status", (int)pid);
  FILE *file = fopen(path, "re");
  if (!file) {
    return result;
  }
  char line[256];
  char state = 0;
  long tracer = 0;
  while (fgets(line, sizeof line, file)) {
    if (strncmp(line, "State:", 6) == 0) {
      const char *value = line + 6;
      while (*value == ' ' || *value == '\t') {
        value++;
      }
      state = *value;
    } else if (strncmp(line, "TracerPid:", 10) == 0) {
      tracer = strtol(line + 10, NULL, 10);
    }
  }
  fclose(file);
  if (state == 0 || state == 'Z' || state == 'X') {
    return result;
  }
  result.exists = true;
  result.traced = tracer != 0;
  result.suspendCount = (state == 't' || state == 'T') ? 1 : 0;
  return result;
}

#else
#error "CBridgeProcess supports macOS and Linux."
#endif
