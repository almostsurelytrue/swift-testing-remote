# Architecture

Tests run on the Mac. The thing under test, an app, a server, or a command-line program, runs in its own process.

```mermaid
flowchart BT
    bridge["<b>TestingBridge</b><br/>processes, leases, waits, transcripts"]
    driver["<b>UIDriver</b><br/>elements, actions, the .uiTest trait"]
    ios["<b>UIDriverIOS</b>"]
    android["<b>UIDriverAndroid</b>"]
    ui["ui-driver-example"]
    service["service-testing-example"]
    cli["cli-testing-example"]

    driver --> bridge
    ios --> driver
    android --> driver
    ui --> ios
    ui --> android
    service --> bridge
    cli --> bridge
```

- **The bridge** knows nothing about UI. The server and command-line examples use it directly.
- **The driver** is platform-neutral. It's tested against an in-memory backend, with no devices.
- **Backends** plug a platform into the driver and don't know about each other.

Two products stand apart. `UIDriverApp` is linked by the app under test, not by tests. `UITesting` wraps XCUIAutomation, runs inside an Xcode UI-test target, and shares no code with the others.

The bridge and the driver each have two modules: a core without Swift Testing, for backends and tools (`BridgeCore`, `UIDriver`), and the Swift Testing integration (`TestingBridge`, `UIDriverTesting`).

## How a UI test runs

1. The `.uiTest` trait merges the suite's configuration with the test's.
2. `launch(on:)` leases a device, installs the app if needed, applies settings and permissions, launches it, and waits until it's in front.
3. Each action waits for its element to exist, be enabled, stop moving, and be reachable by touch. Then the backend injects the input.
4. When the test case ends, the trait collects diagnostics if it failed, restores device settings, ends the app, and releases the device.

The test body, not the trait, picks the device, because Swift Testing doesn't show a test case's arguments to traits.

## Key ideas

**Devices are leased.** `ResourcePool` gives each test case a device of its own, using file locks so that several test processes can share a pool. It prefers devices that are already booted and creates more up to a limit. Managed devices live in `~/Library/Developer/UIDriver`, where Xcode and Android Studio don't see them.

**Time at a breakpoint doesn't count.** A `TargetStateProvider` says whether a debugger has the target stopped, and `HoldGate` extends every wait by the time it was. There are two providers:

- `LocalProcessState` asks the kernel. A simulator app is a Mac process, so this covers iOS as well as servers and command-line programs.
- `JDWPDebugProxy` sits between a Java debugger and an Android app, and keeps count of the suspends and resumes that pass through.

**One element model.** Accessibility identifiers and Android resource IDs both become `identifier`. Labels, text, and content descriptions become `label`. Frames stay in the backend's own coordinates.

**Everything is recorded.** A `Transcript` keeps each command and its timing. A failing test gets it as an attachment.

**Failures carry the caller's line.** Actions capture their call site and throw errors that know it, so a failure inside a helper is reported at the test's line.

**Input is never repeated.** If a connection breaks after input was sent, the action fails instead of trying again: a second attempt could tap or type twice.

## Backends

| | iOS | Android |
|---|---|---|
| Devices | `simctl`, in a private device set | `avdmanager` and `emulator`, in a private AVD home |
| Screen | AccessibilityPlatformTranslation | An on-device UiAutomation agent |
| Input | SimulatorKit | The same agent |
| Debugger | LLDB, by process ID | `jdb`, through the JDWP proxy |

The Android agent is a small instrumentation APK that the backend builds from source on first use. It keeps one UiAutomation connection open, so a snapshot takes milliseconds, while `uiautomator dump` takes about two seconds.

### Adding a platform

Create a package that implements `DevicePlatform` and `Device`, and leases devices through a `ResourcePool`. See [Writing a backend](UIDriver.md#writing-a-backend). Nothing in `UIDriver` needs to change.

## Platform behavior worth knowing

**Tools**

- Use Xcode's toolchain (`xcrun swift`, `xcrun lldb`). Another toolchain earlier on `PATH` can't build against the macOS SDK.
- `swift test` holds output until the run ends, so apps waiting for a debugger are also listed in files (`uidriver sessions` prints them).
- Capture `#line` outside `#expect(…)`. Inside, it's the macro expansion's line.

**iOS simulators**

- Xcode's Device Hub attaches to every booted simulator in the default device set and swallows injected keys. That's why managed simulators use a private set.
- System alerts ignore taps while they animate in.
- Pasting part of a word makes iOS add spaces around it.

**Android emulators**

- Android reverts a rotation once a portrait-only app, like the launcher, comes to the front. Settings are restored before the app ends.
- `pidof` can miss an app that's still starting, so processes are checked by ID.
- An emulator that boots on a busy machine may show "System UI isn't responding" over every app. The backend closes such dialogs and turns them off.
- If `jdb` answers `cont` with "Nothing suspended", use `resume`.

**Idle synchronization**

- An app can report that it's idle before a tap reaches its handler, so idle has to last 150 ms after input. Mark work as busy before the action returns.
