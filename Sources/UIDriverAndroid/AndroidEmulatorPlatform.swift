import BridgeCore
import Foundation
import UIDriver

public extension DeviceTarget {

    /// Android emulators, configured from the environment (`UIDRIVER_ANDROID_*`).
    static var android: DeviceTarget {
        DeviceTarget(AndroidEmulatorPlatform.shared)
    }
}

public extension AppArtifact {

    /// An Android build: the APK, its package name, and the activity to start
    /// (`.MainActivity` or a fully qualified name).
    static func android(apk: URL, package: String, activity: String) -> AppArtifact {
        AppArtifact(platformID: "android", identifier: package, location: apk, entryPoint: activity)
    }
}

/// The Android Emulator backend.
///
/// By default it manages its own emulators: AVDs named `UIDriver-Android-<n>`,
/// in a private AVD home (out of Android Studio's list), each on a fixed
/// console port from 5600, started headless. `UIDRIVER_ANDROID_DEVICES` uses
/// devices adb already sees instead (by serial).
public final class AndroidEmulatorPlatform: DevicePlatform {

    public static let shared = AndroidEmulatorPlatform(settings: .fromEnvironment())

    public let id = "android"
    public let displayName = "Android Emulator"
    public let settings: AndroidEmulatorSettings
    private let pool: ResourcePool<AndroidEmulatorProvider>

    public init(settings: AndroidEmulatorSettings) {
        self.settings = settings
        pool = ResourcePool(
            provider: AndroidEmulatorProvider(settings: settings),
            configuration: settings.pool.poolConfiguration(namespace: "android-\(settings.namePrefix)", extraWarnings: settings.warnings)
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

    /// The emulators this platform leases from, and whether each is running.
    public func devices() async throws -> [(name: String, serial: String, running: Bool)] {
        try await pool.provider.devices()
    }

    /// Stops or deletes managed emulators nobody is leasing, and returns what it did.
    public func cleanUpIdleDevices(_ policy: CleanupPolicy) async throws -> [String] {
        try await pool.provider.cleanUpIdle(policy)
    }
}

/// `UIDRIVER_ANDROID_*` settings, over the shared `UIDRIVER_*` ones.
public struct AndroidEmulatorSettings: Sendable {

    /// `POOL_SIZE`, `MAX_DEVICES`, `DEVICES` (adb serials), `CLEANUP`, `LOCK_DIR`, `LEASE_LOG`.
    public var pool: DevicePoolSettings
    /// `UIDRIVER_ANDROID_SYSTEM_IMAGE`, like `system-images;android-36;google_apis;arm64-v8a`.
    /// `nil`: the newest installed for phones on this machine's processor.
    public var systemImage: String?
    /// `UIDRIVER_ANDROID_DEVICE_PROFILE`: an `avdmanager` device ID. Defaults to `medium_phone`.
    public var deviceProfile: String
    /// `UIDRIVER_ANDROID_AVD_HOME`. Defaults to `~/Library/Developer/UIDriver/Android/avd`
    /// (on Linux, `~/.local/share/UIDriver/Android/avd`).
    public var avdHome: URL
    /// `UIDRIVER_ANDROID_DEVICE_PREFIX`: managed AVDs are `<prefix>-<n>`.
    public var namePrefix: String
    /// `UIDRIVER_ANDROID_BASE_PORT`: emulator `<n>` uses console port `base + 2(n-1)`.
    public var basePort: Int
    /// `UIDRIVER_ANDROID_SHOW_WINDOW=1` shows emulator windows.
    public var showsWindow: Bool
    /// `UIDRIVER_ANDROID_AGENT=0` reads the screen and sends input with
    /// `uiautomator dump` and `input` instead of UIDriver's on-device agent.
    public var usesAgent: Bool
    /// `UIDRIVER_ANDROID_IDLE_WINDOW`, in seconds: how long the UI must go
    /// without accessibility events before an agent snapshot describes it.
    /// Defaults to 0.15.
    public var idleWindow: Duration
    /// `UIDRIVER_ANDROID_DEBUG_PROXY=1` launches every debuggable app behind a
    /// JDWP proxy (and prints its port), so a debugger attached mid-test through
    /// it holds waits. Normally only apps launched waiting for a debugger are.
    public var debugProxyForEveryLaunch: Bool = false
    var warnings: [String] = []

    public static func fromEnvironment(_ environment: [String: String] = ProcessInfo.processInfo.environment) -> Self {
        var settings = EnvironmentSettings(prefix: "UIDRIVER", scope: "ANDROID", environment: environment)
        let pool = DevicePoolSettings(scope: "ANDROID", environment: environment)
        #if os(macOS)
        let support = "Library/Developer"
        #else
        let support = ".local/share"
        #endif
        let home = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("\(support)/UIDriver/Android/avd", isDirectory: true)
        var result = Self(
            pool: pool,
            systemImage: settings.string("SYSTEM_IMAGE"),
            deviceProfile: settings.string("DEVICE_PROFILE") ?? "medium_phone",
            avdHome: settings.string("AVD_HOME")
                .map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath, isDirectory: true) } ?? home,
            namePrefix: settings.string("DEVICE_PREFIX") ?? "UIDriver-Android",
            basePort: settings.positiveInt("BASE_PORT") ?? 5600,
            showsWindow: settings.flag("SHOW_WINDOW"),
            usesAgent: !["0", "false", "no", "off"].contains(settings.string("AGENT")?.lowercased() ?? ""),
            idleWindow: settings.seconds("IDLE_WINDOW") ?? .milliseconds(150)
        )
        result.debugProxyForEveryLaunch = settings.flag("DEBUG_PROXY")
        result.warnings = settings.warnings
        if pool.usesExplicitDevices, result.systemImage != nil {
            result.warnings.append("UIDRIVER_ANDROID_DEVICES is set, so UIDRIVER_ANDROID_SYSTEM_IMAGE doesn't apply.")
        }
        return result
    }
}

