# ui-driver-example

One UI test suite that runs on iOS and Android, built with [UIDriver](../../Documentation/UIDriver.md).

```sh
export UIDRIVER_TARGETS=ios,android    # or just one of them
Scripts/build-apps.sh                  # builds the demo apps
xcrun swift test                       # runs every test on every platform
```

The iOS app is in [`../UIBridge`](../UIBridge), and the Android one is in [`AndroidDemoApp`](AndroidDemoApp) and builds without Gradle. Both use the same identifiers and text, so the test bodies don't know which platform they're on. [`Sources/DemoApp`](Sources/DemoApp/DemoApp.swift) describes them to the driver.

## The tests

| File | Shows |
|---|---|
| [`DemoAppTests`](Tests/DemoAppUITests/DemoAppTests.swift) | The basics: taps, typing, waits, launch options, and how failures look |
| [`CounterScreenTests`](Tests/DemoAppUITests/CounterScreenTests.swift) | Queries, snapshots, relaunching, and attachments |
| [`ShowcaseTests`](Tests/DemoAppUITests/ShowcaseTests.swift) | One test per feature: controls, scrolling, gestures, permissions, deep links, dark mode, location, recordings, and more |
| [`SessionTests`](Tests/DemoAppUITests/SessionTests.swift) | Shared launches and waiting for the app to be idle |
| [`CrossPlatformShowcaseTests`](Tests/DemoAppUITests/CrossPlatformShowcaseTests.swift) | Comparing both platforms in one test, and screen objects |
| [`DebuggerTests`](Tests/DemoAppUITests/DebuggerTests.swift) | Waits that hold at a breakpoint |

What a platform can't do is recorded as a known issue on that platform only.

## Debugging

```sh
Scripts/debug-demo.sh    # LLDB and jdb stop the apps mid-test, and the waits hold
UIDRIVER_DEBUG_APP=1 xcrun swift test --filter "increments the count"    # attach your own
```

## Managing devices

```sh
xcrun swift run uidriver devices     # simulators and emulators, and whether they're running
xcrun swift run uidriver sessions    # apps waiting for a debugger
xcrun swift run uidriver shutdown    # stop the ones not in use
xcrun swift run uidriver clean       # delete the ones not in use
```
