# UIBridge

The iOS demo app, and the UI tests that exercise [UITesting](../../Documentation/UITesting.md) end to end. [ui-driver-example](../ui-driver-example) drives the same app from the Mac.

| Folder | Target |
|---|---|
| `App` | `DemoApp`, the app under test |
| `UITests` | `DemoAppUITests`, UI tests written with `UITesting` |
| `UnitTests` | `DemoAppUnitTests` |

The folders are synced with the Xcode project, so new files are picked up automatically.

```sh
xcodebuild test -project UIBridge.xcodeproj -scheme DemoApp \
  -destination "platform=iOS Simulator,name=iPhone 18 Pro" -only-testing:DemoAppUITests
```

## Screens

The app opens on a counter. Launch arguments show other screens:

| Argument | Screen | Tests |
|---|---|---|
| `-SystemDemo` | The counter, plus the appearance and a microphone button | [`SystemTests`](UITests/SystemTests.swift) |
| `-TasksDemo` | A to-do app with tabs, forms, search, and deep links | [`Tasks`](UITests/Tasks) |
| `-TextFocusDemo` | Search and text fields with accessory buttons | [`TextFocusTests`](UITests/TextFocusTests.swift) |
| `-CoordinateDragDemo` | A draggable tile on a canvas | [`CoordinateDragTests`](UITests/CoordinateDragTests.swift) |
| `-Showcase` | One of every control | [`ShowcaseTests`](../ui-driver-example/Tests/DemoAppUITests/ShowcaseTests.swift) |
