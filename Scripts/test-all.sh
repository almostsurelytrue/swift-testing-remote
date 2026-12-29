#!/bin/sh
# Runs the package's tests and the examples', and prints one line for each.
#
#   Scripts/test-all.sh            tests that need no simulator or emulator
#   Scripts/test-all.sh --devices  also builds the demo apps and runs ui-driver-example
#                                  on iOS simulators and Android emulators
#   Scripts/test-all.sh --xcui     also runs UITesting's tests on a simulator
#                                  (UITESTING_DESTINATION, default "platform=iOS Simulator,name=iPhone 18 Pro")
#
# Logs go to $TMPDIR/swift-testing-remote-tests. Exits non-zero if anything failed.
set -u
root="$(cd "$(dirname "$0")/.." && pwd)"
logs="${TMPDIR:-/tmp}/swift-testing-remote-tests"
mkdir -p "$logs"
devices=0
xcui=0
for argument in "$@"; do
  case "$argument" in
    --devices) devices=1 ;;
    --xcui) xcui=1 ;;
    *) echo "usage: $0 [--devices] [--xcui]" >&2; exit 2 ;;
  esac
done

failed=0
run() {
  name="$1"; shift
  log="$logs/$name.log"
  start=$(date +%s)
  if "$@" >"$log" 2>&1; then status=passed; else status=FAILED; failed=1; fi
  # Swift Testing prefixes some lines with a zero-width space.
  summary=$(LC_ALL=C sed 's/\xe2\x80\x8b//g' "$log" | grep -E "Test run with|TEST SUCCEEDED|TEST FAILED" | sed -E 's/^[^A-Za-z*]*//' | tr '\n' ';')
  printf '%-26s %-7s %4ss  %s\n' "$name" "$status" "$(($(date +%s) - start))" "$summary"
}

# Xcode's toolchain, not one earlier on PATH (swiftly's can't build against the macOS SDK).
run "swift-testing-remote" sh -c "cd '$root' && xcrun swift test"
for example in service-testing-example cli-testing-example; do
  run "$example" sh -c "cd '$root/Examples/$example' && xcrun swift test"
done

if [ "$devices" = 1 ]; then
  run "demo apps (build)" "$root/Examples/ui-driver-example/Scripts/build-apps.sh"
  run "ui-driver-example" sh -c "cd '$root/Examples/ui-driver-example' && xcrun swift test"
fi

if [ "$xcui" = 1 ]; then
  destination="${UITESTING_DESTINATION:-platform=iOS Simulator,name=iPhone 18 Pro}"
  run "UITesting" sh -c "cd '$root' && xcodebuild test -scheme UITesting -destination '$destination' -derivedDataPath '$logs/DD-uitesting'"
fi

echo "Logs: $logs"
exit "$failed"
