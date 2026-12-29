import FakeDevices
import Foundation
import Testing
@testable import UIDriverTesting

extension DeviceTarget {

    /// One device, so every test case of a suite lands on the same one.
    static let fakeShared = DeviceTarget(FakePlatform(id: "shared", devices: 1))
    static let fakeSingle = DeviceTarget(FakePlatform(id: "single", devices: 1))
    static let fakeRetry = DeviceTarget(FakePlatform(id: "retry", devices: 1))
}

let sharedApp = TestApp("Shared", [.fake("shared"), .fake("single"), .fake("retry")])

/// Three test cases, one launch: each sees what the previous one left.
@Suite(.uiTest(sharedApp, launchPolicy: .perSuite), .serialized)
struct PerSuiteLaunchTests {

    static let firstPID = Locked<Int32?>(nil)

    private func check(_ app: RunningApp) throws {
        let device = try #require(app.device as? FakeDevice)
        #expect(device.launches == 1, "launched once for the whole suite")
        let pid = try #require(app.process.processIdentifier)
        Self.firstPID.withLock { first in
            if let first {
                #expect(pid == first, "the same process every time")
            } else {
                first = pid
            }
        }
    }

    @Test
    func `first test case launches`() async throws {
        let app = try await launch(on: .fakeShared)
        try check(app)
        try await app.buttons[id: "incrementButton"].tap()
    }

    @Test
    func `second test case reuses the launch`() async throws {
        let app = try await launch(on: .fakeShared)
        try check(app)
        try await app.buttons[id: "incrementButton"].tap()
        #expect(!app.transcript.text.contains("launch "), "nothing was launched for this test case")
    }

    @Test
    func `third test case reuses it too`() async throws {
        let app = try await launch(on: .fakeShared)
        try check(app)
        let label = try await app[id: "countLabel"].read(\.label)
        #expect(label != "Count: 0" || Self.firstPID.value == app.process.processIdentifier)
    }
}

/// UITestScope and LaunchPool driven by hand, for the cases a passing suite
/// can't show: failures, other launch options, and devices idle in a pool.
/// Serialized: they share one fake device, and pools lend idle devices to
/// each other by design.
@Suite(.serialized)
struct LaunchPoolTests {

    private func scope(_ pool: LaunchPool?, _ configuration: UITestConfiguration = UITestConfiguration(app: sharedApp, launchPolicy: .perSuite)) -> UITestScope {
        UITestScope(configuration: configuration, owner: "LaunchPoolTests", pool: pool)
    }

    @Test
    func `a failed test case's app isn't reused`() async throws {
        let pool = LaunchPool()
        let first = scope(pool)
        let app = try await first.launch(on: .fakeSingle, callSite: nil)
        let device = try #require(app.device as? FakeDevice)
        let launchesBefore = device.launches
        // Attachments from the "failure" go to this test, which is fine.
        await first.finish(testFailed: true)

        let second = scope(pool)
        _ = try await second.launch(on: .fakeSingle, callSite: nil)
        #expect(device.launches == launchesBefore + 1, "launched afresh")
        await second.finish(testFailed: false)

        let third = scope(pool)
        _ = try await third.launch(on: .fakeSingle, callSite: nil)
        #expect(device.launches == launchesBefore + 1, "reused the passing test's launch")
        await third.finish(testFailed: false)
        await pool.drain()
        #expect(try await app.state() == .notRunning, "drained at the end of the suite")
    }

    @Test
    func `other launch options launch afresh on the same device`() async throws {
        let pool = LaunchPool()
        let first = scope(pool)
        let app = try await first.launch(on: .fakeSingle, callSite: nil)
        let device = try #require(app.device as? FakeDevice)
        await first.finish(testFailed: false)

        let second = scope(pool, UITestConfiguration(app: sharedApp, environment: ["START_COUNT": "5"], launchPolicy: .perSuite))
        let other = try await second.launch(on: .fakeSingle, callSite: nil)
        #expect(other.device.id == device.id, "took the idle device instead of waiting for another")
        #expect(try await other[id: "countLabel"].read(\.label) == "Count: 5")
        await second.finish(testFailed: false)
        await pool.drain()
    }

    @Test(.timeLimit(.minutes(1)))
    func `a device idle in one suite's pool goes to a test case that needs it`() async throws {
        let pool = LaunchPool()
        let pooled = scope(pool)
        _ = try await pooled.launch(on: .fakeSingle, callSite: nil)
        await pooled.finish(testFailed: false)

        // Another suite, not sharing launches, needs the only device: it would
        // wait forever if the idle app kept it.
        let other = scope(nil, UITestConfiguration(app: sharedApp))
        let app = try await other.launch(on: .fakeSingle, callSite: nil)
        #expect(try await app.state() == .runningForeground)
        await other.finish(testFailed: false)
        await pool.drain()
    }

