// swift-tools-version: 6.2
import PackageDescription

// One UI test suite that runs, debugs, and asserts on iOS and Android.
// `Scripts/build-apps.sh` builds the iOS DemoApp (from ../UIBridge) and its
// Android twin (AndroidDemoApp) first.
let package = Package(
    name: "ui-driver-example",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .executable(name: "uidriver", targets: ["UIDriverCLI"]),
    ],
    dependencies: [
        .package(name: "swift-testing-remote", path: "../.."),
    ],
    targets: [
        // The app under test and the platforms it runs on.
        .target(name: "DemoApp", dependencies: [
            .product(name: "UIDriver", package: "swift-testing-remote"),
            .product(name: "UIDriverIOS", package: "swift-testing-remote"),
            .product(name: "UIDriverAndroid", package: "swift-testing-remote"),
        ]),
        // `swift run uidriver config|devices|sessions|shutdown|clean`
        .executableTarget(name: "UIDriverCLI", dependencies: ["DemoApp"]),
        .testTarget(name: "DemoAppUITests", dependencies: [
            "DemoApp",
            .product(name: "UIDriverTesting", package: "swift-testing-remote"),
        ]),
    ]
)
