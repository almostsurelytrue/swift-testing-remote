import CoreGraphics
import DemoApp
import Foundation
import Testing
import UIDriverTesting

/// The demo app's `-Showcase` screen on iOS and Android, one test body per
/// feature: controls, scrolling, any-language typing, two-finger gestures,
/// permission prompts, deep links, device settings, the clipboard, app
/// states, accessibility audits, and diagnostics. Where a platform can't do
/// something, `withKnownIssue(when:)` records it for that platform only.
@Suite(
    .enabled(if: TestApp.demo.isBuilt, "Run Scripts/build-apps.sh first"),
    .uiTest(.demo, arguments: ["-Showcase"]),
    .tags(.showcase)
)
struct ShowcaseTests {

    // MARK: Controls

    @Test(arguments: DeviceTarget.demoTargets)
    func `toggles, sliders, steppers, and segments`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)

        let toggle = app.switches[id: "notificationsToggle"]
        try await toggle.setOn(true)
        #expect(try await toggle.read(\.isOn) == true)
        try await toggle.setOn(false)

        let slider = app.sliders[id: "volumeSlider"]
        try await slider.adjust(toNormalizedPosition: 0.8)
        let volume = try #require(try await slider.read(\.normalizedValue))
        #expect(abs(volume - 0.8) <= 0.1, "Volume is \(volume)")

        // SwiftUI's Stepper is two buttons on iOS. Android's twin is a container.
        try await app[id: "quantityStepper"].step(by: 3)
        try await app.elements(.labelContaining("Quantity: 4")).first.wait(until: .exists)
        try await app[id: "quantityStepper"].step(by: -2)
        try await app.elements(.labelContaining("Quantity: 2")).first.wait(until: .exists)

        let large = app[id: "sizePicker"].descendants(matching: .radioButton)["L"]
        try await large.tap()
        try await large.wait(until: .isOn)
        try await app[id: "sizeLabel"].wait(until: .label("Size: L"))
    }

    // MARK: Scrolling

    @Test(arguments: DeviceTarget.demoTargets)
    func `scrolls a long list both ways`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let row = app.staticTexts[label: "Item 30"]
        #expect(try await !row.isHittable)
        try await app[id: "itemsList"].scroll(toReveal: row)
        try await row.wait(until: .isHittable)
        // Back up, finding the list on its own.
        try await app.staticTexts[label: "Item 2"].scrollIntoView()
        try await app.staticTexts[label: "Item 2"].wait(until: .isHittable)
    }

    // MARK: Text

    @Test(arguments: DeviceTarget.demoTargets)
    func `types text in any script`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        // iOS types the ASCII and pastes the rest. Android's agent sets it.
        try await app.textFields[id: "unicodeField"].typeText("Café 東京 ✓")
        try await app[id: "unicodeEcho"].wait(until: .label("Echo: Café 東京 ✓"))
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `pastes from the clipboard`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app.setClipboard("from the host")
        #expect(try await app.clipboard() == "from the host")
        let paste: KeyModifiers = target.id == "ios" ? .command : .control
        try await app.textFields[id: "unicodeField"].typeKey(.character("v"), modifiers: paste)
        try await app[id: "unicodeEcho"].wait(until: .label("Echo: from the host"))
    }

    // MARK: Gestures

    @Test(arguments: DeviceTarget.demoTargets)
    func `pinches and rotates with two fingers`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let area = app[id: "gestureArea"]
        try await area.pinch(scale: 2.5)
        try await app[id: "zoomLabel"].wait(until: .label("Zoom: in"))
        try await area.pinch(scale: 0.4)
        try await app[id: "zoomLabel"].wait(until: .label("Zoom: out"))
        // SimulatorKit's two-finger events register as pinches, but iOS never
        // recognizes them as a rotation.
        try await withKnownIssue("iOS simulators don't recognize injected two-finger rotations") {
            try await area.rotate(by: .pi / 2)
            try await app[id: "rotationLabel"].wait(until: .label("Rotation: clockwise"))
        } when: {
            target.id == "ios"
        }
    }

    // MARK: Permissions and system alerts

    @Test(.uiTest(permissions: [.microphone: .reset]), arguments: DeviceTarget.demoTargets)
    func `answers a permission prompt`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app.buttons[id: "microphoneButton"].tap()
        // Each platform's own wording for "allow".
        try await app.handleSystemAlert(tapping: target.id == "ios" ? "Allow" : "While using the app")
        try await app[id: "microphoneStatus"].wait(until: .label("Microphone: granted"))
    }

    @Test(.uiTest(permissions: [.microphone: .granted]), arguments: DeviceTarget.demoTargets)
    func `grants a permission before launch`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app[id: "microphoneStatus"].wait(until: .label("Microphone: granted"))
    }

    // MARK: Deep links and app states

    @Test(arguments: DeviceTarget.demoTargets)
    func `opens a deep link`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app.open(URL(string: "showcase-demo://open?message=Hello")!)
        try await app[id: "deepLinkLabel"].wait(until: .label("Deep link: Hello"))
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `goes to the background and comes back`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app.buttons[id: "microphoneButton"].wait(until: .exists)
        try await app.press(.home)
        try await app.wait(for: .runningBackground)
        try await app.activate()
        try await app.wait(for: .runningForeground)
        try await app[id: "appearanceLabel"].wait(until: .exists)
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `relaunches with the trait's arguments`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let relaunched = try await app.relaunch()
        #expect(relaunched.process.processIdentifier != app.process.processIdentifier)
        // Still the showcase: `-Showcase` carried over.
        try await relaunched[id: "itemsList"].wait(until: .exists)
        #expect(try RunningApp.current.process.processIdentifier == relaunched.process.processIdentifier)
    }

    // MARK: Device settings

    @Test(arguments: DeviceTarget.demoTargets)
    func `switches to dark mode and back`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app.setAppearance(.dark)
        try await app[id: "appearanceLabel"].wait(until: .label("Appearance: dark"), timeout: .seconds(15))
        // The trait puts light mode back when the test ends.
    }

    @Test(.uiTest(appearance: .dark), arguments: DeviceTarget.demoTargets)
    func `launches in dark mode`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app[id: "appearanceLabel"].wait(until: .label("Appearance: dark"))
    }

    @Test(.uiTest(locale: "de-DE"), arguments: DeviceTarget.demoTargets)
    func `launches in another language`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app[id: "localeLabel"].wait(until: .label("Language: de"))
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `rotates to landscape`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        // Simulators can't be rotated from outside the simulator.
        try await withKnownIssue("iOS simulators can't be rotated from outside") {
            try await app.rotate(to: .landscapeLeft)
            _ = try await requireEventually("The screen is wider than tall") { () -> Bool? in
                let frame = try await app.snapshot().frame
                return frame.width > frame.height ? true : nil
            }
        } when: {
            target.id == "ios"
        } matching: { issue in
            (issue.error as? UIDriverError)?.kind == .unsupported
        }
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `simulates a location`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app.setLocation(DeviceLocation(latitude: 48.8584, longitude: 2.2945))
    }

    // MARK: Accessibility

    @Test(arguments: DeviceTarget.demoTargets)
    func `audits accessibility`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app[id: "itemsList"].wait(until: .exists)
        let findings = try await app.accessibilityFindings()
        let tiny = Set(findings.filter { $0.element.identifier == "tinyButton" }.map(\.kind))
        #expect(tiny == [.missingLabel, .smallTouchTarget], "\(findings)")
        // With the deliberate flaw (and SwiftUI's compact stepper buttons) excused,
        // the screen passes, and nothing is recorded.
        try await app.auditAccessibility(ignoring: { finding in
            finding.element.identifier == "tinyButton" || finding.element.identifier?.hasPrefix("quantityStepper") == true
        })
    }

    // MARK: Diagnostics

    @Test(arguments: DeviceTarget.demoTargets)
    func `reads the app's log`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await app[id: "itemsList"].wait(until: .exists)
        let log = try await requireEventually("The app logs its appearance", timeout: .seconds(20)) { () -> String? in
            try await app.logs().flatMap { $0.contains("Showcase appeared") ? $0 : nil }
        }
        #expect(log.contains("Showcase appeared"))
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `records the screen`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let video = try await app.recordScreen {
            try await app[id: "itemsList"].scroll(toReveal: app.staticTexts[label: "Item 20"])
        }
        #expect(video.count > 10000, "\(video.count) bytes")
        Attachment.record(video, named: "\(target.id)-scroll.mp4")
    }

    @Test(arguments: DeviceTarget.demoTargets)
    func `attaches element screenshots`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        let image = try await app.switches[id: "notificationsToggle"].screenshot()
        #expect(image.count > 100)
        try await app.switches[id: "notificationsToggle"].attachScreenshot(named: "\(target.id)-toggle")
        try await app.attachHierarchy(named: "\(target.id)-showcase")
    }
}

extension Tag {

    @Tag static var showcase: Self
}