    @Test
    func `tests that set permissions always launch afresh`() async throws {
        let pool = LaunchPool()
        let configuration = UITestConfiguration(app: sharedApp, permissions: [.camera: .granted], launchPolicy: .perSuite)
        let first = scope(pool, configuration)
        let app = try await first.launch(on: .fakeSingle, callSite: nil)
        let device = try #require(app.device as? FakeDevice)
        await first.finish(testFailed: false)
        let launches = device.launches
        let second = scope(pool, configuration)
        _ = try await second.launch(on: .fakeSingle, callSite: nil)
        #expect(device.launches == launches + 1)
        await second.finish(testFailed: false)
        await pool.drain()
    }

    @Test
    func `an app relaunched with other options is pooled as what it now is`() async throws {
        let pool = LaunchPool()
        let first = scope(pool)
        let app = try await first.launch(on: .fakeSingle, callSite: nil)
        let device = try #require(app.device as? FakeDevice)
        let relaunched = try await app.relaunch(layering: LaunchOptions(environment: ["START_COUNT": "7"]))
        #expect(try await relaunched[id: "countLabel"].read(\.label) == "Count: 7")
        await first.finish(testFailed: false)
        let launches = device.launches

        let plain = scope(pool)
        let other = try await plain.launch(on: .fakeSingle, callSite: nil)
        #expect(device.launches == launches + 1, "the pooled app was launched with other options")
        #expect(try await other[id: "countLabel"].read(\.label) == "Count: 0")
        await plain.finish(testFailed: false)
        await pool.drain()
    }

    @Test
    func `a permission a test sets is reset, and its app isn't shared`() async throws {
        let pool = LaunchPool()
        let first = scope(pool)
        let app = try await first.launch(on: .fakeSingle, callSite: nil)
        let device = try #require(app.device as? FakeDevice)
        try await app.setPermission(.contacts, to: .granted)
        #expect(device.permission(.contacts) == .granted)
        await first.finish(testFailed: false)
        #expect(device.permission(.contacts) == .reset)
        #expect(await app.state() == .notRunning)
        await pool.drain()
    }

    @Test(.timeLimit(.minutes(1)))
    func `a launch cancelled partway puts settings back and frees its device`() async throws {
        let device = try await {
            let lease = try await DeviceTarget.fakeSingle.platform.lease(owner: "LaunchPoolTests")
            await lease.release()
            return try #require(lease.device as? FakeDevice)
        }()
        // Keeps the launch waiting for the app's screen.
        device.setUnanswering(true)
        defer { device.setUnanswering(false) }
        let cancelled = scope(nil, UITestConfiguration(app: sharedApp, appearance: .dark, permissions: [.camera: .granted]))
        let launch = Task { try await cancelled.launch(on: .fakeSingle, callSite: nil) }
        _ = try await Polling.until(.seconds(5)) { device.appearanceSetting == .dark && device.permission(.camera) == .granted ? true : nil }
        try await Task.sleep(for: .milliseconds(50))
        launch.cancel()
        await #expect(throws: CancellationError.self) { try await launch.value }
        #expect(device.appearanceSetting == .light)
        #expect(device.permission(.camera) == .reset)
        device.setUnanswering(false)
        let lease = try await DeviceTarget.fakeSingle.platform.lease(owner: "LaunchPoolTests")
        await lease.release()
    }
}

/// `.retrying` with `.uiTest`: each attempt gets a fresh launch.
@Suite(.uiTest(sharedApp, on: .fakeRetry))
struct UIRetryTests {

    static let attempts = Locked(0)

    @Test(.retrying(upTo: 2))
    func `a failing attempt is retried on a fresh launch`() async throws {
        let attempt = Self.attempts.withLock { $0 += 1; return $0 }
        let app = try RunningApp.current
        let device = try #require(app.device as? FakeDevice)
        #expect(device.launches == attempt, "one launch per attempt")
        #expect(try await app[id: "countLabel"].read(\.label) == "Count: 0", "a fresh app")
        try await app.buttons[id: "incrementButton"].tap()
        // Flaky on purpose: the first attempt fails (reported as a warning).
        #expect(attempt == 2, "flaky on purpose: fails on the first attempt")
    }
}
