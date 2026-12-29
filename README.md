# swift-testing-remote

[Swift Testing](https://github.com/swiftlang/swift-testing) for things that run outside the test process: iOS and Android UI testing, servers, compiled command-line programs, external services, etc.

Also provides a suite of helpers for UI testing on iOS and Android.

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

- **One test, both platforms.** The same test body runs on iOS and Android, from the Mac, with plain `swift test`.
- **Parallel.** Each test case leases its own simulator or emulator from a pool.
- **Clear failures.** They're reported at the test's own line, with a screenshot, the UI hierarchy, the app's log, and every command that was sent.
- **Debugger-friendly.** Waits pause while the app is stopped at a breakpoint.

## Products

| Product | Use it to |
|---|---|
| [`UIDriverTesting`](Documentation/UIDriver.md) | Write UI tests that run on iOS and Android. Start here. |
| [`UIDriverIOS`](Documentation/UIDriverIOS.md) | Run them on iOS simulators. |
| [`UIDriverAndroid`](Documentation/UIDriverAndroid.md) | Run them on Android emulators. |
| [`UIDriverApp`](Documentation/UIDriverApp.md) | Let your app tell tests when it's busy (optional). |
| [`TestingBridge`](Documentation/TestingBridge.md) | Test any other external process, or build your own driver. |
| [`UITesting`](Documentation/UITesting.md) | Use Swift Testing with XCUIAutomation in an Xcode UI-test target. |

### Which one for UI tests?

| | UIDriver | UITesting |
|---|---|---|
| Platforms | iOS and Android | iOS |
| Runs | On the Mac, with `swift test` | In an Xcode UI-test target |
| Test cases | In parallel, one device each | One at a time |
| Only here | Logs, crash reports, video, clipboard, retries | VoiceOver, launch metrics, picker wheels, device rotation on iOS |

With Xcode 27.3 or later, a UI-test target can also use Swift Testing and XCUIAutomation without a package. See [what `UITesting` adds](Documentation/UITesting.md#compared-with-xcuiautomation-alone).

## Examples

| Example | Shows |
|---|---|
| [ui-driver-example](Examples/ui-driver-example) | One UI test suite on iOS and Android |
| [service-testing-example](Examples/service-testing-example) | Testing a TCP server |
| [cli-testing-example](Examples/cli-testing-example) | Testing an interactive command-line program |
| [UIBridge](Examples/UIBridge) | The iOS demo app, and an Xcode UI-test target that uses `UITesting` |

To see tests drive real devices, clone the repository and run the first one:

```sh
cd Examples/ui-driver-example
export UIDRIVER_TARGETS=ios    # or android, or ios,android
Scripts/build-apps.sh          # builds the demo apps
xcrun swift test
```

The first run creates its own simulators and emulators, separate from the ones in Xcode and Android Studio.

## Development

```sh
Scripts/test-all.sh              # everything that needs no devices
Scripts/test-all.sh --devices    # plus ui-driver-example on simulators and emulators
Scripts/test-all.sh --xcui       # plus UITesting on a simulator
```

[Architecture](Documentation/Architecture.md) explains how the parts fit together.

## Limitations

- The iOS backend uses private simulator frameworks, so a new Xcode can break it. Use it only in tests.
- Only simulators and emulators are supported on iOS and Android. Real Android devices may work through `UIDRIVER_ANDROID_DEVICES` but are untested.
- Linux is untested. The bridge, the driver, and the Android backend avoid Apple-only APIs, but have only been run on macOS.

## License

[MIT](LICENSE)