final class AndroidEmulatorProvider: ResourceProvider {

    struct AVD: Equatable {

        var name: String
        var number: Int
        var image: String
    }

    let settings: AndroidEmulatorSettings
    private let sdk = Locked<AndroidSDK?>(nil)
    private let devicesByID = Locked<[String: AndroidDevice]>([:])
    private let configured = Locked<Set<String>>([])

    var exhaustedDescription: String {
        settings.pool.usesExplicitDevices
            ? "All of UIDRIVER_ANDROID_DEVICES are leased by other runners."
            : "All \(settings.pool.deviceLimit) Android pool emulators (UIDRIVER_ANDROID_MAX_DEVICES) are leased by other runners."
    }

    private var screenDescription: String {
        settings.usesAgent ? "screen and input through UIDriver's agent" : "screen and input through uiautomator and input (UIDRIVER_ANDROID_AGENT=0)"
    }

    init(settings: AndroidEmulatorSettings) {
        self.settings = settings
    }

    func androidSDK() throws -> AndroidSDK {
        if let sdk = sdk.value {
            return sdk
        }
        let located = try AndroidSDK.locate()
        sdk.value = located
        return located
    }

    // MARK: ResourceProvider

    func candidates(maxAge: Duration) async throws -> [ResourceCandidate] {
        let running = try await runningSerials()
        if settings.pool.usesExplicitDevices {
            return settings.pool.devices.map { ResourceCandidate(id: "android-\($0)", name: $0, isWarm: running.contains($0)) }
        }
        let image = try systemImage()
        return managedAVDs()
            .filter { $0.image == image }
            .map { ResourceCandidate(id: "android-\($0.name)", name: $0.name, isWarm: running.contains(serial(for: $0.number))) }
    }

    func create(owner: String) async throws -> ResourceCandidate? {
        guard !settings.pool.usesExplicitDevices else {
            return nil
        }
        let image = try systemImage()
        let avds = managedAVDs()
        guard avds.filter({ $0.image == image }).count < settings.pool.deviceLimit else {
            return nil
        }
        let used = Set(avds.map(\.number))
        let name = "\(settings.namePrefix)-\((1...).first { !used.contains($0) }!)"
        try FileManager.default.createDirectory(at: settings.avdHome, withIntermediateDirectories: true)
        _ = try await Command.run(
            androidSDK().avdmanager,
            ["create", "avd", "-n", name, "-k", image, "-d", settings.deviceProfile],
            environment: ["ANDROID_AVD_HOME": settings.avdHome.path]
        )
        return ResourceCandidate(id: "android-\(name)", name: name, isWarm: false)
    }

