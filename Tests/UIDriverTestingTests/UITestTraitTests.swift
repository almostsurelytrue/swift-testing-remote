import FakeDevices
import Foundation
import Testing
import UIDriverTesting

/// Two fake platforms stand in for iOS and Android: the same tests run on each.
extension DeviceTarget {

    static let fakePhone = DeviceTarget(FakePlatform(id: "phone"))
    static let fakeTablet = DeviceTarget(FakePlatform(id: "tablet", capabilities: .fake(needsStableFrames: true, hasNativeHitTest: true)))
}

let demo = TestApp("Demo", [.fake("phone"), .fake("tablet")])

@Suite(.uiTest(demo))
struct CrossPlatformTests {

    @Test(arguments: [DeviceTarget.fakePhone, .fakeTablet])
    func `increments on each platform`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        #expect(app.device.platformID == target.id)
        try await app.buttons["Increment"].tap()
        try await app[id: "countLabel"].wait(until: .label("Count: 1"))
    }

    @Test(.uiTest(environment: ["START_COUNT": "9"]), arguments: [DeviceTarget.fakePhone, .fakeTablet])
    func `layers the tests configuration`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        #expect(try await app[id: "countLabel"].read(\.label) == "Count: 9")
    }

    @Test
    func `element failures are recorded at the callers line`() async throws {
        let app = try await launch(on: .fakePhone)
        let line = #line + 2
        try await withKnownIssue {
            try await app[id: "missing"].timeout(.milliseconds(50)).tap()
        } matching: { issue in
            (issue.error as? UIDriverError)?.callSite?.line == line
        }
    }
}

@Suite(.uiTest(demo, on: .fakeTablet))
struct EagerLaunchTests {

    @Test
    func `the trait launches before the test`() async throws {
        let app = try RunningApp.current
        #expect(app.device.platformID == "tablet")
        try await app.textFields[id: "nameField"].typeText("Ann")
        try await app[id: "greetingLabel"].wait(until: .label("Hello, Ann!"))
    }
}

struct LaunchWithoutTraitTests {

    @Test
    func `launch needs the trait`() async throws {
        let line = #line + 2
        do {
            _ = try await launch(on: .fakePhone)
            Issue.record("Expected a failure")
        } catch let error as UIDriverError {
            #expect(error.callSite?.line == line)
        }
    }
}
