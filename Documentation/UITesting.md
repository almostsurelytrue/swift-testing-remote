# UITesting

Write Xcode UI tests with Swift Testing. It's a layer over XCUIAutomation with async actions, built-in waiting, and failures at the test's own line.

```swift
import UITesting

extension AccessibilityID {
    static let incrementButton: Self = "incrementButton"
    static let countLabel: Self = "countLabel"
}

@MainActor
@Suite(.launchesApp())
struct CounterTests {

    let app = LaunchedApp.current

    @Test func increments() async throws {
        try await app.buttons[.incrementButton].tap()
        try await app.staticTexts[.countLabel].wait(until: .label("Count: 1"))
    }

    @Test(.launchesApp(environment: ["START_COUNT": "41"]))
    func startsFromTheEnvironment() async throws {
        try await app.staticTexts[.countLabel].wait(until: .label("Count: 41"))
    }
}
```

To test iOS and Android with one suite, or to run tests in parallel, use [UIDriver](UIDriver.md) instead.

## Compared with XCUIAutomation alone

Xcode 27.3 and later can run Swift Testing tests that use XCUIAutomation directly. That's enough for a small suite, and it works on platforms other than iOS. UITesting adds:

| | XCUIAutomation alone | UITesting |
|---|---|---|
| Launching | `app.launch()` in the suite's `init` | `.launchesApp`, which also ends the app and restores device settings |
| Waiting | Taps wait, but reading `exists` or `label` doesn't | Actions, `wait(until:)`, and `read` wait |
| Tapping a missing element | Reported without a line, and the test goes on | Reported at the test's line with similar elements, and the test stops |
| Evidence of a failure | A screen recording | Also a screenshot, the accessibility hierarchy, and a transcript |
| System alerts and launch time | Need XCTest's `addUIInterruptionMonitor` and `measure` | `handleSystemAlert` and `measureLaunch` |

## Installation

Requires Xcode with Swift 6.3 or later, and an iOS 17 deployment target.

1. In Xcode, choose **File › Add Package Dependencies…**, enter `https://github.com/OWNER/swift-testing-remote`, and add the `UITesting` product to your **UI-test target only**. It links frameworks that don't exist outside test bundles, so an app or framework target won't build with it.
2. Before Xcode 27.3 only: in the UI-test target's build settings, set `TESTING_FRAMEWORK_MODULE_ALIAS_FLAGS` to an empty string. Without that, those versions don't let UI-test targets import Swift Testing.

`import UITesting` is the only import a test needs.

## Launching

`.launchesApp` launches the app before each test case and ends it afterwards. It works on suites and tests. A test's settings are layered onto its suite's.

```swift
@Test(.launchesApp(arguments: ["-Demo"], orientation: .landscapeLeft, resettingAuthorization: [.microphone]))
```

Test cases run one at a time, because XCUIAutomation drives one app at a time. To save time, `.launchesApp(policy: .perSuite)` keeps the app running between a suite's test cases. Each test starts where the previous one left off.

If the app doesn't come to the front within the timeout, the test fails. `.launchesApp(launchAttempts: 3)` launches it again first, up to three times in all. It covers `app.relaunch()` too. Each failed launch is kept as a warning, so look there for an app that sometimes crashes as it starts. XCUIAutomation can take a minute to give up on an app that exits right away.

## Finding elements

```swift
app.buttons[.saveButton]                               // by identifier only
app.buttons["Save"]                                    // by identifier, label, title, or value
app.cells.containing(.staticText, .milk).first         // a row with this element inside
app.staticTexts.matching(labelContaining: "Total")
app[.form].descendants(matching: .textField)[0]
```

## Acting and waiting

| | |
|---|---|
| Touch | `tap`, `doubleTap`, `press(for:)`, `press(for:thenDragTo:)`, `swipe`, `pinch`, `rotate`, `scroll(toReveal:)` |
| Text | `typeText`, `replaceText`, `clearText`, `typeKey(_:modifiers:)` |
| Controls | `setOn(_:)`, `step(by:)`, `adjust(toNormalizedPosition:)`, `adjust(toPickerWheelValue:)` |
| Waiting | `wait(until:)`, `read(_:)`, `waitForExistence`, `waitUntil(_:)` |
| App | `relaunch`, `terminate`, `activate`, `open(_:)`, `wait(for:)`, `handleSystemAlert(tapping:)`, `auditAccessibility` |
| Device | `Device.current`: `press(.home)`, `rotate(to:)`, `appearance`, `simulatedLocation`, `voiceOver` |

Actions wait for their element to exist and be hittable. If it isn't in time, the test stops with a message that lists similar elements on screen. Reading a property, like `element.label`, doesn't wait, but `read(\.label)` does.

Device settings a test changes are restored when it ends.

## Diagnosing failures

A failing test gets a screenshot, the accessibility hierarchy, and a transcript of its actions as attachments.

Waits pause while the app is stopped in a debugger. `Scripts/hold-demo.sh` shows it.

## Launch time and VoiceOver

```swift
let launches = try await app.measureLaunch(iterations: 5, until: app.staticTexts[.title])
#expect(launches.median < .seconds(2))
```

```swift
@available(iOS 27.0, *)
@Test(.launchesApp(voiceOver: true))
func readsInOrder() throws {
    let order = try Device.current.voiceOver.readingOrder(limit: 10)
    #expect(order.first == "Count: 0")
}
```

VoiceOver control needs iOS 27 and Xcode 27. The first time VoiceOver is used on a simulator, it downloads assets, so that test can take a few minutes longer.

## Coming from XCUITest

| XCUITest | UITesting |
|---|---|
| `app.launch()` in `setUp` | `.launchesApp()` |
| `XCUIApplication()` | `LaunchedApp.current` |
| `element.waitForExistence(timeout: 5)`, then an action | Just the action |
| `XCTAssertEqual(label.label, "Done")` | `try await label.wait(until: .label("Done"))` |
| `XCUIDevice.shared.press(.home)` | `try await Device.current.press(.home)` |
| `addUIInterruptionMonitor` | `try await app.handleSystemAlert(tapping: "Allow")` |
| `app.resetAuthorizationStatus(for: .microphone)` | `.launchesApp(resettingAuthorization: [.microphone])` |
| `measure(metrics: [XCTApplicationLaunchMetric()])` | `app.measureLaunch(iterations:until:)` |

For anything else, `xcuiApplication`, `xcuiQuery`, and `xcuiElement` give you the underlying objects. Using them takes `import XCUIAutomation`.

Don't use `XCTAssert…` in a Swift Testing test: by default, a failure is only a warning, and the test passes.

## Good to know

- `XCUIDevice.appearance` doesn't always reach apps on iOS 27 simulators, so `appearance: .dark` may have no effect there.
- After Home, wait for `.runningBackground` or `.runningBackgroundSuspended`, since iOS may report either.
- While a context menu is open, its preview repeats the row's elements, so a query for the row matches twice.

## Development

Its tests need a simulator:

```sh
xcodebuild test -scheme UITesting -destination "platform=iOS Simulator,name=iPhone 18 Pro"
```

The end-to-end tests are in [UIBridge](../Examples/UIBridge), including a [larger example](../Examples/UIBridge/UITests/Tasks) that tests a to-do app through screen objects.
