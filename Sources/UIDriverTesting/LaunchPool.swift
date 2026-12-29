import Foundation
import UIDriver

/// When the `.uiTest` trait launches the app.
public enum LaunchPolicy: Sendable, Hashable {

    /// A fresh launch for every test case (the default): each starts from the
    /// app's first screen, and nothing a test does can leak into the next.
    case perTestCase
    /// One launch per device for a whole suite. A test case that passes
    /// leaves the app running, on its device, for the next test case of the
    /// same suite that launches the same app with the same options. Launching
    /// is then instant. Test cases still run in parallel, each with its own
    /// app on its own device, and device settings are still put back after
    /// each test case.
    ///
    /// The app is relaunched instead when the previous test failed, the app
    /// stopped, or the launch differs (other arguments, environment, locale).
    /// Tests that set permissions, or wait for a debugger, always launch fresh.
    /// A test starts wherever the previous one left the app, so tests under
    /// this policy should navigate to what they need (a deep link works well).
    case perSuite
}

/// Apps launched under ``LaunchPolicy/perSuite`` and idle between test cases,
/// for one suite. Lazy: nothing launches until a test case asks.
final class LaunchPool: Sendable {

    /// What makes two launches interchangeable: the device platform, the app
    /// build, and every launch option.
    struct Key: Hashable, Sendable {

        var platformID: String
        var artifact: AppArtifact
        var arguments: [String]
        var environment: [String: String]
        var locale: String?
        var waitsForIdle: Bool

        /// `nil` for a launch that waits for a debugger: it's never shared.
        init?(platformID: String, artifact: AppArtifact, options: LaunchOptions) {
            guard !options.waitForDebugger else {
                return nil
            }
            self.platformID = platformID
            self.artifact = artifact
            arguments = options.arguments
            environment = options.environment
            locale = options.locale
            waitsForIdle = options.waitsForIdle
        }
    }

    struct Entry: Sendable {

        var app: RunningApp
        var lease: DeviceLease
        var key: Key
    }

    @TaskLocal
    static var current: LaunchPool?

    let id = UUID()

    /// Ends this suite's idle apps and releases their devices.
    func drain() async {
        for entry in LaunchPoolRegistry.shared.remove(pool: id) {
            await LaunchPoolRegistry.discard(entry)
        }
    }
}

/// Idle pooled apps across every suite in the process, so a test case waiting
/// for a device can take one that another suite is holding idle instead of
/// waiting for that suite to finish.
final class LaunchPoolRegistry: Sendable {

    static let shared = LaunchPoolRegistry()

    private struct State {

        var idle: [(pool: UUID, entry: LaunchPool.Entry)] = []
    }

    private let state = Locked(State())

    /// An idle app from `pool` launched exactly as `key` asks.
    func checkOut(_ key: LaunchPool.Key, from pool: UUID) -> LaunchPool.Entry? {
        state.withLock { state in
            guard let index = state.idle.firstIndex(where: { $0.pool == pool && $0.entry.key == key }) else {
                return nil
            }
            return state.idle.remove(at: index).entry
        }
    }

    /// An idle device for `platformID` to launch on: preferably `pool`'s own
    /// (its app launched with other options), otherwise another suite's.
    /// The caller ends its app. The lease moves to the caller.
    func takeIdleDevice(for platformID: String, preferring pool: UUID?) -> LaunchPool.Entry? {
        state.withLock { state in
            let index = state.idle.firstIndex { $0.pool == pool && $0.entry.key.platformID == platformID }
                ?? state.idle.firstIndex { $0.entry.key.platformID == platformID }
            return index.map { state.idle.remove(at: $0).entry }
        }
    }

    /// Keeps `entry` for the next test case of `pool`, unless a test case is
    /// waiting for a device of its platform: then it returns `false`, and the
    /// caller ends the app and releases the device for the waiting test.
    func checkIn(_ entry: LaunchPool.Entry, to pool: UUID, platform: any DevicePlatform) async -> Bool {
        guard await !platform.hasWaitingLeases() else {
            return false
        }
        state.withLock { $0.idle.append((pool, entry)) }
        return true
    }

    func remove(pool: UUID) -> [LaunchPool.Entry] {
        state.withLock { state in
            let entries = state.idle.filter { $0.pool == pool }.map(\.entry)
            state.idle.removeAll { $0.pool == pool }
            return entries
        }
    }

    /// Leases a device for `target`. When the platform has no capacity left,
    /// a device idle in a pool (`pool`'s own first) is taken over, its app
    /// ended, rather than waiting for its suite to finish. While the lease
    /// waits, devices left idle in pools are released to it.
    func lease(_ target: DeviceTarget, owner: String, preferring pool: UUID?) async throws -> DeviceLease {
        let platform = target.platform
        if await platform.isAtCapacity(), let entry = takeIdleDevice(for: target.id, preferring: pool) {
            try? await entry.app.terminate()
            return entry.lease
        }
        return try await withThrowingTaskGroup(of: DeviceLease?.self) { group in
            group.addTask {
                try await platform.lease(owner: owner)
            }
            group.addTask { [self] in
                // Idle devices from before this lease started waiting. Ends
                // quietly when cancelled: throwing here could drop a lease
                // granted at that moment.
                while (try? await Task.sleep(for: .milliseconds(250))) != nil {
                    if await platform.hasWaitingLeases(), let entry = takeIdleDevice(for: target.id, preferring: pool) {
                        await Self.discard(entry)
                    }
                }
                return nil
            }
            defer { group.cancelAll() }
            while let result = try await group.next() {
                if let lease = result {
                    return lease
                }
            }
            throw CancellationError()
        }
    }

    static func discard(_ entry: LaunchPool.Entry) async {
        try? await entry.app.terminate()
        await entry.lease.release()
    }
}
