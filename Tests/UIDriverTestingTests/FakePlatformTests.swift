import FakeDevices
import Foundation
import Testing
import UIDriverTesting

/// `ui-driver-example`'s counter-screen tests against two in-memory platforms
/// (see `UITestTraitTests.swift`), so test bodies and UIDriver's behavior under
/// them can be checked with no device.
@Suite(.uiTest(demo))
struct FakePlatformTests {

    /// 2 platforms × 2 counts.
    @Test(arguments: [DeviceTarget.fakePhone, .fakeTablet], [2, 3])
    func `increments N times`(on target: DeviceTarget, times: Int) async throws {
        let app = try await launch(on: target)
        for _ in 0 ..< times {
            try await app.buttons[id: "incrementButton"].tap()
        }
        #expect(try await app.staticTexts[id: "countLabel"].read(\.label) == "Count: \(times)")
    }

    @Test(arguments: [DeviceTarget.fakePhone, .fakeTablet])
    func `types, replaces, and clears text`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let field = app.textFields[id: "nameField"]
        try await field.typeText("Ada")
        try await app[id: "greetingLabel"].wait(until: .label("Hello, Ada!"))
        try await field.replaceText("Grace")
        try await app[id: "greetingLabel"].wait(until: .label("Hello, Grace!"))
        try await field.clearText()
        try await app[id: "greetingLabel"].wait(until: .label("Hello!"))
        #expect(try await field.read(\.value) == "Name")
    }

    @Test(arguments: [DeviceTarget.fakePhone, .fakeTablet])
    func `identifier versus key matching`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        #expect(try await app.buttons["Increment"].exists)
        #expect(try await !app.buttons[id: "Increment"].exists)
        #expect(try await app.buttons[id: "incrementButton"].exists)
        #expect(try await app.buttons[label: "Increment"].exists)
    }

    @Test(arguments: [DeviceTarget.fakePhone, .fakeTablet])
    func `a failed wait describes the observed state`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let line = #line + 2
        try await withKnownIssue("label intentionally wrong") {
            try await app.staticTexts[id: "countLabel"].wait(until: .label("Count: 99"), timeout: .milliseconds(100))
        } matching: { issue in
            guard let error = issue.error as? UIDriverError else { return false }
            return error.kind == .conditionTimedOut
                && error.callSite?.line == line
                && error.message.contains("label=\"Count: 0\"")
        }
    }

    /// The fake has only Home.
    @Test(arguments: [DeviceTarget.fakePhone, .fakeTablet])
    func `an unsupported hardware button fails clearly`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let error = await #expect(throws: UIDriverError.self) {
            try await app.press(.back)
        }
        #expect(error?.kind == .unsupported)
    }

    /// Both platforms in one test case, compared with each other.
    @Test
    func `both fake platforms show the same screen after the same steps`() async throws {
        let results = try await withThrowingTaskGroup(of: [String].self) { group in
            for target in [DeviceTarget.fakePhone, .fakeTablet] {
                group.addTask {
                    let app = try await launch(on: target)
                    try await app.buttons[id: "incrementButton"].tap()
                    try await app.buttons[id: "incrementButton"].tap()
                    try await app.textFields[id: "nameField"].typeText("Ann")
                    try await app[id: "greetingLabel"].wait(until: .label("Hello, Ann!"))
                    return try await app.snapshot().allElements.compactMap { element in
                        element.identifier.map { "\($0) \(element.elementType) \(element.label ?? element.value ?? "")" }
                    }
                }
            }
            var results: [[String]] = []
            for try await contents in group {
                results.append(contents)
            }
            return results
        }
        #expect(results.count == 2)
        #expect(results.first == results.last)
        #expect(results.first?.contains("countLabel staticText Count: 2") == true)
    }
}
