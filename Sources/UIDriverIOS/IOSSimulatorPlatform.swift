import BridgeCore
import Foundation
import UIDriver

public extension DeviceTarget {

    /// iOS simulators, configured from the environment (`UIDRIVER_IOS_*`).
    static var iOS: DeviceTarget {
        DeviceTarget(IOSSimulatorPlatform.shared)
    }
}

public extension AppArtifact {

    /// An iOS simulator build. `bundleIdentifier` defaults to the one in the
    /// app's Info.plist.
    static func iOS(app: URL, bundleIdentifier: String? = nil) -> AppArtifact {
        let identifier = bundleIdentifier
            ?? NSDictionary(contentsOf: app.appendingPathComponent("Info.plist"))?["CFBundleIdentifier"] as? String
        return AppArtifact(platformID: "ios", identifier: identifier ?? "", location: app)
    }
}

/// The iOS Simulator backend.
///
/// By default it manages its own simulators, `UIDriver-iOS-<n>`, of one device
/// type and runtime, in a private device set (out of Xcode's list, and out of
/// reach of Xcode's Device Hub). `UIDRIVER_IOS_DEVICES` uses existing
/// simulators instead.
public final class IOSSimulatorPlatform: DevicePlatform {

    public static let shared = IOSSimulatorPlatform(settings: .fromEnvironment())

    public let id = "ios"
    public let displayName = "iOS Simulator"
    public let settings: IOSSimulatorSettings
    private let pool: ResourcePool<IOSSimulatorProvider>

    public init(settings: IOSSimulatorSettings) {
        self.settings = settings
        pool = ResourcePool(
            provider: IOSSimulatorProvider(settings: settings),
            configuration: settings.pool.poolConfiguration(namespace: "ios-\(settings.namePrefix)", extraWarnings: settings.warnings)
        )
    }

    public func isAtCapacity() async -> Bool {
        await pool.isAtCapacity
    }

    public func hasWaitingLeases() async -> Bool {
        await pool.hasWaitingLeases
    }

    public func lease(owner: String) async throws -> DeviceLease {
        let lease = try await pool.lease(owner: owner)
        return DeviceLease(device: lease.resource) { await lease.release() }
    }

    public func summary() async throws -> String {
        try await pool.summary()
    }

    /// The simulators this platform leases from.
    public func devices() async throws -> [SimulatorInfo] {
        try await pool.provider.devices()
    }

    /// Shuts down or deletes managed simulators nobody is leasing, and returns their names.
    public func cleanUpIdleDevices(_ policy: CleanupPolicy) async throws -> [String] {
        try await pool.provider.cleanUpIdle(policy)
    }
}

/// `UIDRIVER_IOS_*` settings, over the shared `UIDRIVER_*` ones.
public struct IOSSimulatorSettings: Sendable {

    /// `POOL_SIZE`, `MAX_DEVICES`, `DEVICES`, `CLEANUP`, `LOCK_DIR`, `LEASE_LOG`.
    public var pool: DevicePoolSettings
    /// `UIDRIVER_IOS_DEVICE_TYPE`: a name ("iPhone 18 Pro") or identifier. `nil`: the newest iPhone Pro.
    public var deviceType: String?
    /// `UIDRIVER_IOS_RUNTIME`: a name ("iOS 27.0"), version, or identifier. `nil`: the newest with the device type.
    public var runtime: String?
    /// `UIDRIVER_IOS_DEVICE_SET`: a path or `default`. Defaults to a private set
    /// for managed simulators and the default set for explicit ones.
    public var deviceSet: DeviceSet
    /// `UIDRIVER_IOS_DEVICE_PREFIX`: managed simulators are `<prefix>-<n>`.
    public var namePrefix: String
    var warnings: [String] = []