    func prepare(_ candidate: ResourceCandidate) async throws -> AndroidDevice {
        let sdk = try androidSDK()
        let serial: String
        if settings.pool.usesExplicitDevices {
            serial = candidate.name
            guard try await runningSerials().contains(serial) else {
                throw UIDriverError(
                    .deviceUnavailable,
                    "UIDRIVER_ANDROID_DEVICES lists \(serial), which adb doesn't see as a ready device."
                )
            }
        } else {
            serial = try await startIfNeeded(candidate.name)
        }
        if configured.value.contains(candidate.id) {
            // Wake the screen. A sleeping device ignores taps.
            _ = try await sdk.shell(serial, ["input", "keyevent", "224"], allowFailure: true)
        } else {
            try await configure(serial)
            configured.withLock { _ = $0.insert(candidate.id) }
        }
        let device = devicesByID.withLock { devices in
            if let device = devices[candidate.id], device.serial == serial {
                return device
            }
            let device = AndroidDevice(
                id: candidate.id,
                name: candidate.name,
                serial: serial,
                sdk: sdk,
                idleWindow: settings.idleWindow,
                debugProxyForEveryLaunch: settings.debugProxyForEveryLaunch
            )
            devices[candidate.id] = device
            return device
        }
        if settings.usesAgent {
            await device.startAgent()
            // Start every lease in portrait, whatever an earlier run left. (While
            // the portrait-only launcher is in front, Android may put back the
            // rotation it saved when the launcher came forward. The trait avoids
            // that by restoring settings before it ends the app.)
            try? await device.setOrientation(.portrait)
        } else {
            // An agent left running by an earlier run holds UiAutomation, which
            // `uiautomator dump` needs.
            _ = try await sdk.shell(serial, ["am", "force-stop", AndroidAgent.package], allowFailure: true)
        }
        return device
    }

    func cleanUp(_ candidate: ResourceCandidate, policy: CleanupPolicy) -> String? {
        guard policy != .keep, let sdk = try? androidSDK() else {
            return nil
        }
        let serial = settings.pool.usesExplicitDevices ? candidate.name : serial(for: number(in: candidate.name) ?? 0)
        sdk.adbSynchronously(["emu", "kill"], serial: serial)
        guard policy == .delete, !settings.pool.usesExplicitDevices else {
            return "stopped \(candidate.name)"
        }
        _ = try? Command.runSynchronously(
            sdk.avdmanager,
            ["delete", "avd", "-n", candidate.name],
            environment: ["ANDROID_AVD_HOME": settings.avdHome.path]
        )
        return "deleted \(candidate.name)"
    }

    func summary(capacity: Int) async throws -> String {
        let count = capacity == 1 ? "1 emulator at a time" : "up to \(capacity) emulators at a time"
        if settings.pool.usesExplicitDevices {
            return "Android: \(count) from UIDRIVER_ANDROID_DEVICES: \(settings.pool.devices.joined(separator: ", ")), \(screenDescription). At exit: \(settings.pool.cleanupDescription)."
        }
        let image = try systemImage().split(separator: ";").dropFirst().joined(separator: ", ")
        return "Android: \(count): \(settings.deviceProfile), \(image), named \(settings.namePrefix)-<n> on ports from \(settings.basePort) "
            + "(at most \(settings.pool.deviceLimit) across runners, in UIDriver's own AVD home), \(screenDescription). At exit: \(settings.pool.cleanupDescription)."
    }

    // MARK: Management

    func devices() async throws -> [(name: String, serial: String, running: Bool)] {
        let running = try await runningSerials()
        if settings.pool.usesExplicitDevices {
            return settings.pool.devices.map { ($0, $0, running.contains($0)) }
        }
        return managedAVDs().map { ($0.name, serial(for: $0.number), running.contains(serial(for: $0.number))) }
    }

