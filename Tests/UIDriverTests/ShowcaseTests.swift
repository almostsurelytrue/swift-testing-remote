import BridgeCore
import FakeDevices
import Foundation
import Testing
@testable import UIDriver
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

/// Gestures, scrolling, controls, conditions, and device settings against the
/// fake backend's showcase screen.
struct ShowcaseTests {

    func launch(
        _ capabilities: DeviceCapabilities = .fake(),
        arguments: [String] = ["-Showcase"]
    ) async throws -> (RunningApp, FakeDevice) {
        let platform = FakePlatform(id: "fake", capabilities: capabilities, devices: 1)
        let device = try await platform.lease(owner: "test").device as! FakeDevice
        return try await (RunningApp.launch(.fake("fake"), on: device, options: LaunchOptions(arguments: arguments)), device)
    }

    // MARK: Scrolling

    @Test
    func `scrolls a list until a row is revealed`() async throws {
        let (app, device) = try await launch()
        let row = app.cells[id: "row-25"]
        #expect(try await !row.exists, "Rows below the fold aren't in the hierarchy")
        try await app[id: "itemsList"].scroll(toReveal: row)
        let frame = try #require(try await row.snapshot()?.frame)
        #expect(FakeDevice.listFrame.contains(CGPoint(x: frame.midX, y: frame.midY)))
        #expect(device.gestures.count >= 3)
        try await app[id: "itemsList"].scroll(toReveal: app.cells[id: "row-2"])
        #expect(try await app.cells[id: "row-2"].exists, "It scrolls back up when the target is above")
    }

    @Test
    func `scrolls an element into view through the largest scroller`() async throws {
        let (app, _) = try await launch()
        try await app.staticTexts[label: "Item 18"].scrollIntoView()
        #expect(try await app.staticTexts[label: "Item 18"].wait(until: .isHittable) != nil)
    }

    @Test
    func `stops at the end of the content with a clear failure`() async throws {
        let (app, _) = try await launch()
        let line = #line + 2
        do {
            try await app[id: "itemsList"].scroll(toReveal: app.cells[id: "row-99"], direction: .up, maxSwipes: 30)
            Issue.record("Expected a failure")
        } catch let error as UIDriverError {
            #expect(error.callSite?.line == line)
            #expect(error.description.contains("wasn't revealed after"))
            #expect(!error.description.contains("30 swipe"), "It stopped once the list stopped moving")
        }
    }

    // MARK: Controls

    @Test
    func `turns a row-wide toggle on and off`() async throws {
        let (app, _) = try await launch()
        let toggle = app.switches[id: "notificationsToggle"]
        try await toggle.setOn(true)
        #expect(try await toggle.read(\.isOn) == true)
        try await toggle.setOn(true)
        try await toggle.setOn(false)
        try await toggle.wait(until: .isOff)
    }

    @Test
    func `adjusts a slider by dragging its thumb`() async throws {
        let (app, device) = try await launch()
        let slider = app.sliders[id: "volumeSlider"]
        try await slider.adjust(toNormalizedPosition: 0.8)
        let value = try #require(try await slider.read(\.normalizedValue))
        #expect(abs(value - 0.8) <= 0.05)
        #expect(device.gestures.last?.fingers.count == 1)
    }

    @Test
    func `steps a stepper with its buttons`() async throws {
        let (app, _) = try await launch()
        try await app[id: "quantityStepper"].step(by: 3)
        try await app[id: "quantityLabel"].wait(until: .label("Quantity: 4"))
        try await app[id: "quantityStepper"].step(by: -2)
        try await app[id: "quantityLabel"].wait(until: .label("Quantity: 2"))
    }

    // MARK: Gestures

