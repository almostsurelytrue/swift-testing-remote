#if canImport(UIKit)
// Imports UITesting alone: Swift Testing comes with it, and the target builds
// with `MemberImportVisibility`, so if any line here needed a member of XCTest
// or XCUIAutomation, this file wouldn't compile.
import UITesting

fileprivate extension AccessibilityID {

    static let save: Self = "saveButton"
    static let title: Self = "titleLabel"
}

struct PublicAPITests {

    @Test
    func valueTypes() {
        #expect(ElementType.secureTextField.description == "SecureTextField")
        #expect(KeyModifiers([.command, .shift]).contains(.command))
        let velocity: GestureVelocity = 800
        #expect(velocity.pointsPerSecond == 800)
        let key: KeyboardKey = "a"
        #expect(key.description == "\"a\"")
        #expect(AccessibilityAuditType([.contrast, .hitRegion]).description == "contrast, hit region")
        #expect(AppState.runningForeground.description == "running in the foreground")
        let snapshot = ElementSnapshot(elementType: .button, identifier: "saveButton", label: "Save", children: [
            ElementSnapshot(elementType: .image, label: "Disk"),
        ])
        #expect(snapshot.description == "Button id=\"saveButton\" label=\"Save\"")
        #expect(snapshot.allElements.map(\.elementType) == [.button, .image])
    }

    @Test
    func launchMeasurement() {
        let launches = LaunchMeasurement(durations: [.seconds(3), .seconds(1), .seconds(2), .seconds(10)])
        #expect(launches.median == .milliseconds(2500))
        #expect(launches.mean == .seconds(4))
        #expect(launches.minimum == .seconds(1))
        #expect(launches.maximum == .seconds(10))
        #expect(LaunchMeasurement(durations: [.seconds(1), .seconds(5), .seconds(2)]).median == .seconds(2))
        #expect(launches.description.hasPrefix("4 launches: median 2.50s, mean 4.00s, min 1.00s, max 10.00s"))
        #expect(LaunchMeasurement(durations: []).median == .zero)
    }

    @Test
    func deviceSettingsLayer() {
        let suite = AppLaunchConfiguration(orientation: .portrait, resettingAuthorization: [.camera])
        let test = AppLaunchConfiguration(appearance: .dark, resettingAuthorization: [.camera, .microphone])
        let merged = suite.merging(test)
        #expect(merged.orientation == .portrait)
        #expect(merged.appearance == .dark)
        #expect(merged.resettingAuthorization == [.camera, .microphone])
    }
}

