import BridgeCore
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

public struct UIDriverError: CallSiteError, LocalizedError, Sendable {

    public enum Kind: Sendable, Equatable {

        case elementNotFound
        /// The element is there, but an action couldn't reach it in time: it
        /// was disabled, moving, off screen, or covered by something.
        case elementNotActionable
        case conditionTimedOut
        case launchFailed
        case appNotReady
        /// The app's process ended while a test was using it: it crashed, or
        /// something ended it.
        case appExited
        case unsupported
        case inputFailed
        case deviceUnavailable
        /// The app stopped in a debugger while answering a request.
        case appPausedInDebugger
    }

    public var kind: Kind
    public var message: String
    /// The test's call that failed, for element actions and waits.
    public var callSite: CallSite?

    public var description: String {
        message
    }

    public var errorDescription: String? {
        message
    }

    public init(_ kind: Kind, _ message: String, callSite: CallSite? = nil) {
        self.kind = kind
        self.message = message
        self.callSite = callSite
    }
}

/// A platform a test runs on.
///
/// `@Test(arguments: DeviceTarget.enabled([.iOS, .android]))` runs a test
/// once per platform, and the test calls `launch(on:)` with its argument.
/// Backends add the static members (`.iOS`, `.android`).
public struct DeviceTarget: Sendable, Hashable, CustomStringConvertible {

    public let platform: any DevicePlatform

    public var id: String {
        platform.id
    }

    public var description: String {
        platform.displayName
    }

    public init(_ platform: any DevicePlatform) {
        self.platform = platform
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.id == rhs.id
    }

    /// The targets this run covers: those `UIDRIVER_TARGETS` lists (by ID,
    /// comma-separated), or all of `available` if it isn't set.
    public static func enabled(
        _ available: [DeviceTarget],
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) -> [DeviceTarget] {
        guard let wanted = EnvironmentSettings(prefix: "UIDRIVER", environment: environment).list("TARGETS") else {
            return available
        }
        let unknown = wanted.filter { id in !available.contains { $0.id == id.lowercased() } }
        if !unknown.isEmpty {
            Notices
                .post(
                    "UIDRIVER_TARGETS names \(unknown.joined(separator: ", ")), which this suite doesn't run on. It runs on: \(available.map(\.id).joined(separator: ", "))."
                )
        }
        return available.filter { wanted.map { $0.lowercased() }.contains($0.id) }
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(id)
    }
}

/// The pool settings every backend shares. Each is read for the backend's
/// scope first (`UIDRIVER_IOS_POOL_SIZE`), then shared (`UIDRIVER_POOL_SIZE`),
/// each also with a `TEST_RUNNER_` prefix.
public struct DevicePoolSettings: Sendable {

    public static var defaultLockDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("UIDriver/locks", isDirectory: true)
    }

    /// `POOL_SIZE`: devices this process uses at once. Defaults to 2, or 1 when
    /// debugging (`DEBUG_APP`).
    public var capacity: Int
    /// `MAX_DEVICES`: most managed devices across runners. `nil`: `max(capacity, 4)`.
    public var maxDevices: Int?
    /// `DEVICES`: use exactly these existing devices instead of managed ones.
    public var devices: [String]
    /// `CLEANUP`: `keep`, `shutdown`, or `delete`.
    public var cleanup: CleanupPolicy
    /// `LOCK_DIR`: processes that share it share devices.
    public var lockDirectory: URL
    /// `LEASE_LOG`: append a line per lease.
    public var leaseLog: URL?
    public var settings: EnvironmentSettings

    public var usesExplicitDevices: Bool {
        !devices.isEmpty
    }

    /// The managed-device cap.
    public var deviceLimit: Int {
        max(capacity, maxDevices ?? 4)
    }

    /// Capacity, capped at the number of explicit devices.
    public var effectiveCapacity: Int {
        usesExplicitDevices ? min(capacity, devices.count) : capacity
    }

    public var warnings: [String] {
        settings.warnings
    }

    /// "At exit: …", for summaries.
    public var cleanupDescription: String {
        switch cleanup {
        case .keep: "keep them running"
        case .shutdown: "shut them down"
        case .delete: usesExplicitDevices ? "shut them down" : "delete them"
        }
    }

    public init(scope: String, environment: [String: String] = ProcessInfo.processInfo.environment, defaultCapacity: Int = 2) {
        var settings = EnvironmentSettings(prefix: "UIDRIVER", scope: scope, environment: environment)
        capacity = settings.positiveInt("POOL_SIZE") ?? (settings.flag("DEBUG_APP") ? 1 : defaultCapacity)
        maxDevices = settings.positiveInt("MAX_DEVICES")
        devices = settings.list("DEVICES") ?? []
        cleanup = settings.choice("CLEANUP", as: CleanupPolicy.self) ?? .keep
        lockDirectory = settings.string("LOCK_DIR").map { URL(fileURLWithPath: $0, isDirectory: true) } ?? Self.defaultLockDirectory
        leaseLog = settings.string("LEASE_LOG").map { URL(fileURLWithPath: $0) }
        self.settings = settings
    }

    public func poolConfiguration<Provider>(namespace: String, extraWarnings: [String] = []) -> ResourcePool<Provider>.Configuration {
        .init(
            capacity: effectiveCapacity,
            lockDirectory: lockDirectory,
            namespace: namespace,
            cleanup: cleanup,
            leaseLog: leaseLog,
            warnings: warnings + extraWarnings
        )
    }
}

