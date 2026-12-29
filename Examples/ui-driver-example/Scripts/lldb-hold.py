"""LLDB driver for Scripts/debug-demo.sh (iOS).

Waits for an iOS app in UIDriver's debug-session directory, attaches to its
pid, stops it in the Increment button's action for HOLD_SECONDS (default 8),
then clears the breakpoint and continues. Run inside LLDB:

    lldb --batch -o "script exec(open('Scripts/lldb-hold.py').read())"

with UIDRIVER_DEBUG_SESSIONS_DIR set to the session directory.
"""
import glob, json, os, time
import lldb

HOLD = float(os.environ.get("HOLD_SECONDS", "8"))
SESSIONS = os.environ["UIDRIVER_DEBUG_SESSIONS_DIR"]


def log(message):
    print(f"[lldb] {message}", flush=True)


def waiting_pid():
    end = time.time() + 600
    while time.time() < end:
        for path in glob.glob(os.path.join(SESSIONS, "ios-*.json")):
            try:
                return json.load(open(path))["pid"]
            except (OSError, ValueError, KeyError):
                pass
        time.sleep(0.2)
    raise SystemExit("[lldb] no iOS app waited for a debugger")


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
listener = lldb.SBListener("uidriver-debug-demo")
target = debugger.CreateTarget("")
error = lldb.SBError()
process = target.AttachToProcessWithID(listener, pid, error)
# Attaching consumes its own stop event. The process is normally stopped already.
if not error.Success() or (process.GetState() != lldb.eStateStopped and next_stop(listener, 30) != lldb.eStateStopped):
    raise SystemExit(f"[lldb] couldn't attach to {pid}: {error}")
log(f"attached: lldb -p {pid}")
# `count += 1` in `Button("Increment") { count += 1 }`. Resolves when the app's dylib loads.
# The line and column come from the app's source, so edits to it don't move the
# breakpoint off the handler. (The column matters: the line's start is the
# `Button(...)` call, which runs when the view redraws, after the count changed.)
def handler_location():
    # debug-demo.sh passes the path (this file runs through `exec`, without `__file__`).
    source = os.environ["DEMO_APP_SOURCE"]
    with open(source) as file:
        for number, text in enumerate(file, start=1):
            if 'Button("Increment")' in text and "count += 1" in text:
                return number, text.index("count += 1") + 1
    raise SystemExit("[lldb] couldn't find the Increment handler in " + source)

line, column = handler_location()
debugger.HandleCommand(f"breakpoint set --file DemoApp.swift --line {line} --column {column}")
process.Continue()

while True:
    state = next_stop(listener, 300)
    if state != lldb.eStateStopped:
        break
    if process.GetSelectedThread().GetStopReason() != lldb.eStopReasonBreakpoint:
        process.Continue()
        continue
    line = process.GetSelectedThread().GetFrameAtIndex(0).GetLineEntry()
    log(f"stopped at breakpoint DemoApp.swift:{line.GetLine()}:{line.GetColumn()}, holding {HOLD:g}s")
    time.sleep(HOLD)
    target.DeleteAllBreakpoints()
    log("continuing")
    process.Continue()
log("app exited" if state == lldb.eStateExited else f"state {state}, detaching")
if state != lldb.eStateExited:
    process.Detach()
