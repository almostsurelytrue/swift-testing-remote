import UITesting

/// The device, system alerts, and element details.
@MainActor
@Suite(.launchesApp(arguments: ["-SystemDemo"]))
struct SystemTests {

    let app = LaunchedApp.current

    @Test
    func pressesHomeAndReturns() async throws {
        try await Device.current.press(.home)
        try await app.wait(for: .runningBackground, .runningBackgroundSuspended, timeout: .seconds(10))
        // The whole screen, whatever's in front: here, the Home Screen.
        Device.current.attachScreenshot(named: "home-screen")
        app.activate()
        try await app.wait(for: .runningForeground)
        try await app.buttons[.incrementButton].tap()
        try await app.staticTexts[.countLabel].wait(until: .label("Count: 1"))
    }

    /// `XCUIDevice.appearance` reads back the new value, but apps on iOS 27
    /// simulators don't always see it.
    static let appearanceIssue: Comment = "XCUIDevice.appearance doesn't always reach apps on iOS 27 simulators"

    @Test(.launchesApp(appearance: .dark))
    func launchesInDarkMode() async throws {
        #expect(Device.current.appearance == .dark)
        try await withKnownIssue(Self.appearanceIssue, isIntermittent: true) {
            try await app.staticTexts[.appearanceLabel].wait(until: .label("Appearance: dark"))
        }
    }

    // Run after `launchesInDarkMode`, this also checks that test's appearance was put back.
    @Test
    func startsInLightMode() async throws {
        try await app.staticTexts[.appearanceLabel].wait(until: .label("Appearance: light"))
        Device.current.appearance = .dark
        try await withKnownIssue(Self.appearanceIssue, isIntermittent: true) {
            try await app.staticTexts[.appearanceLabel].wait(until: .label("Appearance: dark"))
        }
    }

    @Test(.launchesApp(orientation: .landscapeLeft))
    func launchesInLandscape() async throws {
        #expect(Device.current.orientation == .landscapeLeft)
        try await app.windows.first.wait(until: .snapshot("be wider than tall") { $0.frame.width > $0.frame.height })
        try await Device.current.rotate(to: .portrait)
        try await app.windows.first.wait(until: .snapshot("be taller than wide") { $0.frame.height > $0.frame.width })
        try await Device.current.rotate(to: .landscapeRight)
    }

    // Run after `launchesInLandscape`, which leaves the device in landscape, this
    // also checks that the orientation was put back. (Run on its own, on a fresh
    // simulator, it finds the orientation unknown: nothing has set it yet.)
    @Test
    func startsInPortrait() async throws {
        #expect(!Device.current.orientation.isLandscape)
        try await app.windows.first.wait(until: .snapshot("be taller than wide") { $0.frame.height > $0.frame.width })
    }

    @Test(.launchesApp(resettingAuthorization: [.microphone]))
    func grantsAPermissionThroughTheSystemAlert() async throws {
        try await app.buttons[.requestMicrophoneButton].tap()
        let title = try await app.handleSystemAlert(tapping: "Allow")
        #expect(title.localizedCaseInsensitiveContains("microphone"))
        try await app.staticTexts[.microphoneLabel].wait(until: .label("Microphone: granted"))
    }

    @Test(.launchesApp(resettingAuthorization: [.microphone]))
    func aMissingAlertButtonListsTheButtons() async throws {
        try await app.buttons[.requestMicrophoneButton].tap()
        try await withKnownIssue("no such button") {
            try await app.handleSystemAlert(tapping: "Maybe Later")
        } matching: { issue in
            let text = issue.comments.map(\.rawValue).joined()
            return text.contains("has no \"Maybe Later\" button") && text.contains("\"Allow\"")
        }
        try await app.handleSystemAlert(tapping: "Don’t Allow")
        try await app.staticTexts[.microphoneLabel].wait(until: .label("Microphone: denied"))
    }

    @Test
    func typesKeysWithoutXCUIKeyboardKey() async throws {
        let field = app.textFields[.nameField]
        try await field.typeText("Ada")
        try await field.typeKey(.delete)
        try await app.staticTexts[.greetingLabel].wait(until: .label("Hello, Ad!"))
    }

    @Test
    func readsSnapshotsAndElementTypes() async throws {
        let count = try #require(app[.countLabel].snapshot())
        #expect(count.elementType == .staticText)
        #expect(count.label == "Count: 0")
        #expect(app[.incrementButton].elementType == .button)
        #expect(app.descendants(matching: .button).count == 3)
        #expect(app.buttons.snapshots.map(\.identifier).contains("requestMicrophoneButton"))
        let window = try await app.windows.first.read(\.self)
        #expect(window.allElements.contains { $0.identifier == "greetingLabel" })
    }

    @Test
    func simulatesALocation() async throws {
        let cupertino = Device.Location(latitude: 37.3349, longitude: -122.0090)
        Device.current.simulatedLocation = cupertino
        let location = try #require(Device.current.simulatedLocation)
        #expect(abs(location.latitude - cupertino.latitude) < 0.0001)
        #expect(abs(location.longitude - cupertino.longitude) < 0.0001)
    }

    @Test
    func reportsAMissingHardwareButtonAtTheCallersLine() async throws {
        // The Simulator has no volume buttons.
        #expect(!Device.current.hasButton(.volumeUp))
        try await withKnownIssue("the Simulator has no volume buttons") {
            try await Device.current.press(.volumeUp)
        } matching: { issue in
            issue.comments.map(\.rawValue).joined().contains("no Volume Up button")
        }
    }
}