/// Debugging settings: `UIDRIVER_DEBUG_APP=1` launches apps waiting for a
/// debugger on every platform, `UIDRIVER_IOS_DEBUG_APP=1` on one.
public enum DebugSettings {

    public static func waitsForDebugger(platformID: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        EnvironmentSettings(prefix: "UIDRIVER", scope: platformID.uppercased(), environment: environment).flag("DEBUG_APP")
    }

    /// `DEBUG_ATTACH_TIMEOUT` seconds. Defaults to 10 minutes.
    public static func attachTimeout(platformID: String, environment: [String: String] = ProcessInfo.processInfo.environment) -> Duration {
        var settings = EnvironmentSettings(prefix: "UIDRIVER", scope: platformID.uppercased(), environment: environment)
        let timeout = settings.seconds("DEBUG_ATTACH_TIMEOUT") ?? .seconds(600)
        settings.warnings.forEach { Notices.post($0) }
        return timeout
    }
}

/// Apps waiting for a debugger, published as files so tools can find them.
///
/// While an app waits, `<directory>/<platform>-<pid>.json` holds its platform,
/// app, device, pid, and attach command. A script or IDE integration watches
/// the directory and attaches. (Test output can't be relied on for this:
/// `swift test` buffers it until the run ends.) The directory is
/// `UIDRIVER_DEBUG_SESSIONS_DIR`, or `~/Library/Caches/UIDriver/debug-sessions`.
public enum DebugSessions {

    public struct Session: Sendable, Codable, Hashable {

        public var platform: String
        public var app: String
        public var device: String
        public var pid: Int32?
        public var command: [String]
        public var instructions: String
        /// The test process waiting on it. Files whose owner has exited (a run
        /// that was killed) are stale, and ``waiting()`` removes them.
        public var ownerProcessIdentifier: Int32?

        /// Whether the test process that published this is still running.
        public var ownerIsRunning: Bool {
            guard let owner = ownerProcessIdentifier else {
                return true
            }
            return kill(owner, 0) == 0 || errno == EPERM
        }
    }

    public static var directory: URL {
        EnvironmentSettings(prefix: "UIDRIVER").string("DEBUG_SESSIONS_DIR").map { URL(fileURLWithPath: $0, isDirectory: true) }
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent(
                "UIDriver/debug-sessions",
                isDirectory: true
            )
    }

    /// The sessions waiting right now. Files a killed run left behind are
    /// deleted along the way.
    public static func waiting() -> [Session] {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []
        return files.compactMap { file in
            guard let session = try? JSONDecoder().decode(Session.self, from: Data(contentsOf: file)) else {
                return nil
            }
            guard session.ownerIsRunning else {
                try? FileManager.default.removeItem(at: file)
                return nil
            }
            return session
        }
    }

    static func publish(_ session: Session) -> URL {
        let file = directory.appendingPathComponent("\(session.platform)-\(session.pid.map(String.init) ?? UUID().uuidString).json")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(session).write(to: file, options: .atomic)
        return file
    }

    static func withdraw(_ file: URL) {
        try? FileManager.default.removeItem(at: file)
    }
}