    func cleanUpIdle(_ policy: CleanupPolicy) async throws -> [String] {
        var done: [String] = []
        for device in try await devices() where policy == .delete || device.running {
            let id = "android-\(device.name)"
            guard let lock = try FileLock.tryAcquire(id, in: settings.pool.lockDirectory, owner: "cleanup") else {
                continue
            }
            defer { lock.release() }
            if let outcome = cleanUp(ResourceCandidate(id: id, name: device.name, isWarm: device.running), policy: policy) {
                done.append(outcome)
            }
        }
        return done
    }

    // MARK: Emulators

    /// Starts the AVD's emulator on its port unless it's already running there,
    /// and waits for it to finish booting. Returns its serial.
    private func startIfNeeded(_ name: String) async throws -> String {
        let sdk = try androidSDK()
        guard let number = number(in: name) else {
            throw UIDriverError(.deviceUnavailable, "\(name) isn't a \(settings.namePrefix)-<n> AVD")
        }
        let serial = serial(for: number)
        // Listed in any state: one that an earlier run left still booting
        // shows as offline, and starting its AVD again would fail.
        if try await deviceStates()[serial] != nil {
            try await waitForBoot(serial, name: name)
            let running = try await sdk.adb(["emu", "avd", "name"], serial: serial, allowFailure: true)
                .output
                .split(whereSeparator: \.isNewline)
                .first
                .map { $0.trimmingCharacters(in: .whitespaces) }
            guard running == name else {
                throw UIDriverError(
                    .deviceUnavailable,
                    "Port \(port(for: number)) is taken by another emulator (\(running ?? "unknown")), so \(name) can't use it. Set UIDRIVER_ANDROID_BASE_PORT."
                )
            }
            return serial
        }
        let log = settings.avdHome.appendingPathComponent("\(name).log")
        let pid = try Command.spawnDetached(
            sdk.emulator,
            ["-avd", name, "-port", "\(port(for: number))", "-no-audio", "-no-boot-anim", "-no-snapshot-save"] +
                (settings.showsWindow ? [] : ["-no-window"]),
            environment: ["ANDROID_AVD_HOME": settings.avdHome.path],
            log: log
        )
        try await waitForBoot(serial, name: name, process: ChildProcess(processIdentifier: pid))
        return serial
    }

    /// Waits until the emulator at `serial` has booted. `process` is the emulator, if
    /// this process started it.
    private func waitForBoot(_ serial: String, name: String, process: ChildProcess? = nil) async throws {
        let sdk = try androidSDK()
        let log = settings.avdHome.appendingPathComponent("\(name).log")
        let booted = try await Polling.until(.seconds(240), every: .seconds(1)) { () -> Bool? in
            if let exit = process?.exit {
                let tail = (try? String(contentsOf: log, encoding: .utf8))?.split(separator: "\n").suffix(5).joined(separator: "\n") ?? ""
                throw UIDriverError(.deviceUnavailable, "The emulator for \(name) \(exit) while booting:\n\(tail)")
            }
            guard try await runningSerials().contains(serial) else {
                return nil
            }
            let completed = try await sdk.shell(serial, ["getprop", "sys.boot_completed"], allowFailure: true)
            return completed.trimmingCharacters(in: .whitespacesAndNewlines) == "1" ? true : nil
        }
        guard booted != nil else {
            throw UIDriverError(.deviceUnavailable, "\(name) didn't finish booting within 4 minutes (log: \(log.path))")
        }
    }

    /// Settings that make a device predictable for tests: no animations, screen
    /// on, no lock screen, no error dialogs.
    private func configure(_ serial: String) async throws {
        let isDebugging = settings.debugProxyForEveryLaunch || DebugSettings.waitsForDebugger(platformID: "android")
        let commands = ["window_animation_scale", "transition_animation_scale", "animator_duration_scale"].map { "settings put global \($0) 0" }
            + ["svc power stayon true", "input keyevent 224", "wm dismiss-keyguard"]
        // One trip to the device for all of them.
        let all = commands + Self.errorDialogCommands(isDebugging: isDebugging)
        _ = try await androidSDK().adb(["shell", all.joined(separator: "; ")], serial: serial, allowFailure: true)
    }