    public static func fromEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Self {
        let pool = DevicePoolSettings(scope: "IOS", environment: environment)
        let settings = EnvironmentSettings(prefix: "UIDRIVER", scope: "IOS", environment: environment)
        var result = Self(
            pool: pool,
            deviceType: settings.string("DEVICE_TYPE"),
            runtime: settings.string("RUNTIME"),
            deviceSet: settings.string("DEVICE_SET").map(DeviceSet.init) ?? (pool.usesExplicitDevices ? .default : .uiDriver),
            namePrefix: settings.string("DEVICE_PREFIX") ?? "UIDriver-iOS"
        )
        if pool.usesExplicitDevices, result.deviceType != nil || result.runtime != nil {
            result.warnings.append("UIDRIVER_IOS_DEVICES is set, so the iOS device type and runtime settings don't apply.")
        }
        return result
    }
}

final class IOSSimulatorProvider: ResourceProvider {

    struct Template: Sendable {

        var deviceType: SimulatorRuntime.DeviceType
        var runtime: SimulatorRuntime
    }

    let settings: IOSSimulatorSettings
    private let listing = Locked<(devices: [SimulatorInfo], fetched: ContinuousClock.Instant?)>(([], nil))
    private let template = Locked<Template?>(nil)
    /// One device object per UDID, so connections are reused across leases.
    private let simulators = Locked<[String: IOSSimulatorDevice]>([:])
    /// Simulators this process has seen finish booting.
    private let confirmedBooted = Locked<Set<String>>([])

    var exhaustedDescription: String {
        settings.pool.usesExplicitDevices
            ? "All of UIDRIVER_IOS_DEVICES are leased by other runners."
            : "All \(settings.pool.deviceLimit) iOS pool simulators (UIDRIVER_IOS_MAX_DEVICES) are leased by other runners."
    }

    init(settings: IOSSimulatorSettings) {
        self.settings = settings
    }

    // MARK: ResourceProvider

    func candidates(maxAge: Duration) async throws -> [ResourceCandidate] {
        try await leasable(maxAge: maxAge).map { ResourceCandidate(id: $0.udid, name: $0.name, isWarm: $0.isBooted) }
    }

    func create(owner: String) async throws -> ResourceCandidate? {
        guard !settings.pool.usesExplicitDevices else {
            return nil
        }
        let template = try await resolveTemplate()
        try await deleteUnavailable()
        let all = try await list(maxAge: .zero)
        guard filter(all, template).count < settings.pool.deviceLimit else {
            return nil
        }
        let used = Set(all.compactMap { number(in: $0.name) })
        let name = "\(settings.namePrefix)-\((1...).first { !used.contains($0) }!)"
        let udid = try await Simctl.run(
            ["create", name, template.deviceType.identifier, template.runtime.identifier],
            in: settings.deviceSet
        )
        .output
        .trimmingCharacters(in: .whitespacesAndNewlines)
        var created = SimulatorInfo(
            udid: udid,
            name: name,
            state: "Shutdown",
            isAvailable: true,
            deviceTypeIdentifier: template.deviceType.identifier
        )
        created.runtimeIdentifier = template.runtime.identifier
        listing.withLock { $0.devices.append(created) }
        return ResourceCandidate(id: udid, name: name, isWarm: false)
    }

    /// Boots the simulator unless this process already saw it booted and it
    /// still is. The state is read in-process, after the lock is held, so no
    /// other runner can change it in between.
    func prepare(_ candidate: ResourceCandidate) async throws -> IOSSimulatorDevice {
        let device = simulators.withLock { simulators in
            if let device = simulators[candidate.id] {
                return device
            }
            let device = IOSSimulatorDevice(udid: candidate.id, name: candidate.name, in: settings.deviceSet)
            simulators[candidate.id] = device
            return device
        }
        if confirmedBooted.value.contains(candidate.id), try await device.state() == "Booted" {
            return device
        }
        do {
            try await device.boot()
        } catch {
            listing.withLock { $0.fetched = nil }
            throw error
        }
        confirmedBooted.withLock { _ = $0.insert(candidate.id) }
        return device
    }

    func cleanUp(_ candidate: ResourceCandidate, policy: CleanupPolicy) -> String? {
        switch policy {
        case .keep:
            return nil
        case .shutdown:
            Simctl.runSynchronously(["shutdown", candidate.id], in: settings.deviceSet)
            return "shut down \(candidate.name)"
        case .delete:
            Simctl.runSynchronously(["shutdown", candidate.id], in: settings.deviceSet)
            guard !settings.pool.usesExplicitDevices else {
                return "shut down \(candidate.name)"
            }
            Simctl.runSynchronously(["delete", candidate.id], in: settings.deviceSet)
            return "deleted \(candidate.name)"
        }
    }

