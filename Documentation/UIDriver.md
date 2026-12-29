# UIDriver

UI tests for iOS and Android, written once in Swift Testing.

```swift
@Suite(.uiTest(.myApp))
struct CounterTests {

    @Test(arguments: DeviceTarget.enabled([.iOS, .android]))
    func increments(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app.buttons["Increment"].tap()
        try await app[id: "countLabel"].wait(until: .label("Count: 1"))
    }
}
```

## Getting started

1. [Add the package](../README.md#installation) to a test target, with the products `UIDriverTesting` and the backends you need: `UIDriverIOS`, `UIDriverAndroid`, or both.

2. Describe your app. Build it yourself first, since the driver only installs it:

   ```swift
   import Foundation
   import UIDriverAndroid
   import UIDriverIOS
   import UIDriverTesting

   extension TestApp {
       static let myApp = TestApp("MyApp", [
           .iOS(app: URL(fileURLWithPath: "/path/to/MyApp.app")),
           .android(apk: URL(fileURLWithPath: "/path/to/MyApp.apk"), package: "com.example.myapp", activity: ".MainActivity"),
       ])
   }
   ```

3. Write tests that import `Testing` and `UIDriverTesting`, and run `xcrun swift test`. Devices are created on first use.

## Finding elements

```swift
app[id: "countLabel"]                                  // any type, by identifier
app.buttons["Increment"]                               // by identifier, label, or title
app.buttons[label: "Increment"]                        // by label
app.cells.containing(.label("Milk")).first             // a row with this label inside
app.textFields.matching(.enabled).element(boundBy: 1)  // filtered, then by position
app[id: "form"].descendants(matching: .textField).first
```

An identifier is an `accessibilityIdentifier` on iOS, and a resource ID or Compose `testTag` on Android.

## Waiting

Actions wait for their element, so most tests need no explicit waits.

```swift
try await label.wait(until: .label("Done") && .isVisible)
try await app.cells.wait(until: .count(atLeast: 3))
let text = try await label.read(\.label)               // waits for it to exist
```

To check what an action did, use `wait(until:)`. `read` returns the current value, which may be from before the app updated.

## Acting

| | |
|---|---|
| Touch | `tap`, `doubleTap`, `press(for:)`, `press(for:thenDragTo:)`, `swipe`, `pinch`, `rotate(by:)`, `twoFingerTap` |
| Text | `typeText`, `replaceText`, `clearText`, `typeKey(_:modifiers:)` |
| Controls | `setOn(_:)`, `step(by:)`, `adjust(toNormalizedPosition:)` |
| Scrolling | `list.scroll(toReveal: row)`, `row.scrollIntoView()` |
| App | `relaunch`, `activate`, `terminate`, `open(url)`, `wait(for:)`, `clearData` |
| Device | `setAppearance`, `rotate(to:)`, `setLocation`, `setPermission`, `setClipboard`, `press(.home)`, `handleSystemAlert(tapping:)` |
| Evidence | `screenshot`, `hierarchy`, `logs`, `crashReports`, `recordScreen`, `auditAccessibility` |

Device settings a test changes are restored when it ends.

When an action fails, the error's `kind` says why: `.elementNotFound`, `.elementNotActionable` (it's disabled, moving, covered, or off screen), or `.appExited`.

## Configuring tests

`.uiTest` works on suites and tests. A test's settings are layered onto its suite's.

```swift
@Test(.uiTest(arguments: ["-Demo"], locale: "de-DE", appearance: .dark,
              permissions: [.microphone: .granted], video: .onFailure),
      arguments: DeviceTarget.enabled([.iOS, .android]))
func showsTheDemo(on target: DeviceTarget) async throws { … }
```

A failing test gets a screenshot, the UI hierarchy, a transcript, the app's log, and any crash reports as attachments. Video is off unless you ask for it.

**Share a launch.** `.uiTest(launchPolicy: .perSuite)` keeps the app running between a suite's test cases, so later ones start almost at once. Each test starts where the previous one left off, so navigate to what you need.

**Retry flaky tests.** `.retrying(upTo: 3)` runs a failing test case again on a fresh launch and keeps the earlier failures as warnings.

**Wait for the app to be idle.** With `.uiTest(waitsForIdle: true)`, actions and reads wait until the app has finished loading. The app has to link [UIDriverApp](UIDriverApp.md).

## Debugging

Launch the app waiting for a debugger, and run one test:

```sh
UIDRIVER_DEBUG_APP=1 xcrun swift test --filter increments
```

The test prints how to attach. (If its output is held back until the run ends, look in `~/Library/Caches/UIDriver/debug-sessions`.) While the app is stopped at a breakpoint, the test's waits are on hold.

## Settings

Set these as environment variables. `UIDRIVER_IOS_…` or `UIDRIVER_ANDROID_…` overrides a setting for one platform. Under `xcodebuild`, put `TEST_RUNNER_` in front.

| Variable | Meaning | Default |
|---|---|---|
| `UIDRIVER_TARGETS` | Platforms to run, like `ios,android` | all |
| `UIDRIVER_POOL_SIZE` | Devices used at once, per platform | 2 |
| `UIDRIVER_MAX_DEVICES` | Devices created at most, across test processes | 4 |
| `UIDRIVER_CLEANUP` | What to do with devices at exit: `keep`, `shutdown`, `delete` | `keep` |
| `UIDRIVER_RETRIES` | Extra attempts for failing tests | 0 |
| `UIDRIVER_WAIT_FOR_IDLE` | `1` waits for idle in every test | off |
| `UIDRIVER_DEBUG_APP` | `1` launches apps waiting for a debugger | off |
| `UIDRIVER_DEBUG_ATTACH_TIMEOUT` | Seconds to wait for one | 600 |

The backends have their own: [iOS](UIDriverIOS.md#settings), [Android](UIDriverAndroid.md#settings).

## Platform differences

Everything above works on both platforms, except:

| | iOS | Android |
|---|---|---|
| Rotating the device | – | ✓ |
| Two-finger rotation | – | ✓ |
| Camera and notification permissions | – | ✓ |
| Back and volume buttons | – | ✓ |
| Siri and Apple Pay buttons | ✓ | – |

Unsupported calls throw an `unsupported` error, except that iOS silently ignores two-finger rotations. There are no dedicated actions for picker wheels, context menus, or row swipe actions. Build them from `swipe`, `press(for:)`, and `tap`.

## Writing a backend

Implement two protocols from `UIDriver`:

- `DevicePlatform` leases devices. A `ResourcePool` from [TestingBridge](TestingBridge.md) does the work.
- `Device` installs and launches apps, takes snapshots and screenshots, and injects input. Methods beyond those basics have defaults, most of which throw `unsupported`, so you can add them over time.

Then add a `DeviceTarget` for the platform and an `AppArtifact` constructor. [`Tests/FakeDevices`](../Tests/FakeDevices) is a complete in-memory backend to start from.
