import Foundation
@_exported import UIDriver
@_exported import UIDriverAndroid
@_exported import UIDriverIOS

public extension TestApp {

    /// The demo app, built for both platforms by `Scripts/build-apps.sh`: the
    /// iOS DemoApp from ../UIBridge and its Android twin from AndroidDemoApp.
    /// Both use the same test identifiers and text.
    static let demo = TestApp("DemoApp", [
        .iOS(app: builds.appendingPathComponent("ios/Build/Products/Debug-iphonesimulator/DemoApp.app")),
        .android(apk: builds.appendingPathComponent("android/DemoApp.apk"), package: "dev.experiment.demoapp", activity: ".MainActivity"),
    ])

    internal static let builds = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .deletingLastPathComponent()
        .appendingPathComponent(".build", isDirectory: true)

    /// Whether `Scripts/build-apps.sh` has built it for every platform this run
    /// covers (``DeviceTarget/demoTargets``).
    var isBuilt: Bool {
        artifacts
            .filter { artifact in DeviceTarget.demoTargets.contains { $0.id == artifact.platformID } }
            .allSatisfy { $0.location.map { FileManager.default.fileExists(atPath: $0.path) } ?? true }
    }
}

public extension DeviceTarget {

    /// Every platform the demo runs on, narrowed by `UIDRIVER_TARGETS` (for
    /// example `UIDRIVER_TARGETS=android`).
    static let demoTargets = DeviceTarget.enabled([.iOS, .android])
}
