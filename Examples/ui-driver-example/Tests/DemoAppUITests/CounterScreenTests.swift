import DemoApp
import Foundation
import Testing
import UIDriverTesting

/// The counter screen under other launch arguments and environments.
@Suite(
    .enabled(if: TestApp.demo.isBuilt, "Run Scripts/build-apps.sh first"),
    // Becomes argv on iOS and the `arguments` string-array extra on Android.
    .uiTest(.demo, arguments: ["-UITesting"])
)
struct CounterTests {

    /// Two argument lists make every combination: 2 platforms × 2 counts, each
    /// on its own device.
    @Test(arguments: DeviceTarget.demoTargets, [2, 3])
    func `increments N times`(on target: DeviceTarget, times: Int) async throws {
        let app = try await launch(on: target)
        for _ in 0 ..< times {
            try await app.buttons[id: "incrementButton"].tap()
        }
        try await app.staticTexts[id: "countLabel"].wait(until: .label("Count: \(times)"))
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `relaunches with a new environment`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app.buttons[id: "incrementButton"].tap()
        try await app[id: "countLabel"].wait(until: .label("Count: 1"))

        let relaunched = try await app.relaunch(options: LaunchOptions(arguments: ["-UITesting"], environment: ["START_COUNT": "7"]))
        try await relaunched.staticTexts[id: "countLabel"].wait(until: .label("Count: 7"))
        // The trait ends the apps launch(on:) returned. A relaunched copy is ours to end.
        try await relaunched.terminate()
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `reads after waiting for existence`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        #expect(try await app.staticTexts[id: "countLabel"].read(\.label) == "Count: 0")
    }
}

/// Typing, queries, waits, failures, and buttons on the counter screen.
@Suite(
    .enabled(if: TestApp.demo.isBuilt, "Run Scripts/build-apps.sh first"),
    .uiTest(.demo)
)
struct InteractionTests {

    /// The message appears a second after the tap on both platforms.
    @Test(arguments: DeviceTarget.demoTargets)
    func `waits for delayed content`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        #expect(try await !app.staticTexts[id: "delayedMessage"].exists)
        try await app.buttons[id: "showMessageButton"].tap()
        try await app.staticTexts[id: "delayedMessage"].wait(until: .exists)
        #expect(await app.staticTexts[id: "delayedMessage"].waitForExistence(timeout: .zero))
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `types, replaces, and clears text`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let field = app.textFields[id: "nameField"]
        try await field.typeText("Ada")
        try await app[id: "greetingLabel"].wait(until: .label("Hello, Ada!"))
        try await field.replaceText("Grace")
        try await app[id: "greetingLabel"].wait(until: .label("Hello, Grace!"))
        try await field.clearText()
        try await app[id: "greetingLabel"].wait(until: .label("Hello!"))
        // An empty field reports its placeholder again, on both platforms.
        #expect(try await field.read(\.value) == "Name")
    }

    /// A test identifier is an `accessibilityIdentifier` on iOS and a resource
    /// ID on Android. The queries don't care which.
    @Test(arguments: DeviceTarget.demoTargets)
    func `identifier versus key matching`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        #expect(try await app.buttons["Increment"].exists, "A key matches the identifier, label, or title")
        #expect(try await !app.buttons[id: "Increment"].exists, "id: matches the identifier only")
        #expect(try await app.buttons[id: "incrementButton"].exists)
        #expect(try await app.buttons[label: "Increment"].exists)
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `counts and filters queries`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await requireEventually("At least two buttons", timeout: .seconds(5)) {
            try await app.buttons.count() >= 2
        }
        #expect(try await app.buttons.matching(.labelContaining("Incr")).count() == 1)
        #expect(try await app.buttons.element(boundBy: 1).read(\.identifier) == "showMessageButton")
        // A hidden view is absent on both: SwiftUI leaves it out of the tree,
        // Android's View.GONE leaves it out of the dump.
        #expect(try await app.staticTexts.matching(.identifier("delayedMessage")).count() == 0)
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `a missing element lists what is on screen`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let line = #line + 2
        try await withKnownIssue("element intentionally missing") {
            try await app.buttons[id: "doesNotExist"].timeout(.milliseconds(500)).tap()
            Issue.record("unreachable: the failed tap should have thrown")
        } matching: { issue in
            guard let error = issue.error as? UIDriverError else { return false }
            return error.kind == .elementNotFound
                && error.callSite?.line == line
                && error.message.contains("app.buttons[id: \"doesNotExist\"]")
                && error.message.contains("id=\"incrementButton\"")
        }
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `a failed wait describes the observed state`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await withKnownIssue("label intentionally wrong") {
            try await app.staticTexts[id: "countLabel"].wait(until: .label("Count: 99"), timeout: .milliseconds(500))
        } matching: { issue in
            guard let error = issue.error as? UIDriverError else { return false }
            return error.kind == .conditionTimedOut && error.message.contains("label=\"Count: 0\"")
        }
    }

    /// The key goes to the device. The field still has focus.
    @Test(arguments: DeviceTarget.demoTargets)
    func `deletes with the delete key`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app.textFields[id: "nameField"].typeText("Ada")
        try await app[id: "greetingLabel"].wait(until: .label("Hello, Ada!"))
        try await app.device.deleteBackward(count: 1)
        try await app[id: "greetingLabel"].wait(until: .label("Hello, Ad!"))
    }

    /// Normalized types are the same on both platforms. Each platform's own
    /// role is kept alongside.
    @Test(arguments: DeviceTarget.demoTargets)
    func `reads snapshots and element types`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let countSnapshot = try await app[id: "countLabel"].snapshot()
        let count = try #require(countSnapshot)
        #expect(count.elementType == .staticText)
        #expect(count.label == "Count: 0")
        #expect(count.platformRole == (target == .iOS ? "AXStaticText" : "android.widget.TextView"))
        #expect(try await app[id: "incrementButton"].read(\.elementType) == .button)
        #expect(try await app[id: "nameField"].read(\.elementType) == .textField)
        #expect(try await app.descendants(matching: .button).count() == 2)
        #expect(try await app.buttons.snapshots().compactMap(\.identifier).contains("showMessageButton"))
        let root = try await app.snapshot()
        #expect(app.process.owns(root))
        #expect(root.allElements.contains { $0.identifier == "greetingLabel" })
    }

    /// Each platform lacks different buttons, and says so the same way.
    @Test(arguments: DeviceTarget.demoTargets)
    func `an unsupported hardware button fails clearly`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let missing: HardwareButton = target == .iOS ? .volumeUp : .siri
        let error = await #expect(throws: UIDriverError.self) {
            try await app.press(missing)
        }
        #expect(error?.kind == .unsupported)
        #expect(error?.message.contains("\(missing)") == true)
        // The app is still in front and still works.
        try await app.buttons[id: "incrementButton"].tap()
        try await app[id: "countLabel"].wait(until: .label("Count: 1"))
    }

    /// Named per platform, so both runs' attachments sit side by side.
    @Test(arguments: DeviceTarget.demoTargets)
    func `attaches diagnostics on request`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let screenshot = try await app.screenshot()
        let hierarchy = try await app.hierarchy()
        Attachment.record(screenshot, named: "\(target.id)-launch.png")
        Attachment.record(hierarchy, named: "\(target.id)-hierarchy.txt")
        #expect(screenshot.starts(with: [0x89, 0x50, 0x4E, 0x47]))
        #expect(hierarchy.contains("id=\"incrementButton\""))
    }
}
