import Foundation
import Testing
import UIDriver
@testable import UIDriverAndroid

struct UIAutomatorHierarchyTests {

    /// A real `uiautomator dump` of the demo app, launched with START_COUNT=41.
    static let dump = try! String(
        contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("Fixtures/demo-dump.xml"),
        encoding: .utf8
    )

    @Test
    func `maps the dump onto the element model`() throws {
        let root = try UIAutomatorHierarchy.parse(Self.dump)
        #expect(root.elementType == .application)
        #expect(root.appIdentifier == "dev.experiment.demoapp")
        let elements = root.allElements
        let count = try #require(elements.first { $0.identifier == "countLabel" })
        #expect(count.elementType == .staticText)
        #expect(count.label == "Count: 41")
        let button = try #require(elements.first { $0.identifier == "incrementButton" })
        #expect(button.elementType == .button)
        #expect(button.label == "Increment")
        #expect(button.frame.width > 0 && button.isEnabled)
        let field = try #require(elements.first { $0.identifier == "nameField" })
        #expect(field.elementType == .textField)
        #expect(field.label == nil)
        #expect(field.value == "Name", "An empty field reports its hint, as on iOS")
        #expect(field.placeholder == "Name")
        #expect(root.hitTest(button.center)?.identifier == "incrementButton")
    }

    @Test
    func `rejects output without A hierarchy`() {
        #expect(throws: UIDriverError.self) { try UIAutomatorHierarchy.parse("ERROR: could not get idle state.") }
    }

    @Test
    func `maps classes to types`() {
        let type = { UIAutomatorHierarchy.elementType(className: $0, attributes: $1, hasChildren: false) }
        #expect(type("android.widget.EditText", ["password": "true"]) == .secureTextField)
        #expect(type("android.widget.CheckBox", [:]) == .checkBox)
        #expect(type("android.widget.RadioButton", [:]) == .radioButton)
        #expect(type("android.widget.SeekBar", [:]) == .slider)
        #expect(type("android.widget.ProgressBar", [:]) == .progressIndicator)
        #expect(type("android.widget.Spinner", [:]) == .picker)
        #expect(type("android.webkit.WebView", [:]) == .webView)
        #expect(type("android.view.View", ["checkable": "true"]) == .switch)
        #expect(type("androidx.recyclerview.widget.RecyclerView", [:]) == .table)
        #expect(type("android.view.View", [:]) == .other)
    }

    @Test
    func `bounds and quoting`() {
        #expect(UIAutomatorHierarchy.bounds("[48,912][1032,1015]") == CGRect(x: 48, y: 912, width: 984, height: 103))
        #expect(AndroidSDK.quote("Ann%sLee") == "Ann%sLee")
        #expect(AndroidSDK.quote("Zed & Ann #2") == "'Zed & Ann #2'")
        #expect(AndroidSDK.quote("it's") == "'it'\\''s'")
    }
}

struct AndroidSystemTests {

    @Test
    func `a document of every window puts the top window in front`() throws {
        let xml = """
        <?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0" windows="true">\
        <node index="0" class="android.widget.FrameLayout" package="dev.experiment.demoapp" bounds="[0,0][1080,2400]">\
        <node index="0" class="android.widget.Button" package="dev.experiment.demoapp" text="Increment" bounds="[0,0][500,100]"/></node>\
        <node index="1" class="android.widget.FrameLayout" package="com.android.permissioncontroller" bounds="[100,800][980,1600]">\
        <node index="0" class="android.widget.Button" package="com.android.permissioncontroller" text="Allow" bounds="[150,1400][930,1500]"/></node>\
        </hierarchy>
        """
        let root = try UIAutomatorHierarchy.parse(document: Data(xml.utf8))
        #expect(root.appIdentifier == "com.android.permissioncontroller")
        let app = LaunchedProcess(appIdentifier: "dev.experiment.demoapp", processIdentifier: nil, state: Alive())
        let (button, _) = try #require(RunningApp.alertButton("Allow", in: root, owner: app))
        #expect(button.frame.minY == 1400)
        #expect(RunningApp.alertButton("Increment", in: try UIAutomatorHierarchy.parse(document: Data(xml.replacingOccurrences(of: " windows=\"true\"", with: "").utf8)), owner: app) == nil)
    }

