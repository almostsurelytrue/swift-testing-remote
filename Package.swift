// swift-tools-version: 6.3
import PackageDescription

// Works on any platform that can run the tools it drives.
var products: [Product] = [
    .library(name: "BridgeCore", targets: ["BridgeCore"]),
    .library(name: "TestingBridge", targets: ["TestingBridge"]),
    .library(name: "UIDriver", targets: ["UIDriver"]),
    .library(name: "UIDriverTesting", targets: ["UIDriverTesting"]),
    .library(name: "UIDriverAndroid", targets: ["UIDriverAndroid"]),
]

var targets: [Target] = [
    // Testing an external process: commands, leases, waits, transcripts.
    // `BridgeCore` doesn't depend on Swift Testing, so tools can use it too.
    .target(name: "CBridgeProcess"),
    .target(name: "BridgeCore", dependencies: ["CBridgeProcess"]),
    .target(name: "TestingBridge", dependencies: ["BridgeCore"]),
    .testTarget(name: "BridgeCoreTests", dependencies: ["BridgeCore"]),
    .testTarget(name: "TestingBridgeTests", dependencies: ["TestingBridge"]),

    // UI tests for any platform with a backend. `UIDriver` doesn't depend on
    // Swift Testing. `UIDriverTesting` adds the `.uiTest` trait.
    .target(name: "UIDriver", dependencies: ["BridgeCore"]),
    .target(name: "UIDriverTesting", dependencies: ["UIDriver", "TestingBridge"]),
    // An in-memory backend, to test the driver without devices.
    .target(name: "FakeDevices", dependencies: ["UIDriver"], path: "Tests/FakeDevices"),
    .testTarget(name: "UIDriverTests", dependencies: ["UIDriver", "FakeDevices"]),
    .testTarget(name: "UIDriverTestingTests", dependencies: ["UIDriverTesting", "FakeDevices"]),

    // The Android Emulator backend. `Agent` is the on-device agent's source,
    // built into an APK on first use.
    .target(name: "UIDriverAndroid", dependencies: ["UIDriver", "BridgeCore"], resources: [.copy("Agent")]),
    .testTarget(name: "UIDriverAndroidTests", dependencies: ["UIDriverAndroid"], exclude: ["Fixtures"]),
]

#if os(macOS)
products += [
    .library(name: "UIDriverIOS", targets: ["UIDriverIOS"]),
    .library(name: "UIDriverApp", targets: ["UIDriverApp"]),
    .library(name: "UITesting", targets: ["UITesting"]),
]

targets += [
    // The iOS Simulator backend. `CSimBridge` calls the private frameworks.
    .target(name: "CSimBridge", dependencies: ["CBridgeProcess"], linkerSettings: [.linkedFramework("AppKit", .when(platforms: [.macOS]))]),
    .target(name: "UIDriverIOS", dependencies: ["CSimBridge", "UIDriver", "BridgeCore"]),
    .testTarget(name: "UIDriverIOSTests", dependencies: ["UIDriverIOS"]),

    // Linked by apps, to tell tests when the app is busy. No test code. Android
    // apps compile the Java file in `Android` instead.
    .target(name: "UIDriverApp", exclude: ["Android"]),
    .testTarget(name: "UIDriverAppTests", dependencies: ["UIDriverApp"]),

    // Swift Testing over XCUIAutomation, for Xcode UI-test targets only: it
    // links frameworks that exist only inside test bundles. Empty on macOS.
    .target(name: "UITesting"),
    .testTarget(
        name: "UITestingTests",
        dependencies: ["UITesting"],
        // A test file sees only the members of modules it imports, so
        // `PublicAPITests.swift`, which imports nothing but UITesting, proves
        // tests never need XCTest or XCUIAutomation.
        swiftSettings: [.enableUpcomingFeature("MemberImportVisibility")]
    ),
]
#endif

let package = Package(
    name: "swift-testing-remote",
    platforms: [
        .iOS(.v17),
        .macOS(.v15),
        .tvOS(.v17),
    ],
    products: products,
    targets: targets
)
