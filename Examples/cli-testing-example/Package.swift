// swift-tools-version: 6.2
import PackageDescription

// Testing an interactive command-line program with TestingBridge, through its
// standard input and output. `calc` is the program under
// test: a tiny calculator REPL. `CalcTesting` is a ~100-line test integration
// built on the bridge: a `.calc` trait, leased scratch workspaces, and
// diagnostics at the test's line.
let package = Package(
    name: "cli-testing-example",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .executable(name: "calc", targets: ["Calc"]),
    ],
    dependencies: [
        .package(name: "swift-testing-remote", path: "../.."),
    ],
    targets: [
        .executableTarget(name: "Calc"),
        .target(name: "CalcTesting", dependencies: [.product(name: "TestingBridge", package: "swift-testing-remote")]),
        .testTarget(name: "CalcTests", dependencies: ["CalcTesting"]),
    ]
)