/// Never called: it only has to compile, against everything a UI test might use.
@MainActor
private func everyAPI(_ app: LaunchedApp) async throws {
    // Queries
    let save = app.buttons[.save]
    _ = app[.title]
    _ = app.staticTexts["Welcome"]
    _ = app.cells[2]
    _ = app.descendants(matching: .switch).first
    _ = app.tables.cells.matching(.staticText, .title).element
    _ = app.otherElements.containing(.button, .save).matching(labelContaining: "Sa").matching(label: "Save").matching(value: "1")
    _ = app.collectionViews.children(matching: .cell).elements
    _ = app.buttons.snapshots.map(\.label)
    _ = app.buttons.count + app.buttons.timeout(.seconds(1)).count
    try await app.cells.wait(until: .count(atLeast: 1))
    try await app.cells.wait(until: QueryCondition("have a Save button") { $0.matching(label: "Save").count == 1 })

    // Reading
    _ = save.exists && save.isHittable && save.isEnabled && !save.isSelected && !save.hasFocus
    _ = (save.label, save.identifier, save.title, save.value, save.placeholderValue, save.elementType, save.frame)
    _ = save.snapshot()?.children.first?.label
    let label: String = try await save.read(\.label)
    _ = label
    try await save.wait(until: .exists)
    try await save.wait(until: .label(containing: "Sa"), timeout: .seconds(2))
    try await save.wait(until: .attribute(\.isEnabled, equals: true))
    try await save.wait(until: ElementCondition("have a long label") { ($0?.label.count ?? 0) > 3 })
    _ = await save.waitForExistence(timeout: .seconds(1))
    _ = await save.waitForNonExistence()

    // Actions
    try await save.tap()
    try await save.tap(atNormalizedPoint: CGPoint(x: 0.9, y: 0.5))
    try await save.doubleTap()
    try await save.press(for: .seconds(1))
    try await save.press(for: .milliseconds(500), thenDragTo: app[.title], velocity: .slow, thenHoldFor: .zero)
    try await app.scrollViews.first.swipe(.up, velocity: .fast)
    try await app.scrollViews.first.scroll(toReveal: save, direction: .up, maxSwipes: 5)
    try await save.twoFingerTap()
    try await app.maps.first.pinch(scale: 2, velocity: 1)
    try await app.maps.first.rotate(0.5, velocity: 1)
    try await app.sliders.first.adjust(toNormalizedPosition: 0.5)
    try await app.pickerWheels.first.adjust(toPickerWheelValue: "March")
    try await app.switches.first.setOn(true)
    try await app.steppers.first.step(by: -2)
    try await waitUntil("two cells", timeout: .seconds(2), observed: { "There are \(app.cells.count)." }) { app.cells.count == 2 }
    let field = app.textFields.first
    try await field.typeText("Ada")
    try await field.typeKey(.delete)
    try await field.typeKey("a", modifiers: .command)
    try await field.typeKey(.return, modifiers: [.shift])
    try await field.clearText()
    try await field.replaceText("Grace")

    // The app and others
    _ = app.state == .runningForeground
    _ = (app.launchArguments, app.launchEnvironment)
    try await app.wait(for: .runningBackgroundSuspended, timeout: .seconds(3))
    try await app.relaunch(arguments: ["-reset"], environment: ["MODE": "test"])
    app.open(URL(string: "demo://item/1")!)
    app.activate()
    app.terminate()
    _ = try await app.handleSystemAlert(tapping: "Allow")
    try await LaunchedApp.springboard.icons["Settings"].tap()
    LaunchedApp.installed("com.apple.Preferences").activate()

    // The device
    let device = Device.current
    if device.hasButton(.action) {
        try await device.press(.action)
    }
    try await device.press(.home)
    try await device.rotate(to: .landscapeLeft)
    _ = device.orientation.isLandscape
    device.appearance = .dark
    device.simulatedLocation = Device.Location(latitude: 37.33, longitude: -122.01)
    device.open(URL(string: "https://example.com")!)
    device.attachScreenshot()

    // Diagnostics
    let findings = try await app.auditAccessibility(.contrast, ignoring: { $0.auditType == .dynamicType })
    _ = findings.first?.element?.label
    app.attachScreenshot(named: "screen")
    app.attachHierarchy()
    _ = app.hierarchy + save.debugDescription + app.buttons.debugDescription
    try await save.attachScreenshot(named: "save")
    _ = app.transcript

    // Launch metrics
    let launches: LaunchMeasurement = try await app.measureLaunch(iterations: 3, until: app[.title])
    _ = (launches.median, launches.mean, launches.minimum, launches.maximum, launches.durations, app.launchDuration)

    // VoiceOver
    if #available(iOS 27.0, *) {
        let voiceOver = device.voiceOver
        try voiceOver.enable()
        _ = voiceOver.isEnabled
        _ = try voiceOver.moveForward() + voiceOver.moveBackward() + voiceOver.currentSpeech()
        _ = try voiceOver.moveIn() + voiceOver.moveOut()
        _ = try voiceOver.readingOrder(limit: 10)
        try voiceOver.disable()
    }
}

// Traits
@Suite(.launchesApp(
    arguments: ["-UITests"],
    environment: ["MODE": "test"],
    timeout: .seconds(10),
    screenshot: .always,
    hierarchy: .never,
    orientation: .portrait,
    appearance: .light,
    resettingAuthorization: [.microphone, .camera],
    policy: .perSuite,
    transcript: .always,
    voiceOver: false,
    launchAttempts: 3
), .disabled("Only compiled: there's no app in a unit-test bundle"))
@MainActor
struct TraitAPITests {

    let app = LaunchedApp.current

    @Test(.launchesApp(appearance: .dark))
    func layered() {}
}
#endif
