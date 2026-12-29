# UIDriverAndroid

The Android Emulator backend for [UIDriver](UIDriver.md).

```swift
import UIDriver
import UIDriverAndroid

let target = DeviceTarget.android
let artifact = AppArtifact.android(
    apk: URL(fileURLWithPath: "/path/to/MyApp.apk"),
    package: "com.example.myapp",
    activity: ".MainActivity"
)
```

Launch arguments reach the app as the `arguments` string-array extra, and the launch environment as string extras.

## Requirements

- The Android SDK, found through `ANDROID_HOME`, `ANDROID_SDK_ROOT`, or Android Studio's default location, with these packages:

  ```sh
  sdkmanager "platform-tools" "emulator" "cmdline-tools;latest" "build-tools;36.0.0" \
    "platforms;android-36" "system-images;android-36;google_apis;arm64-v8a"
  ```

  On an Intel machine, use the `x86_64` system image.

- A JDK, found through `JAVA_HOME`, Android Studio, or `PATH`.

## How it works

- **Devices.** It creates emulators named `UIDriver-Android-<n>` in a private folder, `~/Library/Developer/UIDriver/Android/avd`, so they don't appear in Android Studio. They run without a window and with animations off.
- **Screen and input.** A small agent on the device reads the screen and injects input. The backend builds and installs it on first use. If the agent can't run, the backend falls back to `uiautomator dump` and `adb shell input`, which are slower and limited to one finger and ASCII text.
- **Compose.** A `testTag` is used as the identifier when a node has no resource ID. You don't need `testTagsAsResourceId`.
- **Debugging.** The app starts with `am start -D`, and the attach command is printed. Attach through that port, with `jdb` or a "Remote JVM Debug" configuration, so that waits pause at breakpoints. "Attach to process" in Android Studio bypasses it.

## Settings

In addition to the [shared settings](UIDriver.md#settings):

| Variable | Meaning |
|---|---|
| `UIDRIVER_ANDROID_SYSTEM_IMAGE` | Image for new emulators. Default: the newest installed phone image |
| `UIDRIVER_ANDROID_DEVICE_PROFILE` | `avdmanager` device for new emulators. Default: `medium_phone` |
| `UIDRIVER_ANDROID_DEVICES` | Use these devices instead, by `adb` serial |
| `UIDRIVER_ANDROID_SHOW_WINDOW` | `1` shows the emulator windows |
| `UIDRIVER_ANDROID_BASE_PORT` | First emulator port. Default: 5600 |
| `UIDRIVER_ANDROID_AVD_HOME` | Folder for the emulators |
| `UIDRIVER_ANDROID_DEBUG_PROXY` | `1` lets you attach a debugger to any app mid-test |
| `UIDRIVER_ANDROID_AGENT` | `0` turns the agent off |
| `UIDRIVER_ANDROID_IDLE_WINDOW` | Seconds the UI must be quiet before a snapshot. Default: 0.15 |

## Good to know

- System error dialogs, like "System UI isn't responding", are turned off on the devices tests use, including ones you list in `UIDRIVER_ANDROID_DEVICES`. They stay on while debugging.
- Only one UiAutomation client can run at a time. To use another, stop the agent: `adb shell am force-stop dev.uidriver.agent`.
- Setting the app's locale needs Android 13 or later.
- Typing non-ASCII text into a password field replaces its contents.
- Real devices are untested, and can't simulate a location.
