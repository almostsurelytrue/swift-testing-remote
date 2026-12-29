import BridgeCore
import Foundation

/// Where simulators live.
///
/// CoreSimulator's default set is the one Xcode, Simulator, and Device Hub
/// show. Device Hub attaches to every booted simulator in it and takes over
/// its keyboard, buttons, and (after a fresh boot) touch input, so managed
/// simulators live in a private set.
public enum DeviceSet: Sendable, Hashable, CustomStringConvertible {

    case `default`
    case path(URL)

    /// `~/Library/Developer/UIDriver/iOS`.
    public static var uiDriver: DeviceSet {
        .path(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Developer/UIDriver/iOS", isDirectory: true))
    }

    public var path: String? {
        if case let .path(url) = self {
            url.path
        } else {
            nil
        }
    }

    public var description: String {
        path ?? "the default device set"
    }

    /// `simctl` arguments that select this set. They go before the subcommand.
    var simctlArguments: [String] {
        path.map { ["--set", $0] } ?? []
    }

    /// `"default"`, or a path.
    public init(_ text: String) {
        self = text.lowercased() == "default" ? .default : .path(URL(
            fileURLWithPath: (text as NSString).expandingTildeInPath,
            isDirectory: true
        ))
    }
}

/// A device as `simctl list` reports it.
public struct SimulatorInfo: Sendable, Hashable, Decodable {

    enum CodingKeys: String, CodingKey {

        case udid
        case name
        case state
        case isAvailable
        case deviceTypeIdentifier
    }

    public var udid: String
    public var name: String
    public var state: String
    public var isAvailable: Bool
    public var deviceTypeIdentifier: String
    /// From the `devices` dictionary key, not the entry.
    public var runtimeIdentifier: String = ""

    public var isBooted: Bool {
        state == "Booted"
    }
}

public struct SimulatorRuntime: Sendable, Hashable, Decodable {

    public struct DeviceType: Sendable, Hashable, Decodable {

        public var identifier: String
        public var name: String
        public var productFamily: String?
    }

    public var identifier: String
    public var name: String
    public var version: String
    public var platform: String?
    public var isAvailable: Bool
    public var supportedDeviceTypes: [DeviceType]
}

/// Async wrappers over `xcrun simctl`, the supported interface for device
/// lifecycle.
public enum Simctl {

    private static let developerDirectoryCache = Locked<String?>(nil)

    /// Runs `simctl`. Calls that hang (a wedged CoreSimulator service) are
    /// stopped after `timeout` instead of blocking the test forever.
    public static func run(
        _ arguments: [String],
        in set: DeviceSet = .default,
        environment: [String: String] = [:],
        input: Data? = nil,
        timeout: Duration = .seconds(120),
        allowFailure: Bool = false
    ) async throws -> CommandResult {
        if let path = set.path {
            try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        }
        return try await Command.run(
            "/usr/bin/xcrun",
            ["simctl"] + set.simctlArguments + arguments,
            environment: environment,
            input: input,
            timeout: timeout,
            allowFailure: allowFailure
        )
    }

    /// `DEVELOPER_DIR` if set, else `xcode-select -p`.
    public static func developerDirectory() async throws -> String {
        if let cached = developerDirectoryCache.value {
            return cached
        }
        var directory = ProcessInfo.processInfo.environment["DEVELOPER_DIR"] ?? ""
        if directory.isEmpty {
            directory = try await Command.run("/usr/bin/xcode-select", ["-p"], timeout: .seconds(30)).output
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }
        developerDirectoryCache.value = directory
        return directory
    }

    public static func devices(in set: DeviceSet = .default) async throws -> [SimulatorInfo] {
        try await parseDevices(run(["list", "devices", "--json"], in: set).standardOutput)
    }

    /// Reads `simctl list devices --json`.
    static func parseDevices(_ data: Data) throws -> [SimulatorInfo] {
        struct Listing: Decodable {

            var devices: [String: [SimulatorInfo]]
        }
        return try JSONDecoder().decode(Listing.self, from: data).devices.flatMap { runtime, devices in
            devices.map { device in
                var device = device
                device.runtimeIdentifier = runtime
                return device
            }
        }
    }

    public static func runtimes() async throws -> [SimulatorRuntime] {
        struct Listing: Decodable {

            var runtimes: [SimulatorRuntime]
        }
        let data = try await run(["list", "runtimes", "--json"]).standardOutput
        return try JSONDecoder().decode(Listing.self, from: data).runtimes
    }

    /// For contexts without async (`atexit`).
    static func runSynchronously(_ arguments: [String], in set: DeviceSet) {
        _ = try? Command.runSynchronously("/usr/bin/xcrun", ["simctl"] + set.simctlArguments + arguments, timeout: .seconds(60))
    }
}
