import FakeDevices
import Foundation
import Testing
import UIDriverTesting

extension DeviceTarget {

    static let fakeIdle = DeviceTarget(FakePlatform(id: "idle", devices: 1))
}

let idleApp = TestApp("Idle", [.fake("idle")])

/// Idle synchronization against the fake app's beacon.
@Suite(.uiTest(idleApp, waitsForIdle: true), .serialized)
struct IdleSyncTests {

    @Test
    func `the beacon gets an address in the launch environment`() async throws {
        let app = try await launch(on: .fakeIdle)
        let device = try #require(app.device as? FakeDevice)
        #expect(device.idleAddress?.hasPrefix("fake-idle-") == true)
        #expect(app.launchOptions.environment[IdleEndpoint.environmentKey] == nil, "a relaunch gets a fresh address")
    }

    @Test
    func `actions wait until the app is idle`() async throws {
        let app = try await launch(on: .fakeIdle)
        let device = try #require(app.device as? FakeDevice)
        device.setBusy(["loading tasks"])
        let clock = ContinuousClock()
        let start = clock.now
        Task {
            try? await Task.sleep(for: .milliseconds(300))
            device.setBusy([])
        }
        try await app.buttons[id: "incrementButton"].tap()
        #expect(clock.now - start >= .milliseconds(250), "the tap waited for the app")
        #expect(try await app[id: "countLabel"].read(\.label) == "Count: 1")
        #expect(app.transcript.text.contains("idle"))
    }

    @Test
    func `an app that stays busy fails the action with its reasons`() async throws {
        let app = try await launch(on: .fakeIdle)
        let device = try #require(app.device as? FakeDevice)
        device.setBusy(["loading tasks", "animations"])
        defer { device.setBusy([]) }
        let line = #line + 2
        try await withKnownIssue {
            try await app.buttons[id: "incrementButton"].timeout(.milliseconds(200)).tap()
        } matching: { issue in
            guard let error = issue.error as? UIDriverError else { return false }
            return error.kind == .appNotReady && error.callSite?.line == line
                && error.message.contains("still busy") && error.message.contains("loading tasks, animations")
        }
    }

    /// The quiet window is for the app to react to input, so reads after it
    /// settled don't wait it out again.
    @Test
    func `only input makes the next wait allow time to react`() async throws {
        let app = try await launch(on: .fakeIdle)
        let device = try #require(app.device as? FakeDevice)
        try await app.buttons[id: "incrementButton"].tap()
        #expect(try await app[id: "countLabel"].read(\.label) == "Count: 1")
        let settled = device.idleQueries
        for _ in 1 ... 5 {
            #expect(try await app[id: "countLabel"].read(\.label) == "Count: 1")
        }
        #expect(device.idleQueries == settled + 5)
        try await app.buttons[id: "incrementButton"].tap()
        #expect(device.idleQueries == settled + 6)
        let clock = ContinuousClock()
        let start = clock.now
        try await app.waitForIdle()
        #expect(clock.now - start >= .milliseconds(140), "after input, idle has to last")
        #expect(device.idleQueries > settled + 7)
    }

    @Test
    func `an app without the beacon is driven without waiting`() async throws {
        let target = DeviceTarget.fakeIdle
        let lease = try await target.platform.lease(owner: "IdleSyncTests")
        let device = try #require(lease.device as? FakeDevice)
        device.setHasIdleBeacon(false)
        await lease.release()
        defer { device.setHasIdleBeacon(true) }
        let app = try await launch(on: target)
        try await app.buttons[id: "incrementButton"].tap()
        #expect(app.idleSync?.isUnavailable == true)
    }
}

@Test
func `idle replies parse`() {
    #expect(AppIdleStatus(reply: "idle\n") == .idle)
    #expect(AppIdleStatus(reply: "busy\tloading\tanimations") == AppIdleStatus(isIdle: false, reasons: ["loading", "animations"]))
    #expect(AppIdleStatus(reply: "busy") == AppIdleStatus(isIdle: false))
    #expect(AppIdleStatus(reply: "what") == nil)
    #expect(AppIdleStatus(isIdle: false, reasons: ["a", "b"]).description == "busy (a, b)")
}
