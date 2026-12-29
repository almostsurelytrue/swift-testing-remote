#!/bin/sh
# Builds the demo app into .build: the iOS DemoApp from ../UIBridge
# (xcodebuild) and AndroidDemoApp (Android SDK tools, no Gradle).
#
#   Scripts/build-apps.sh                             both platforms
#   Scripts/build-apps.sh android                     just one
#   UIDRIVER_TARGETS=ios Scripts/build-apps.sh        those the tests will run on
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"
if [ $# = 0 ]; then
  # Unquoted on purpose: one argument per platform.
  set -- $(echo "${UIDRIVER_TARGETS:-ios,android}" | tr ',A-Z' ' a-z')
fi
for platform in "$@"; do
  case "$platform" in
    ios)
      xcodebuild build -project "$here/../UIBridge/UIBridge.xcodeproj" -scheme DemoApp \
        -destination "generic/platform=iOS Simulator" -derivedDataPath "$here/.build/ios" -quiet
      echo "$here/.build/ios/Build/Products/Debug-iphonesimulator/DemoApp.app"
      ;;
    android)
      "$here/AndroidDemoApp/build.sh" "$here/.build/android"
      ;;
    *)
      echo "usage: $0 [ios] [android]" >&2
      exit 2
      ;;
  esac
done