    @Test
    func `multi-finger gestures and normalized taps reach the device`() async throws {
        let (app, device) = try await launch()
        try await app[id: "itemsList"].pinch(scale: 2)
        try await app[id: "itemsList"].rotate(by: .pi / 4)
        try await app[id: "itemsList"].twoFingerTap()
        #expect(device.gestures.map(\.fingers.count) == [2, 2, 2])
        let pinch = device.gestures[0].fingers
        let startSpread = abs(pinch[1][0].x - pinch[0][0].x)
        let endSpread = abs(pinch[1].last!.x - pinch[0].last!.x)
        #expect(endSpread > startSpread * 1.9)

        try await app.switches[id: "notificationsToggle"].tap(atNormalizedPoint: CGPoint(x: 0.95, y: 0.5))
        #expect(try await app.switches[id: "notificationsToggle"].read(\.isOn) == true)
        await #expect(throws: UIDriverError.self) {
            try await app.switches[id: "notificationsToggle"].tap(atNormalizedPoint: CGPoint(x: 1.5, y: 0.5))
        }
    }

    @Test
    func `press and drag travels as one touch`() async throws {
        let (app, device) = try await launch()
        try await app.cells[id: "row-1"].press(for: .milliseconds(300), thenDragTo: app.cells[id: "row-4"])
        let path = try #require(device.gestures.last?.fingers.first)
        #expect(path.first!.y < path.last!.y)
        #expect(path.prefix(5).allSatisfy { $0 == path[0] }, "It holds before moving")
    }

    // MARK: Queries and conditions

    @Test
    func `children, containing, and collection waits`() async throws {
        let (app, _) = try await launch()
        let stepper = app[id: "quantityStepper"]
        #expect(try await stepper.children(matching: .button).count() == 2)
        #expect(try await app[id: "itemsList"].children(matching: .staticText).count() == 0, "Labels are grandchildren")
        #expect(try await app[id: "itemsList"].descendants(matching: .staticText).count() == 6)
        let row = app.cells.containing(.label("Item 3")).first
        #expect(try await row.read(\.identifier) == "row-3")
        try await app.cells.wait(until: .count(atLeast: 6))
        await #expect(throws: UIDriverError.self) {
            try await app.cells.wait(until: .count(50), timeout: .milliseconds(100))
        }
        #expect(try await app.cells.elements().count == 6)
    }

    @Test
    func `combined and hit-test conditions`() async throws {
        let (app, device) = try await launch()
        let button = app.buttons[id: "microphoneButton"]
        try await button.wait(until: .isHittable && .isEnabled)
        try await button.wait(until: !.isSelected)
        device.cover(true)
        #expect(try await !button.isHittable)
        device.cover(false)
        #expect(try await button.isHittable)
        try await button.wait(until: .attribute(\.label, equals: "Use Microphone"))
        try await app.sliders[id: "volumeSlider"].wait(until: .valueContaining("%") || .doesNotExist)
    }

    // MARK: App state and system

    @Test
    func `reports foreground and background states`() async throws {
        let (app, _) = try await launch()
        #expect(await app.state() == .runningForeground)
        try await app.press(.home)
        try await app.wait(for: .runningBackground)
        try await app.activate()
        try await app.wait(for: .runningForeground)
        try await app.terminate()
        #expect(await app.state() == .notRunning)
    }

    @Test
    func `answers a system alert over the app`() async throws {
        let (app, _) = try await launch()
        try await app.buttons[id: "microphoneButton"].tap()
        let title = try await app.handleSystemAlert(tapping: "Allow")
        #expect(title?.contains("microphone") == true)
        try await app.buttons[id: "microphoneButton"].wait(until: .isEnabled)
        await #expect(throws: UIDriverError.self) {
            try await app.handleSystemAlert(tapping: "Allow", timeout: .milliseconds(100))
        }
    }

    @Test
    func `changes device settings`() async throws {
        let (app, device) = try await launch()
        try await app.setAppearance(.dark)
        try await app.rotate(to: .landscapeLeft)
        try await app.setLocation(DeviceLocation(latitude: 51.5, longitude: -0.12))
        try await app.setPermission(.camera, to: .granted)
        try await app.setClipboard("copied")
        #expect(device.appearanceSetting == .dark)
        #expect(device.orientationSetting == .landscapeLeft)
        #expect(device.locationSetting?.latitude == 51.5)
        #expect(device.permission(.camera) == .granted)
        #expect(try await app.clipboard() == "copied")
        try await app.press(.character("c"), modifiers: .command)
        try await app.open(URL(string: "demo://count/5")!)
        #expect(device.openedURLs.count == 1)
        #expect(app.transcript.text.contains("appearance  dark"))
    }

    @Test
    func `relaunch keeps the launch options unless given new ones`() async throws {
        let (app, device) = try await launch(arguments: ["-Showcase", "-Extra"])
        let again = try await app.relaunch()
        #expect(device.lastLaunchOptions.arguments == ["-Showcase", "-Extra"])
        #expect(again.process.processIdentifier != app.process.processIdentifier)
        _ = try await again.relaunch(layering: LaunchOptions(arguments: ["-More"], environment: ["A": "1"]))
        #expect(device.lastLaunchOptions.arguments == ["-Showcase", "-Extra", "-More"])
        #expect(device.lastLaunchOptions.environment == ["A": "1"])
    }

    // MARK: Diagnostics

    @Test
    func `records the screen around a body`() async throws {
        let (app, _) = try await launch()
        let video = try await app.recordScreen {
            try await app.switches[id: "notificationsToggle"].setOn(true)
        }
        #expect(video == Data("fake video".utf8))
        struct Stop: Error {}
        await #expect(throws: Stop.self) {
            _ = try await app.recordScreen { throw Stop() }
        }
    }

    @Test
    func `audits accessibility`() async throws {
        let (app, _) = try await launch()
        let findings = try await app.accessibilityFindings()
        let tiny = findings.filter { $0.element.identifier == "tinyButton" }
        #expect(Set(tiny.map(\.kind)) == [.missingLabel, .smallTouchTarget])
        #expect(findings.count == 2, "\(findings)")
        let excused = try await app.accessibilityFindings(ignoring: { $0.element.identifier == "tinyButton" })
        #expect(excused.isEmpty)
    }

    @Test
    func `audit flags duplicate identifiers outside lists`() {
        let root = ElementSnapshot(elementType: .application, frame: CGRect(x: 0, y: 0, width: 400, height: 800), children: [
            ElementSnapshot(elementType: .button, identifier: "save", label: "Save", frame: CGRect(x: 0, y: 0, width: 100, height: 50)),
            ElementSnapshot(elementType: .button, identifier: "save", label: "Save", frame: CGRect(x: 0, y: 60, width: 100, height: 50)),
            ElementSnapshot(elementType: .table, children: [
                ElementSnapshot(elementType: .cell, identifier: "row", frame: CGRect(x: 0, y: 120, width: 100, height: 50)),
                ElementSnapshot(elementType: .cell, identifier: "row", frame: CGRect(x: 0, y: 180, width: 100, height: 50)),
            ]),
            ElementSnapshot(elementType: .button, label: "+", frame: CGRect(x: 0, y: 240, width: 50, height: 50)),
        ])
        let findings = AccessibilityAudit.findings(in: root, minimumTouchTarget: 44)
        #expect(findings.map(\.kind) == [.meaninglessLabel, .duplicateIdentifier])
    }

    #if canImport(ImageIO)
    @Test
    func `crops element screenshots`() throws {
        // A 4x2 image at 2x scale over a 2x1 coordinate space. Crop the right half.
        let context = CGContext(data: nil, width: 4, height: 2, bitsPerComponent: 8, bytesPerRow: 16, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 4, height: 2))
        let image = context.makeImage()!
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
        let cropped = try ImageCropping.crop(data as Data, to: CGRect(x: 1, y: 0, width: 1, height: 1), in: CGSize(width: 2, height: 1))
        let source = CGImageSourceCreateWithData(cropped as CFData, nil)!
        let result = CGImageSourceCreateImageAtIndex(source, 0, nil)!
        #expect(result.width == 2 && result.height == 2)
    }
    #endif

    @Test
    func `parses values for switches and sliders`() {
        #expect(ElementSnapshot(elementType: .switch, value: "1").isOn == true)
        #expect(ElementSnapshot(elementType: .switch, value: "0").isOn == false)
        #expect(ElementSnapshot(elementType: .slider, value: "25%").normalizedValue == 0.25)
        #expect(ElementSnapshot(elementType: .slider, value: "30", platformAttributes: ["range": "0,60"]).normalizedValue == 0.5)
        #expect(ElementSnapshot(elementType: .slider, value: "0.4").normalizedValue == 0.4)
    }
}
