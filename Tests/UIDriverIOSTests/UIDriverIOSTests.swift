import Foundation
import Testing
import UIDriver
@testable import UIDriverIOS

struct IOSMappingTests {

    @Test
    func `maps accessibility roles to types`() {
        #expect(ElementSnapshot.elementType(role: "AXButton", subrole: nil) == .button)
        #expect(ElementSnapshot.elementType(role: "AXTextField", subrole: "AXSecureTextField") == .secureTextField)
        #expect(ElementSnapshot.elementType(role: "AXGroup", subrole: "AXTabBar") == .tabBar)
        #expect(ElementSnapshot.elementType(role: "AXSomethingNew", subrole: nil) == .other)
    }

    @Test
    func `maps the US keyboard`() throws {
        let strokes = try KeyStroke.strokes(for: "aZ1!-_ \n")
        #expect(strokes.map(\.usage) == [0x04, 0x1D, 0x1E, 0x1E, 0x2D, 0x2D, 0x2C, 0x28])
        #expect(strokes.map { !$0.modifiers.isEmpty } == [false, true, false, true, false, true, false, false])
        #expect(throws: UIDriverError.self) { try KeyStroke.strokes(for: "é") }
    }

    @Test
    func `reads IOS settings`() {
        let settings = IOSSimulatorSettings.fromEnvironment(["UIDRIVER_IOS_DEVICE_TYPE": "iPad Pro 13-inch (M5)", "UIDRIVER_DEVICES": "A"])
        #expect(settings.deviceType == "iPad Pro 13-inch (M5)")
        #expect(settings.deviceSet == .default, "Explicit devices live in the default set")
        #expect(IOSSimulatorSettings.fromEnvironment([:]).deviceSet == .uiDriver)
    }

    @Test
    func `artifacts read the bundle identifier`() throws {
        let app = FileManager.default.temporaryDirectory.appendingPathComponent("Probe-\(UUID().uuidString).app")
        try FileManager.default.createDirectory(at: app, withIntermediateDirectories: true)
        try (["CFBundleIdentifier": "dev.example.Probe"] as NSDictionary).write(to: app.appendingPathComponent("Info.plist"))
        #expect(AppArtifact.iOS(app: app).identifier == "dev.example.Probe")
    }

    @Test
    func `maps newer roles`() {
        #expect(ElementSnapshot.elementType(role: "AXIncrementor", subrole: nil) == .stepper)
        #expect(ElementSnapshot.elementType(role: "AXRadioGroup", subrole: nil) == .segmentedControl)
        #expect(ElementSnapshot.elementType(role: "AXGroup", subrole: "AXDialog") == .alert)
        #expect(ElementSnapshot.elementType(role: "AXProgressIndicator", subrole: nil) == .progressIndicator)
        #expect(ElementSnapshot.elementType(role: "AXWebArea", subrole: nil) == .webView)
    }

    @Test
    func `splits text into typed and pasted runs`() {
        // "Caf" typed, "é" pasted, " " typed, "東京" pasted, "!" typed.
        let runs = KeyStroke.runs(of: "Café 東京!")
        #expect(runs.count == 5)
        #expect(runs[1] == .pasted("é"))
        #expect(runs[3] == .pasted("東京"))
        if case let .typed(strokes) = runs[0] {
            #expect(strokes.count == 3)
        }
        #expect(KeyStroke.runs(of: "plain").count == 1)
    }

    @Test
    func `maps keys and modifiers`() throws {
        let copy = try KeyStroke.stroke(for: .character("C"))
        #expect(copy.usage == 0x06 && copy.modifiers.isEmpty, "The key, not the capital")
        #expect(KeyStroke.usages(for: [.command, .shift]) == [KeyStroke.shift, KeyStroke.command])
        #expect(try KeyStroke.stroke(for: .forwardDelete).usage == 0x4C)
        #expect(throws: UIDriverError.self) { try KeyStroke.stroke(for: .character("é")) }
    }

    /// Reports as macOS writes them: a one-line header, then the details.
    @Test
    func `a crash report belongs to its app on its simulator`() {
        func report(bundle: String, pid: Int32, udid: String) -> String {
            """
            {"app_name":"DemoApp","bundleID":"\(bundle)","bug_type":"309"}
            {
              "pid" : \(pid),
              "parentPid" : 77,
              "coalitionName" : "com.apple.CoreSimulator.SimDevice.\(udid)",
            }
            """
        }
        let process = LaunchedProcess(appIdentifier: "dev.demo", processIdentifier: 500, state: LocalProcessState(processIdentifier: 500))
        func matches(_ text: String) -> Bool {
            IOSSimulatorDevice.isCrashReport(text, of: process, on: "AAAA-1")
        }
        #expect(matches(report(bundle: "dev.demo", pid: 500, udid: "AAAA-1")))
        #expect(matches(report(bundle: "dev.demo", pid: 501, udid: "AAAA-1")), "an earlier run in the same test")
        #expect(!matches(report(bundle: "dev.demo", pid: 501, udid: "BBBB-2")), "a test running in parallel")
        #expect(!matches(report(bundle: "dev.other", pid: 501, udid: "AAAA-1")))
        #expect(!matches(report(bundle: "dev.other", pid: 5001, udid: "AAAA-1")))
    }

