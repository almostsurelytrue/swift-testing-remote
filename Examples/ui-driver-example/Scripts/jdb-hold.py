#!/usr/bin/env python3
"""jdb driver for Scripts/debug-demo.sh (Android).

Waits for an Android app in UIDriver's debug-session directory, attaches jdb
with the session's command (through UIDriver's JDWP proxy), stops the app in
the Increment button's click handler for HOLD_SECONDS (default 8), then
clears the breakpoint and continues. With HOLD_POLICY=thread the breakpoint
suspends only the thread that hits it (the main thread) instead of the VM.

    Scripts/jdb-hold.py <debug-session directory>
"""
import glob, json, os, re, subprocess, sys, threading, time

sessions = sys.argv[1]
hold = float(os.environ.get("HOLD_SECONDS", "8"))
policy = "thread " if os.environ.get("HOLD_POLICY") == "thread" else ""
here = os.path.dirname(os.path.abspath(__file__))
source = os.path.join(here, "../AndroidDemoApp/src/dev/experiment/demoapp/MainActivity.java")
line = next(number for number, text in enumerate(open(source), 1) if "count += 1;" in text)
location = f"dev.experiment.demoapp.MainActivity:{line}"


def log(message):
    print(f"[jdb] {message}", flush=True)


command = None
deadline = time.time() + 600
while command is None and time.time() < deadline:
    for path in glob.glob(os.path.join(sessions, "android-*.json")):
        try:
            command = json.load(open(path))["command"]
        except (OSError, ValueError):
            pass
    time.sleep(0.2)
if command is None:
    sys.exit("[jdb] no Android app waited for a debugger")

jdb = subprocess.Popen(command, stdin=subprocess.PIPE,
                       stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, bufsize=0)
output = []


def read():
    while (character := jdb.stdout.read(1)):
        output.append(character)


threading.Thread(target=read, daemon=True).start()


def wait_for(pattern, timeout):
    end = time.time() + timeout
    while time.time() < end:
        if re.search(pattern, "".join(output)):
            return True
        time.sleep(0.1)
    return False


def send(command):
    jdb.stdin.write(command + "\n")
    jdb.stdin.flush()


if not wait_for(r"Initializing jdb", 30):
    sys.exit(f"[jdb] couldn't attach: {''.join(output)}")
log(f"attached: {' '.join(command)}")
send(f"stop {policy}at {location}")
if wait_for(r"Breakpoint hit", 300):
    log(f"stopped at breakpoint MainActivity.java:{line}, holding {hold:g}s")
    time.sleep(hold)
    send(f"clear {location}")
    # Not `cont`: after an event on another thread (one dying, say) jdb forgets
    # its current thread, answers `cont` with "Nothing suspended.", and leaves
    # a thread-policy breakpoint's thread stopped. `resume` resumes them all.
    send("resume")
    log("continuing")
wait_for(r"application exited|disconnected", 120)
log("app exited")
if os.environ.get("JDB_TRANSCRIPT"):
    for text in "".join(output).splitlines():
        log(f"| {text}")
try:
    send("quit")
except BrokenPipeError:
    pass
