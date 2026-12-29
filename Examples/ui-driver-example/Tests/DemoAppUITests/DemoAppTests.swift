import DemoApp
import Foundation
import Testing
import UIDriverTesting

/// One suite, every test run on iOS and on Android. Each test case leases a
/// device of its own (simulator or emulator), so cases run in parallel. The
/// bodies don't know which platform they're on.
@Suite(
    .enabled(if: TestApp.demo.isBuilt, "Run Scripts/build-apps.sh first"),
    .uiTest(.demo)
)
struct DemoAppTests {

    @Test(arguments: DeviceTarget.demoTargets)
    func `increments the count`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app.buttons["Increment"].tap()
        try await app.staticTexts[id: "countLabel"].wait(until: .label("Count: 1"))
    }

    @Test(.uiTest(environment: ["START_COUNT": "41"]), arguments: DeviceTarget.demoTargets)
    func `starts from the launch environment`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app[id: "incrementButton"].tap()
        try await app[id: "countLabel"].wait(until: .label("Count: 42"))
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `waits for the delayed message`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        #expect(try await !app[id: "delayedMessage"].exists)
        try await app[id: "showMessageButton"].tap()
        #expect(try await app[id: "delayedMessage"].read(\.label) == "Hello from the app")
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `reads the screen`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let identifiers = try await app.snapshot().allElements.compactMap(\.identifier)
        let demoIdentifiers = ["countLabel", "incrementButton", "showMessageButton", "nameField", "greetingLabel"]
        #expect(identifiers.filter(demoIdentifiers.contains) == demoIdentifiers)
        #expect(try await app.buttons.count() == 2)
        #expect(try await app.textFields[id: "nameField"].read(\.value) == "Name", "An empty field reports its placeholder")
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `types into A field`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app.textFields[id: "nameField"].typeText("Ann Lee")
        try await app[id: "greetingLabel"].wait(until: .label("Hello, Ann Lee!"))
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `replaces text`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let field = app.textFields[id: "nameField"]
        try await field.typeText("first")
        try await field.replaceText("Second #2")
        try await app[id: "greetingLabel"].wait(until: .label("Hello, Second #2!"))
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `presses home`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app.press(.home)
        // Whatever is in front now (SpringBoard, the launcher), it isn't the app.
        try await requireEventually("Home leaves the app", timeout: .seconds(10)) {
            try await !app.process.owns(app.snapshot(maxDepth: 1))
        }
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func screenshots(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let png = try await app.screenshot()
        #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        Attachment.record(png, named: "\(target.id)-demo.png")
    }

    /// What a crash looks like to a test: no waiting for the element to appear.
    @Test(arguments: DeviceTarget.demoTargets)
    func `an app that ended fails waits at once`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app[id: "incrementButton"].tap()
        try await app.terminate()
        let ended = ContinuousClock.now
        let error = await #expect(throws: UIDriverError.self) {
            try await app[id: "doesNotExist"].timeout(.seconds(60)).tap()
        }
        #expect(error?.kind == .appExited)
        #expect(ContinuousClock.now - ended < .seconds(30))
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `a missing element fails at the callers line`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let line = #line + 2
        try await withKnownIssue {
            try await app[id: "doesNotExist"].timeout(.milliseconds(300)).tap()
        } matching: { issue in
            let error = issue.error as? UIDriverError
            return error?.kind == .elementNotFound && error?.callSite?.line == line
        }
    }
}