    func summary(capacity: Int) async throws -> String {
        let count = capacity == 1 ? "1 simulator at a time" : "up to \(capacity) simulators at a time"
        if settings.pool.usesExplicitDevices {
            let names = try await leasable(maxAge: .zero).map { "\($0.name) (\($0.udid.prefix(8)))" }.joined(separator: ", ")
            return "iOS: \(count) from UIDRIVER_IOS_DEVICES: \(names). At exit: \(settings.pool.cleanupDescription)."
        }
        let template = try await resolveTemplate()
        let set = settings.deviceSet == .uiDriver ? "UIDriver's own device set" : "\(settings.deviceSet)"
        return "iOS: \(count): \(template.deviceType.name), \(template.runtime.name), named \(settings.namePrefix)-<n> "
            + "(at most \(settings.pool.deviceLimit) across runners, in \(set)). At exit: \(settings.pool.cleanupDescription)."
    }

    // MARK: Devices

    func devices() async throws -> [SimulatorInfo] {
        settings.pool.usesExplicitDevices
            ? try await leasable(maxAge: .zero)
            : try await list(maxAge: .zero).filter { number(in: $0.name) != nil }
    }

    func cleanUpIdle(_ policy: CleanupPolicy) async throws -> [String] {
        var done: [String] = []
        for device in try await devices() where policy == .delete || device.isBooted {
            guard let lock = try FileLock.tryAcquire(device.udid, in: settings.pool.lockDirectory, owner: "cleanup") else {
                continue
            }
            defer { lock.release() }
            if let outcome = cleanUp(ResourceCandidate(id: device.udid, name: device.name, isWarm: device.isBooted), policy: policy) {
                done.append(outcome)
            }
        }
        listing.withLock { $0.fetched = nil }
        return done
    }

    /// Managed simulators whose runtime is gone (Xcode was updated) can never
    /// boot again. Called with the creation lock held, so their names free up.
    func deleteUnavailable() async throws {
        let stale = try await list(maxAge: .zero).filter { !$0.isAvailable && number(in: $0.name) != nil }
        guard !stale.isEmpty else {
            return
        }
        for device in stale {
            _ = try? await Simctl.run(["delete", device.udid], in: settings.deviceSet, allowFailure: true)
        }
        Notices.post("Deleted \(stale.map(\.name).joined(separator: ", ")): their iOS runtime is no longer installed.")
        listing.withLock { $0.fetched = nil }
    }