    @Test
    func `reads slider ranges`() throws {
        let xml = """
        <?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0">\
        <node index="0" class="android.widget.SeekBar" package="p" resource-id="p:id/volume" range-min="0.0" range-max="200.0" range-current="50.0" bounds="[0,0][1000,100]"/>\
        </hierarchy>
        """
        let slider = try #require(UIAutomatorHierarchy.parse(document: Data(xml.utf8)).allElements.first { $0.identifier == "volume" })
        #expect(slider.elementType == .slider)
        #expect(slider.normalizedValue == 0.25)
    }

    @Test
    func `maps keys, modifiers, rotations, and permissions`() {
        #expect(AndroidDevice.keyCode(for: .character("c")).code == 31)
        #expect(AndroidDevice.keyCode(for: .character("7")).code == 14)
        #expect(AndroidDevice.keyCode(for: .forwardDelete).code == 112)
        #expect(AndroidDevice.metaState(for: [.control, .shift]) == 0x1 | 0x40 | 0x1000 | 0x2000)
        for orientation in DeviceOrientation.allCases {
            #expect(AndroidDevice.orientation(rotation: AndroidDevice.rotation(for: orientation)) == orientation)
        }
        #expect(AndroidDevice.permissions(for: .microphone) == ["android.permission.RECORD_AUDIO"])
        #expect(AndroidDevice.permissions(for: .platform("BODY_SENSORS")) == ["android.permission.BODY_SENSORS"])
    }
}

private struct Alive: TargetStateProvider {

    func currentState() async -> TargetState {
        .running
    }
}

struct AndroidSettingsTests {

    @Test
    func `reads android settings`() {
        let settings = AndroidEmulatorSettings.fromEnvironment([
            "UIDRIVER_ANDROID_SYSTEM_IMAGE": "system-images;android-34;google_apis;arm64-v8a",
            "UIDRIVER_ANDROID_BASE_PORT": "5700",
            "UIDRIVER_POOL_SIZE": "3",
        ])
        #expect(settings.systemImage == "system-images;android-34;google_apis;arm64-v8a")
        #expect(settings.basePort == 5700)
        #expect(settings.pool.capacity == 3)
        #expect(settings.avdHome.path.hasSuffix("Library/Developer/UIDriver/Android/avd"))
        #expect(!settings.debugProxyForEveryLaunch)
        #expect(AndroidEmulatorSettings.fromEnvironment(["UIDRIVER_ANDROID_DEBUG_PROXY": "1"]).debugProxyForEveryLaunch)
    }

    @Test
    func `finds managed AVDs and their images, and numbers their ports`() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent("avd-home-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: home) }
        func avd(_ name: String, image: String?) throws {
            let directory = home.appendingPathComponent("\(name).avd")
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try "path=\(directory.path)\n".write(to: home.appendingPathComponent("\(name).ini"), atomically: true, encoding: .utf8)
            if let image {
                try "hw.lcd.density=420\nimage.sysdir.1 = system-images/\(image)/\nhw.ramSize=2048\n"
                    .write(to: directory.appendingPathComponent("config.ini"), atomically: true, encoding: .utf8)
            }
        }
        try avd("UIDriver-Android-2", image: "android-36/google_apis/arm64-v8a")
        try avd("UIDriver-Android-1", image: "android-34/google_apis/arm64-v8a")
        try avd("UIDriver-Android-x", image: nil)
        try avd("Pixel_9_API_36", image: "android-36/google_apis/arm64-v8a")
        try avd("UIDriver-Android-3", image: nil)

        let avds = AndroidEmulatorProvider.managedAVDs(in: home, namePrefix: "UIDriver-Android")
        #expect(avds.map(\.number) == [1, 2, 3], "the user's AVDs and odd names are left alone")
        #expect(avds[0].image == "system-images;android-34;google_apis;arm64-v8a")
        #expect(avds[1].image == "system-images;android-36;google_apis;arm64-v8a")
        #expect(avds[2].image == "", "no config.ini yet")
        #expect([1, 2, 3].map { AndroidEmulatorProvider.port(for: $0, basePort: 5600) } == [5600, 5602, 5604])
    }
}