    /// An error dialog ("System UI isn't responding", which an emulator that
    /// boots on a busy machine tends to show) covers every app until someone
    /// answers it, so tests would fail one after another. This closes any
    /// that's open and has the system end what stops responding instead of
    /// asking. Not when debugging: an app paused at a breakpoint doesn't
    /// respond either.
    static func errorDialogCommands(isDebugging: Bool) -> [String] {
        [
            "settings put global hide_error_dialogs \(isDebugging ? 0 : 1)",
            "am broadcast -a android.intent.action.CLOSE_SYSTEM_DIALOGS",
        ]
    }

    /// Serials adb sees as ready devices.
    private func runningSerials() async throws -> Set<String> {
        try await Set(deviceStates().filter { $0.value == "device" }.keys)
    }

    /// Every serial adb lists, with its state: "device" (ready), "offline", ….
    private func deviceStates() async throws -> [String: String] {
        try await Self.deviceStates(in: androidSDK().adb(["devices"]).output)
    }

    static func deviceStates(in list: String) -> [String: String] {
        // Two words: a serial and its state. The heading and notices have more.
        let lines = list.split(whereSeparator: \.isNewline).map { $0.split(whereSeparator: \.isWhitespace) }
        return Dictionary(lines.compactMap { $0.count == 2 ? (String($0[0]), String($0[1])) : nil }, uniquingKeysWith: { $1 })
    }

    /// Managed AVDs in the AVD home, with the system image each uses.
    private func managedAVDs() -> [AVD] {
        Self.managedAVDs(in: settings.avdHome, namePrefix: settings.namePrefix)
    }

    /// AVDs in `avdHome` named `<namePrefix>-<n>`, by number, with the system
    /// image each uses (from its `config.ini`). Others (the user's own) are left out.
    static func managedAVDs(in avdHome: URL, namePrefix: String) -> [AVD] {
        func number(in name: String) -> Int? {
            let prefix = namePrefix + "-"
            return name.hasPrefix(prefix) ? Int(name.dropFirst(prefix.count)) : nil
        }
        let files = (try? FileManager.default.contentsOfDirectory(atPath: avdHome.path)) ?? []
        return files.compactMap { file -> AVD? in
            guard file.hasSuffix(".ini") else {
                return nil
            }
            let name = String(file.dropLast(4))
            guard let number = number(in: name) else {
                return nil
            }
            let config = avdHome.appendingPathComponent("\(name).avd/config.ini")
            let sysdir = (try? String(contentsOf: config, encoding: .utf8))?
                .split(whereSeparator: \.isNewline)
                .first { $0.hasPrefix("image.sysdir.1") }?
                .split(separator: "=", maxSplits: 1)
                .last
                .map { $0.trimmingCharacters(in: .whitespaces) } ?? ""
            // "system-images/android-36/google_apis/arm64-v8a/" → "system-images;android-36;google_apis;arm64-v8a"
            let image = sysdir.split(separator: "/").joined(separator: ";")
            return AVD(name: name, number: number, image: image)
        }
        .sorted { $0.number < $1.number }
    }

    private func systemImage() throws -> String {
        if let image = settings.systemImage {
            return image
        }
        let installed = try androidSDK().systemImages()
        guard let newest = installed.first(where: { AndroidSDK.isPhoneImage($0) }) else {
            throw UIDriverError(
                .deviceUnavailable,
                "No Android system image for phones on this machine is installed. Install one with "
                    + "sdkmanager \"system-images;android-36;google_apis;\(AndroidSDK.hostABI)\", or set UIDRIVER_ANDROID_DEVICES."
                    + (installed.isEmpty ? "" : " Set UIDRIVER_ANDROID_SYSTEM_IMAGE to use another: \(installed.joined(separator: ", ")).")
            )
        }
        return newest
    }

    private func number(in name: String) -> Int? {
        let prefix = settings.namePrefix + "-"
        return name.hasPrefix(prefix) ? Int(name.dropFirst(prefix.count)) : nil
    }

    private func port(for number: Int) -> Int {
        Self.port(for: number, basePort: settings.basePort)
    }

    private func serial(for number: Int) -> String {
        "emulator-\(port(for: number))"
    }

    /// Emulator `n` listens on a console port and the adb port after it, so
    /// managed emulators take every other port from the base: 5600, 5602, ….
    static func port(for number: Int, basePort: Int) -> Int {
        basePort + 2 * (number - 1)
    }
}
