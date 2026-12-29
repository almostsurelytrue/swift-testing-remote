# UIDriverIOS

The iOS Simulator backend for [UIDriver](UIDriver.md). It drives simulators from the Mac, without XCTest.

```swift
import UIDriver
import UIDriverIOS

let target = DeviceTarget.iOS
let artifact = AppArtifact.iOS(app: URL(fileURLWithPath: "/path/to/MyApp.app"))
```

Build the app for the simulator. The bundle identifier is read from it.

## How it works

- **Devices.** It creates simulators named `UIDriver-iOS-<n>` in a private device set, `~/Library/Developer/UIDriver/iOS`, so they don't appear in Xcode. They use the newest installed iOS runtime.
- **Screen.** The accessibility tree, read through a private framework.
- **Input.** Touches, keys, and buttons, sent through SimulatorKit. Text that a US keyboard can't type is pasted, and the simulator's clipboard is restored.
- **Everything else.** `simctl`.
- **Debugging.** Attach LLDB at any time, from Xcode or a terminal. Waits pause whenever it has the app stopped.

## Settings

In addition to the [shared settings](UIDriver.md#settings):

| Variable | Meaning |
|---|---|
| `UIDRIVER_IOS_DEVICE_TYPE` | Model for new simulators, like `iPhone 18 Pro` |
| `UIDRIVER_IOS_RUNTIME` | iOS version for new simulators, like `iOS 27.3` |
| `UIDRIVER_IOS_DEVICES` | Use these existing simulators instead, by name or UDID |
| `UIDRIVER_IOS_DEVICE_SET` | Folder of the device set to use |

## Limitations

- It relies on private frameworks (CoreSimulator, SimulatorKit, and AccessibilityPlatformTranslation), so check it against each new Xcode.
- It can't rotate the device, press the volume buttons, or change camera and notification permissions. iOS ignores injected two-finger rotations.
- On devices with two displays, it touches only the main one.
- Real devices aren't supported.
