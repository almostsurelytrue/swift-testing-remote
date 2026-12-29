import FakeDevices
import Foundation
import Testing
@testable import UIDriver

/// What actions and waits do when the element, or the app, isn't in a state to
/// be used.
@Suite
struct ActionabilityTests {

    func launch(_ capabilities: DeviceCapabilities = .fake()) async throws -> (RunningApp, FakeDevice) {
        let platform = FakePlatform(id: "actionability", capabilities: capabilities, devices: 1)
        let lease = try await platform.lease(owner: "ActionabilityTests")
        let device = try #require(lease.device as? FakeDevice)
        return try await (RunningApp.launch(.fake("actionability"), on: device), device)
    }

    func failure(_ body: () async throws -> Void) async throws -> UIDriverError {
        try #require(await #expect(throws: UIDriverError.self) { try await body() })
    }

    @Test(arguments: [false, true])
    func `an element out of view isnt tapped`(hasNativeHitTest: Bool) async throws {
        let (app, device) = try await launch(.fake(hasNativeHitTest: hasNativeHitTest))
        device.add(ElementSnapshot(elementType: .button, identifier: "below", frame: CGRect(x: 100, y: 1200, width: 200, height: 40)))
        let error = try await failure { try await app[id: "below"].timeout(.milliseconds(50)).tap() }
        #expect(error.kind == .elementNotActionable)
        #expect(error.message.contains("is off screen"))
        #expect(error.message.contains("scrollIntoView()"))
        #expect(try await !app[id: "below"].isHittable)
        #expect(await app[id: "below"].waitForExistence(), "it's in the hierarchy all the same")
    }

    @Test
    func `an element without an area isnt tapped`() async throws {
        let (app, device) = try await launch()
        device.add(ElementSnapshot(elementType: .button, identifier: "empty"))
        let error = try await failure { try await app[id: "empty"].timeout(.milliseconds(50)).tap() }
        #expect(error.kind == .elementNotActionable)
        #expect(error.message.contains("has no visible area"))
    }

    @Test
    func `a disabled element is reported as disabled`() async throws {
        let (app, device) = try await launch()
        device.add(ElementSnapshot(elementType: .button, identifier: "off", frame: CGRect(x: 0, y: 500, width: 40, height: 40), isEnabled: false))
        let error = try await failure { try await app[id: "off"].timeout(.milliseconds(50)).tap() }
        #expect(error.kind == .elementNotActionable)
        #expect(error.message.contains("is disabled"))
        #expect(error.message.contains("id=\"off\""))
    }

    /// A tall element's center can be out of view while the part to tap isn't.
    @Test
    func `a tap at a point needs that point, not the center`() async throws {
        let (app, device) = try await launch()
        device.add(ElementSnapshot(elementType: .other, identifier: "tall", frame: CGRect(x: 0, y: 700, width: 400, height: 4000), platformRole: "Tall"))
        try await app[id: "tall"].timeout(.milliseconds(50)).tap(atNormalizedPoint: CGPoint(x: 0.5, y: 0.01))
        let error = try await failure { try await app[id: "tall"].timeout(.milliseconds(50)).tap() }
        #expect(error.kind == .elementNotActionable)
    }

    @Test
    func `waits and actions fail at once when the app is gone`() async throws {
        let (app, device) = try await launch()
        let patient = app[id: "countLabel"].timeout(.seconds(30))
        let clock = ContinuousClock()
        let start = clock.now
        Task {
            try? await Task.sleep(for: .milliseconds(100))
            device.crash()
        }
        let waited = try await failure { try await patient.wait(until: .label("Count: 5")) }
        #expect(waited.kind == .appExited)
        #expect(waited.message.contains("is no longer running"))
        #expect(waited.callSite != nil)
        #expect(try await failure { try await patient.tap() }.kind == .appExited)
        #expect(await !patient.waitForExistence())
        #expect(clock.now - start < .seconds(5))
    }

    @Test
    func `a crash doesnt pass for an element going away`() async throws {
        let (app, device) = try await launch()
        device.crash()
        #expect(try await failure { try await app[id: "countLabel"].wait(until: .doesNotExist) }.kind == .appExited)
        #expect(await !app[id: "countLabel"].waitForNonExistence())
    }

    @Test
    func `neither does an app that stopped answering`() async throws {
        let (app, device) = try await launch()
        device.setUnanswering(true)
        let error = try await failure { try await app[id: "countLabel"].wait(until: .doesNotExist, timeout: .milliseconds(50)) }
        #expect(error.kind == .conditionTimedOut)
        #expect(error.message.contains("didn't answer"))
        #expect(await !app[id: "countLabel"].waitForNonExistence(timeout: .milliseconds(50)))
        device.setUnanswering(false)
        #expect(await app[id: "missing"].waitForNonExistence())
    }

    @Test
    func `launching an app that crashes reports it without waiting`() async throws {
        let (_, device) = try await launch(DeviceCapabilities(
            needsStableFrames: false,
            hasNativeHitTest: false,
            verifiesTyping: false,
            defaultTimeout: .seconds(1),
            pollInterval: .milliseconds(10),
            launchTimeout: .seconds(30)
        ))
        device.setCrashesAtLaunch(true)
        let clock = ContinuousClock()
        let start = clock.now
        let error = try await failure { _ = try await RunningApp.launch(.fake("actionability"), on: device) }
        #expect(error.kind == .appExited)
        #expect(error.message.contains("exited while it was launching"))
        #expect(clock.now - start < .seconds(10))
    }

    /// Finding an element copies only its ancestors, so big screens stay cheap.
    @Test
    func `ancestors are the path to the element, root first`() async throws {
        let (app, device) = try await launch()
        let leaf = ElementSnapshot(elementType: .staticText, identifier: "leaf")
        let inner = ElementSnapshot(elementType: .group, identifier: "inner", children: [
            ElementSnapshot(elementType: .staticText, identifier: "before"), leaf,
        ])
        device.add(ElementSnapshot(elementType: .group, identifier: "outer", children: [
            ElementSnapshot(elementType: .group, identifier: "decoy"), inner,
        ]))
        let root = try await app.snapshot()
        let located = try #require(app[id: "leaf"].locate(in: root))
        #expect(located.element == leaf)
        #expect(located.ancestors.map(\.identifier) == [nil, "outer", "inner"])
        let scoped = try #require(app[id: "outer"].descendants(.identifier("leaf")).first.locate(in: root))
        #expect(scoped.ancestors.map(\.identifier) == [nil, "outer", "inner"])
        #expect(app.groups.containing(.identifier("leaf")).matches(in: root).map(\.identifier) == ["outer", "inner"])
    }
}
