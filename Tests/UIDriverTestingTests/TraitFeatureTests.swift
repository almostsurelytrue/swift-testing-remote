import FakeDevices
import Foundation
import Testing
import UIDriverTesting

extension DeviceTarget {

    static let fakeShowcase = DeviceTarget(FakePlatform(id: "showcase"))
}

let showcase = TestApp("Showcase", [.fake("showcase")])

@Suite(.uiTest(showcase, arguments: ["-Showcase"]))
struct TraitFeatureTests {

    @Test(.uiTest(appearance: .dark, orientation: .landscapeRight, location: DeviceLocation(latitude: 1, longitude: 2), permissions: [.microphone: .granted]))
    func `applies device settings before launch and puts them back`() async throws {
        let app = try await launch(on: .fakeShowcase)
        let device = try #require(app.device as? FakeDevice)
        #expect(device.appearanceSetting == .dark)
        #expect(device.orientationSetting == .landscapeRight)
        #expect(device.locationSetting == DeviceLocation(latitude: 1, longitude: 2))
        #expect(device.permission(.microphone) == .granted)
        TraitFeatureTests.devices.withLock { $0.append(device) }
    }

    @Test
    func `settings a test changes are put back too`() async throws {
        let app = try await launch(on: .fakeShowcase)
        try await app.setAppearance(.dark)
        try await app.rotate(to: .portraitUpsideDown)
        TraitFeatureTests.devices.withLock { $0.append(app.device as! FakeDevice) }
    }

    @Test(.uiTest(locale: "de-DE"))
    func `passes the locale`() async throws {
        let app = try await launch(on: .fakeShowcase)
        let device = try #require(app.device as? FakeDevice)
        #expect(device.lastLaunchOptions.locale == "de-DE")
    }

    @Test
    func `a relaunched app becomes the current one`() async throws {
        let app = try await launch(on: .fakeShowcase)
        let relaunched = try await app.relaunch()
        #expect(try RunningApp.current.process.processIdentifier == relaunched.process.processIdentifier)
        #expect(relaunched.launchOptions.arguments == ["-Showcase"], "The trait's arguments carry over")
    }

    @Test
    func `audit issues are recorded at the callers line`() async throws {
        let app = try await launch(on: .fakeShowcase)
        let line = #line + 2
        try await withKnownIssue {
            try await app.auditAccessibility()
        } matching: { issue in
            issue.sourceLocation?.line == line && issue.comments.first?.rawValue.hasPrefix("Accessibility:") == true
        }
        try await app.auditAccessibility(ignoring: { $0.element.identifier == "tinyButton" })
    }

    @Test(.uiTest(logs: .always, video: .always))
    func `records video and logs`() async throws {
        let app = try await launch(on: .fakeShowcase)
        try await app.attachScreenshot()
        try await app.attachHierarchy(named: "showcase")
        try await app.switches[id: "notificationsToggle"].attachScreenshot()
    }

    static let devices = Locked<[FakeDevice]>([])
}

/// Runs after `TraitFeatureTests`: every device it changed is back to normal.
@Suite(.serialized)
struct TraitRestorationTests {

    @Test
    func `devices are restored after each test`() async throws {
        // The fake platform's devices outlive the tests above. Any it leased again were reset.
        for device in TraitFeatureTests.devices.value {
            _ = try await Polling.until(.seconds(5)) { device.appearanceSetting == .light && device.orientationSetting == .portrait ? true : nil }
            #expect(device.appearanceSetting == .light)
            #expect(device.orientationSetting == .portrait)
            #expect(device.locationSetting == nil)
        }
    }
}
