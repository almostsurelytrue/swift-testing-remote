#!/bin/sh
# Runs UIBridge's DebuggerHoldDemo while LLDB stops the app for 8
# seconds. The test polls the app with one-second waits the whole time. They
# hold while the app is stopped instead of failing.
#
#   Scripts/hold-demo.sh    (UITESTING_DESTINATION picks the simulator)
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"
project="$here/Examples/UIBridge/UIBridge.xcodeproj"
destination="${UITESTING_DESTINATION:-platform=iOS Simulator,name=iPhone 18 Pro}"
derived="${DERIVED_DATA:-${TMPDIR:-/tmp}/uitesting-hold-demo}"

xcodebuild build-for-testing -project "$project" -scheme DemoApp \
  -destination "$destination" -derivedDataPath "$derived" -quiet

# Stop the app 4 seconds after it starts, for 8 seconds, then let it go.
(
  pid=""
  for _ in $(seq 1 1200); do
    pid="$(pgrep -f 'DemoApp\.app/DemoApp.*-HoldDemo' | head -1 || true)"
    [ -n "$pid" ] && break
    sleep 0.1
  done
  if [ -z "$pid" ]; then
    echo "hold-demo: the app never started" >&2
    exit 1
  fi
  sleep 4
  echo "hold-demo: stopping pid $pid in LLDB for 8 s"
  xcrun lldb --batch -o "process attach -p $pid" -o "script import time; time.sleep(8)" -o "process detach" >/dev/null 2>&1
  echo "hold-demo: detached, and the app runs again"
) &
helper=$!

status=0
TEST_RUNNER_UITESTING_HOLD_DEMO=1 xcodebuild test-without-building -project "$project" -scheme DemoApp \
  -destination "$destination" -derivedDataPath "$derived" \
  "-only-testing:DemoAppUITests/DebuggerHoldDemo" || status=$?
wait "$helper" || status=1
exit "$status"
