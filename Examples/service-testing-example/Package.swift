// swift-tools-version: 6.2
import PackageDescription

// Testing a server process with TestingBridge. `kv-server` is the process
// under test: a tiny key-value store that speaks a line protocol over TCP.
// `ServiceDriver` leases a port, launches the server, and talks to it (no Swift Testing).
// `ServiceTesting` adds the `.server` trait.
let package = Package(
    name: "service-testing-example",
    platforms: [
        .macOS(.v15),
    ],
    products: [
        .executable(name: "kv-server", targets: ["KVServer"]),
        // Reusable for any server process: lease a port, launch, connect, and
        // the `.server` trait.
        .library(name: "ServiceDriver", targets: ["ServiceDriver"]),
        .library(name: "ServiceTesting", targets: ["ServiceTesting"]),
    ],
    dependencies: [
        .package(name: "swift-testing-remote", path: "../.."),
    ],
    targets: [
        .executableTarget(name: "KVServer"),
        .target(name: "ServiceDriver", dependencies: [.product(name: "BridgeCore", package: "swift-testing-remote")]),
        .target(name: "ServiceTesting", dependencies: [
            "ServiceDriver",
            .product(name: "TestingBridge", package: "swift-testing-remote"),
        ]),
        .testTarget(name: "KVServerTests", dependencies: ["ServiceTesting"]),
    ]
)