    @Test
    func `passes the locale as launch arguments`() {
        #expect(IOSSimulatorDevice.localeArguments("de-DE") == ["-AppleLanguages", "(de-DE)", "-AppleLocale", "de_DE"])
        #expect(IOSSimulatorDevice.localeArguments(nil).isEmpty)
    }

    @Test
    func `parses simctl's device list`() throws {
        let json = """
        {"devices": {"com.apple.CoreSimulator.SimRuntime.iOS-27-2": [
          {"udid": "A-1", "name": "UIDriver-iOS-3", "state": "Booted", "isAvailable": true,
           "deviceTypeIdentifier": "com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro"}],
         "com.apple.CoreSimulator.SimRuntime.iOS-27-0": [
          {"udid": "B-2", "name": "UIDriver-iOS-1", "state": "Shutdown", "isAvailable": false,
           "availabilityError": "runtime profile not found", "deviceTypeIdentifier": "x"}]}}
        """
        let devices = try Simctl.parseDevices(Data(json.utf8)).sorted { $0.udid < $1.udid }
        #expect(devices.map(\.udid) == ["A-1", "B-2"])
        #expect(devices[0].isBooted && devices[0].runtimeIdentifier == "com.apple.CoreSimulator.SimRuntime.iOS-27-2")
        #expect(!devices[1].isAvailable)
    }

    @Test
    func `picks the newest iPhone Pro on the newest runtime that has one`() throws {
        func type(_ name: String, _ family: String) -> SimulatorRuntime.DeviceType {
            .init(identifier: "type." + name.replacingOccurrences(of: " ", with: "-"), name: name, productFamily: family)
        }
        let phones = [type("iPhone 18", "iPhone"), type("iPhone 18 Pro", "iPhone"), type("iPhone 9 Pro", "iPhone"), type("iPad Pro", "iPad")]
        let runtimes = [
            SimulatorRuntime(identifier: "rt.iOS-26-0", name: "iOS 26.0", version: "26.0", platform: "iOS", isAvailable: true, supportedDeviceTypes: phones),
            // The newest runs only a special device, one is missing, and one is tvOS.
            SimulatorRuntime(identifier: "rt.iOS-27-2", name: "iOS 27.2", version: "27.2", platform: "iOS", isAvailable: true,
                             supportedDeviceTypes: [type("iPhone Duo", "iPhone")]),
            SimulatorRuntime(identifier: "rt.iOS-28-0", name: "iOS 28.0", version: "28.0", platform: "iOS", isAvailable: false, supportedDeviceTypes: phones),
            SimulatorRuntime(identifier: "rt.tvOS-27-2", name: "tvOS 27.2", version: "27.2", platform: "tvOS", isAvailable: true, supportedDeviceTypes: phones),
        ]
        let settings = IOSSimulatorSettings.fromEnvironment([:])
        let template = try IOSSimulatorProvider.template(from: runtimes, settings: settings)
        #expect(template.runtime.name == "iOS 26.0")
        #expect(template.deviceType.name == "iPhone 18 Pro", "numeric order: 18 is newer than 9")

        let duo = try IOSSimulatorProvider.template(from: runtimes, settings: .fromEnvironment(["UIDRIVER_IOS_DEVICE_TYPE": "iPhone Duo"]))
        #expect(duo.runtime.name == "iOS 27.2" && duo.deviceType.name == "iPhone Duo")

        let pinned = try IOSSimulatorProvider.template(from: runtimes, settings: .fromEnvironment(["UIDRIVER_IOS_RUNTIME": "26.0"]))
        #expect(pinned.runtime.identifier == "rt.iOS-26-0")

        #expect(throws: UIDriverError.self) {
            try IOSSimulatorProvider.template(from: runtimes, settings: .fromEnvironment(["UIDRIVER_IOS_RUNTIME": "28.0"]))
        }
        #expect(throws: UIDriverError.self) {
            try IOSSimulatorProvider.template(from: runtimes, settings: .fromEnvironment(["UIDRIVER_IOS_DEVICE_TYPE": "Apple Watch"]))
        }
    }
}
