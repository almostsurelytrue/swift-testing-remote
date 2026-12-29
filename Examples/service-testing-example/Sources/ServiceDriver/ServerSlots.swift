import BridgeCore
import Foundation

/// Where one server runs: a TCP port and a directory, both exclusively this
/// lease's.
public struct ServerSlot: Sendable {

    public var port: UInt16
    public var directory: URL

    /// The server's own files. Empty at the start of each lease, and kept
    /// across restarts within it.
    public var dataDirectory: URL {
        directory.appendingPathComponent("data", isDirectory: true)
    }

    /// One output log per launch.
    public var logDirectory: URL {
        directory.appendingPathComponent("logs", isDirectory: true)
    }
}

/// Leases ports from a fixed range. Ports are a machine-wide resource, so
/// leases are exclusive across every test process on this machine, the same way
/// simulators and emulators are.
public struct ServerSlotProvider: ResourceProvider {

    public let ports: [UInt16]
    public let root: URL

    public var exhaustedDescription: String {
        "Every server port is leased by another test run or in use."
    }

    public init(ports: [UInt16], root: URL) {
        self.ports = ports
        self.root = root
    }

    /// Ports in the range that nothing is listening on. A server left behind by
    /// a killed run, or another program, takes its port out of the pool.
    ///
    /// It checks by connecting, not binding: other leases call this while their
    /// servers start, and a probe bound to a port would make such a server
    /// fail with "Address already in use".
    public func candidates(maxAge: Duration) async throws -> [ResourceCandidate] {
        ports.filter { port in
            guard let connection = Sockets.connect(toPort: port) else {
                return true
            }
            Sockets.close(connection)
            return false
        }
        .map { ResourceCandidate(id: "port-\($0)", name: "port \($0)", isWarm: false) }
    }

    public func create(owner: String) async throws -> ResourceCandidate? {
        nil
    }

    public func prepare(_ candidate: ResourceCandidate) async throws -> ServerSlot {
        guard let port = UInt16(candidate.id.dropFirst("port-".count)) else {
            throw ServiceError(.launchFailed, "\(candidate.id) isn't a port")
        }
        let slot = ServerSlot(port: port, directory: root.appendingPathComponent("\(port)", isDirectory: true))
        try? FileManager.default.removeItem(at: slot.directory)
        try FileManager.default.createDirectory(at: slot.dataDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: slot.logDirectory, withIntermediateDirectories: true)
        return slot
    }

    /// Servers stop with their test case, so there's nothing left at exit.
    public func cleanUp(_ candidate: ResourceCandidate, policy: CleanupPolicy) -> String? {
        nil
    }

    public func summary(capacity: Int) async throws -> String {
        "Servers run on ports \(ports.first!)–\(ports.last!), \(capacity) at a time (files in \(root.path))."
    }
}

/// Settings from the environment: `SERVICEDRIVER_X`, or
/// `TEST_RUNNER_SERVICEDRIVER_X` under xcodebuild and fastlane.
///
/// - `PORT_BASE` (7400) and `POOL_SIZE` (4): the ports servers run on.
/// - `TIMEOUT`: seconds a request may take (5). Time a server spends
///   paused in a debugger doesn't count.
/// - `DEBUG_SERVER`: launch servers suspended, waiting for a debugger.
/// - `ATTACH_TIMEOUT`: seconds to wait for that debugger (300).
/// - `DEBUG_SESSIONS_DIR`: where waiting servers are published for tools.
public enum ServiceSettings {

    public static var requestTimeout: Duration {
        var settings = environment
        return settings.seconds("TIMEOUT") ?? .seconds(5)
    }

    public static var waitsForDebugger: Bool {
        environment.flag("DEBUG_SERVER")
    }

    public static var attachTimeout: Duration {
        var settings = environment
        return settings.seconds("ATTACH_TIMEOUT") ?? .seconds(300)
    }

    public static var debugSessionsDirectory: URL {
        environment.string("DEBUG_SESSIONS_DIR").map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? cacheDirectory.appendingPathComponent("debug-sessions", isDirectory: true)
    }

    static var environment: EnvironmentSettings {
        EnvironmentSettings(prefix: "SERVICEDRIVER")
    }

    static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("ServiceDriver", isDirectory: true)
    }
}

public enum ServerPool {

    /// The pool every server in this process is launched from.
    public static let shared: ResourcePool<ServerSlotProvider> = {
        var settings = ServiceSettings.environment
        let size = min(settings.positiveInt("POOL_SIZE") ?? 4, 64)
        var base = settings.positiveInt("PORT_BASE") ?? 7400
        var warnings = settings.warnings
        if base + size > Int(UInt16.max) {
            warnings.append("\(settings.name("PORT_BASE"))=\(base) leaves no room for \(size) ports. Using 7400.")
            base = 7400
        }
        let root = ServiceSettings.cacheDirectory
        return ResourcePool(
            provider: ServerSlotProvider(ports: (base ..< base + size).map { UInt16($0) }, root: root.appendingPathComponent("servers")),
            configuration: .init(
                capacity: size,
                lockDirectory: root.appendingPathComponent("locks"),
                namespace: "server-ports",
                warnings: warnings,
                noticeSource: "ServiceDriver"
            )
        )
    }()
}
