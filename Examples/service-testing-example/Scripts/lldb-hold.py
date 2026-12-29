"""LLDB driver for Scripts/debug-demo.sh.

Waits for a kv-server in ServiceDriver's debug-session directory, attaches to
its pid, stops it in Store.increment for HOLD_SECONDS (default 8), then clears
the breakpoint and continues. Run inside LLDB:

    lldb --batch -o "script exec(open('Scripts/lldb-hold.py').read())"

with SERVICEDRIVER_DEBUG_SESSIONS_DIR set to the session directory.
"""
import glob, json, os, time
import lldb

HOLD = float(os.environ.get("HOLD_SECONDS", "8"))
SESSIONS = os.environ["SERVICEDRIVER_DEBUG_SESSIONS_DIR"]


def log(message):
    print(f"[lldb] {message}", flush=True)


def waiting_pid():
    end = time.time() + 600
    while time.time() < end:
        for path in glob.glob(os.path.join(SESSIONS, "kv-server-*.json")):
            try:
                return json.load(open(path))["pid"]
            except (OSError, ValueError, KeyError):
                pass
        time.sleep(0.2)
    raise SystemExit("[lldb] no kv-server waited for a debugger")


def next_stop(listener, seconds):
    """The next real stop or exit, skipping stops LLDB restarts on its own."""
    end = time.time() + seconds
    event = lldb.SBEvent()
    while time.time() < end:
        if not listener.WaitForEvent(1, event) or not lldb.SBProcess.EventIsProcessEvent(event):
            continue
        state = lldb.SBProcess.GetStateFromEvent(event)
        if state == lldb.eStateStopped and not lldb.SBProcess.GetRestartedFromEvent(event):
            return state
        if state in (lldb.eStateExited, lldb.eStateDetached, lldb.eStateCrashed):
            return state
    return None


pid = waiting_pid()
debugger = lldb.debugger
debugger.SetAsync(True)
listener = lldb.SBListener("service-debug-demo")
target = debugger.CreateTarget("")
error = lldb.SBError()
process = target.AttachToProcessWithID(listener, pid, error)
# Attaching consumes its own stop event. The process is normally stopped already.
if not error.Success() or (process.GetState() != lldb.eStateStopped and next_stop(listener, 30) != lldb.eStateStopped):
    raise SystemExit(f"[lldb] couldn't attach to {pid}: {error}")
log(f"attached: lldb -p {pid}")
# The line marked `// debug-demo breakpoint` in Store.increment.
debugger.HandleCommand("breakpoint set --file KVServer.swift --source-pattern-regexp 'debug-demo breakpoint'")
process.Continue()

while True:
    state = next_stop(listener, 300)
    if state != lldb.eStateStopped:
        break
    # Requests run on the server's client threads, not necessarily the selected one.
    stopped = [t for t in process if t.GetStopReason() == lldb.eStopReasonBreakpoint]
    if not stopped:
        process.Continue()
        continue
    line = stopped[0].GetFrameAtIndex(0).GetLineEntry()
    log(f"stopped at breakpoint KVServer.swift:{line.GetLine()} on thread {stopped[0].GetIndexID()}, holding {HOLD:g}s")
    time.sleep(HOLD)
    target.DeleteAllBreakpoints()
    log("continuing")
    process.Continue()
log("server exited" if state == lldb.eStateExited else f"state {state}, detaching")
if state != lldb.eStateExited:
    process.Detach()
