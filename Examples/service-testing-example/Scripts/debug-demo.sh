#!/bin/sh
# Debugs kv-server in the middle of a test.
#
# DebuggerTests launch the server suspended, waiting for a debugger.
# ServiceDriver publishes it in a debug-session directory, where a scripted
# LLDB finds it, attaches, and stops it in Store.increment for 8 seconds. The
# test's INCR has a 3-second timeout and passes only because the driver holds
# it while the server is paused.
#
#   Scripts/debug-demo.sh
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/service-debug.XXXXXX")"
export SERVICEDRIVER_DEBUG_SESSIONS_DIR="$work/sessions"

# Xcode's Swift and LLDB: a toolchain earlier on PATH (swiftly, say) may not
# match the SDK, and its LLDB is slow to attach to simulator apps.
swift="${SWIFT:-xcrun swift}"
$swift build --build-tests --package-path "$here" -q
xcrun lldb --batch -o "script exec(open('$here/Scripts/lldb-hold.py').read())" >"$work/lldb.log" 2>&1 &
lldb_pid=$!

status=0
SERVICEDRIVER_DEBUGGER_DEMO=1 $swift test --skip-build --package-path "$here" --filter DebuggerTests || status=$?
wait "$lldb_pid" || true
grep -h '^\[' "$work/lldb.log" || cat "$work/lldb.log"
exit "$status"