    /// The device type and runtime new managed simulators use: the settings'
    /// choice, or the newest iPhone Pro on the newest iOS runtime that has one.
    static func template(from runtimes: [SimulatorRuntime], settings: IOSSimulatorSettings) throws -> Template {
        let runtimes = runtimes
            .filter { $0.isAvailable && $0.platform == "iOS" }
            .sorted { $0.version.compare($1.version, options: .numeric) == .orderedDescending }
        func supports(_ runtime: SimulatorRuntime, _ wanted: String) -> SimulatorRuntime.DeviceType? {
            runtime.supportedDeviceTypes.first { $0.identifier == wanted || $0.name.caseInsensitiveCompare(wanted) == .orderedSame }
        }
        let runtime: SimulatorRuntime?
        if let wanted = settings.runtime {
            runtime = runtimes.first {
                $0.identifier == wanted || $0.name.caseInsensitiveCompare(wanted) == .orderedSame || $0.version == wanted
                    || $0.identifier.hasSuffix("iOS-" + wanted.replacingOccurrences(of: ".", with: "-"))
            }
            guard runtime != nil else {
                throw UIDriverError(
                    .deviceUnavailable,
                    "UIDRIVER_IOS_RUNTIME=\(wanted) doesn't match an available iOS runtime. Available: \(runtimes.map(\.name).joined(separator: ", "))."
                )
            }
        } else if let wanted = settings.deviceType {
            runtime = runtimes.first { supports($0, wanted) != nil }
        } else {
            // Some runtimes exist for a single special device, so prefer the newest
            // one that runs an ordinary iPhone Pro.
            runtime = runtimes
                .first { $0.supportedDeviceTypes.contains { $0.productFamily == "iPhone" && $0.name.hasSuffix(" Pro") } } ?? runtimes.first
        }
        let deviceType = settings.deviceType.flatMap { wanted in runtime.flatMap { supports($0, wanted) } }
            ?? (settings.deviceType == nil ? runtime.flatMap { Self.newestPhone(in: $0.supportedDeviceTypes) } : nil)
        guard let runtime, let deviceType else {
            let types = (runtime.map { [$0] } ?? runtimes)
                .flatMap(\.supportedDeviceTypes)
                .filter { $0.productFamily == "iPhone" || $0.productFamily == "iPad" }
                .map(\.name)
            let unique = NSOrderedSet(array: types).array.compactMap { $0 as? String }
            throw UIDriverError(
                .deviceUnavailable,
                "No iOS device type matches UIDRIVER_IOS_DEVICE_TYPE=\(settings.deviceType ?? "(newest iPhone)"). Available: \(unique.joined(separator: ", "))."
            )
        }
        return Template(deviceType: deviceType, runtime: runtime)
    }

    func resolveTemplate() async throws -> Template {
        if let template = template.value {
            return template
        }
        let resolved = try await Self.template(from: Simctl.runtimes(), settings: settings)
        template.value = resolved
        return resolved
    }

    private func leasable(maxAge: Duration) async throws -> [SimulatorInfo] {
        let all = try await list(maxAge: maxAge)
        if settings.pool.usesExplicitDevices {
            return try resolveExplicit(all.filter(\.isAvailable))
        }
        return try await filter(all, resolveTemplate())
    }

    private func list(maxAge: Duration) async throws -> [SimulatorInfo] {
        let cached = listing.value
        if let fetched = cached.fetched, ContinuousClock.now - fetched < maxAge {
            return cached.devices
        }
        let devices = try await Simctl.devices(in: settings.deviceSet)
        listing.value = (devices, ContinuousClock.now)
        return devices
    }

    private func filter(_ devices: [SimulatorInfo], _ template: Template) -> [SimulatorInfo] {
        devices
            .filter {
                $0.isAvailable && number(in: $0.name) != nil
                    && $0.deviceTypeIdentifier == template.deviceType.identifier && $0.runtimeIdentifier == template.runtime.identifier
            }
            .sorted { number(in: $0.name)! < number(in: $1.name)! }
    }

    private func number(in name: String) -> Int? {
        let prefix = settings.namePrefix + "-"
        return name.hasPrefix(prefix) ? Int(name.dropFirst(prefix.count)) : nil
    }

    private func resolveExplicit(_ available: [SimulatorInfo]) throws -> [SimulatorInfo] {
        try settings.pool.devices.map { wanted in
            if let device = available.first(where: { $0.udid.caseInsensitiveCompare(wanted) == .orderedSame }) {
                return device
            }
            let named = available.filter { $0.name == wanted }
            guard named.count == 1 else {
                let problem = named.isEmpty ? "isn't an available simulator in \(settings.deviceSet)" : "matches \(named.count) simulators. Use a UDID"
                throw UIDriverError(.deviceUnavailable, "UIDRIVER_IOS_DEVICES lists \"\(wanted)\", which \(problem).")
            }
            return named[0]
        }
    }

    private static func newestPhone(in types: [SimulatorRuntime.DeviceType]) -> SimulatorRuntime.DeviceType? {
        let phones = types.filter { $0.productFamily == "iPhone" }
        let byName: (SimulatorRuntime.DeviceType, SimulatorRuntime.DeviceType)
            -> Bool = { $0.name.compare($1.name, options: .numeric) == .orderedAscending }
        return phones.filter { $0.name.hasSuffix(" Pro") }.max(by: byName) ?? phones.max(by: byName)
    }
}
