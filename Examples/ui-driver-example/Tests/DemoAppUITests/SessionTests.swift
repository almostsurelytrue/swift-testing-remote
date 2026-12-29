import DemoApp
import Foundation
import Testing
import UIDriverTesting

/// Idle synchronization with the demo apps' beacon (`UIDriverApp`),
/// on iOS and Android: the Showcase screen's Load button keeps the app busy
/// for 1.5 seconds.
@Suite(
    .enabled(if: TestApp.demo.isBuilt, "Run Scripts/build-apps.sh first"),
    .uiTest(.demo, arguments: ["-Showcase"], waitsForIdle: true),
    .tags(.showcase)
)
struct IdleSyncTests {

    @Test(arguments: DeviceTarget.demoTargets)
    func `a read waits for the app to finish loading`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app.buttons[id: "loadButton"].tap()
        // No wait for loading to finish: the read waits until the app is idle.
        #expect(try await app[id: "loadStatus"].read(\.label) == "Load: done")
        #expect(app.transcript.text.contains("idle"))
    }

    @Test(.uiTest(waitsForIdle: false), arguments: DeviceTarget.demoTargets)
    func `without it, tests see the app mid-load`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app.buttons[id: "loadButton"].tap()
        try await app[id: "loadStatus"].wait(until: .label("Load: loading"))
        try await app[id: "loadStatus"].wait(until: .label("Load: done"))
    }
}

/// `launchPolicy: .perSuite`: three test cases per platform, one launch per
/// device. A test case that reuses the launch sees the count the previous one
/// left. (When another suite needs the device meanwhile, it takes it, and the
/// next test case launches afresh: reuse saves time but isn't guaranteed.)
@Suite(
    .enabled(if: TestApp.demo.isBuilt, "Run Scripts/build-apps.sh first"),
    .uiTest(.demo, launchPolicy: .perSuite),
    .serialized
)
struct SharedLaunchTests {

    /// Test cases run so far, per platform.
    static let runs = Locked<[String: Int]>([:])

    private func incrementAndCheck(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let reused = app.transcript.text.contains("reused")
        let count = reused ? Self.runs.value[target.id, default: 0] : 0
        #expect(!reused || count > 0, "only a launch a test case left behind is reused")
        try await app[id: "countLabel"].wait(until: .label("Count: \(count)"))
        try await app.buttons[id: "incrementButton"].tap()
        Self.runs.withLock { $0[target.id] = count + 1 }
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func first(on target: DeviceTarget) async throws {
        try await incrementAndCheck(on: target)
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func second(on target: DeviceTarget) async throws {
        try await incrementAndCheck(on: target)
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func third(on target: DeviceTarget) async throws {
        try await incrementAndCheck(on: target)
    }
}
