#!/bin/sh
# Debugs the demo app on iOS and Android at once, from one test suite.
#
# DebuggerTests launch the app waiting for a debugger on each platform.
# UIDriver publishes each waiting app in a debug-session directory, where two
# scripted debuggers find them: LLDB attaches to the iOS app by pid, and jdb
# attaches to the Android app through UIDriver's JDWP proxy. Each stops the
# app in the Increment handler for 8 seconds while the test sits in a
# 3-second wait, which passes only because UIDriver holds it.
#
#   Scripts/debug-demo.sh            # both platforms
#   UIDRIVER_TARGETS=android Scripts/debug-demo.sh
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d "${TMPDIR:-/tmp}/uidriver-debug.XXXXXX")"
export UIDRIVER_DEBUG_SESSIONS_DIR="$work/sessions"
targets="${UIDRIVER_TARGETS:-ios,android}"

# Xcode's Swift and LLDB: a toolchain earlier on PATH (swiftly, say) may not
# match the SDK, and its LLDB is slow to attach to simulator apps.
swift="${SWIFT:-xcrun swift}"
$swift build --build-tests --package-path "$here" -q
pids=""
case "$targets" in *ios*)
  DEMO_APP_SOURCE="$here/../UIBridge/App/DemoApp.swift" \
    xcrun lldb --batch -o "script exec(open('$here/Scripts/lldb-hold.py').read())" >"$work/lldb.log" 2>&1 &
  pids="$pids $!" ;;
esac
case "$targets" in *android*)
  "$here/Scripts/jdb-hold.py" "$UIDRIVER_DEBUG_SESSIONS_DIR" >"$work/jdb.log" 2>&1 &
  pids="$pids $!" ;;
esac

status=0
UIDRIVER_DEBUGGER_DEMO=1 UIDRIVER_TARGETS="$targets" UIDRIVER_ANDROID_POOL_SIZE="${UIDRIVER_ANDROID_POOL_SIZE:-1}" \
  $swift test --skip-build --package-path "$here" --filter DebuggerTests || status=$?
for pid in $pids; do wait "$pid" || true; done
for log in "$work"/lldb.log "$work"/jdb.log; do
  [ -f "$log" ] && grep -h '^\[' "$log"
done
exit "$status"
