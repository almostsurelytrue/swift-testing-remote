import Foundation
import Testing
@_exported import TestingBridge
@_exported import UIDriver
#if !canImport(Darwin)
// Makes `Data` attachable. Imported automatically only on Apple platforms.
import _Testing_Foundation
#endif

extension DeviceTarget: CustomTestStringConvertible {

    public var testDescription: String {
        platform.displayName
    }
}

/// How the `.uiTest` trait launches the app and what it collects.
public struct UITestConfiguration: Sendable {

    public var app: TestApp?
    /// Launch on this target before the test body runs. Leave it `nil` for
    /// tests that pick a target themselves with ``launch(on:fileID:filePath:line:column:)``.
    public var target: DeviceTarget?
    public var arguments: [String]
    public var environment: [String: String]
    public var timeout: Duration?
    /// When to attach `final-state.png`. Defaults to `.onFailure`.
    public var screenshot: CapturePolicy?
    /// When to attach `ui-hierarchy.txt`. Defaults to `.onFailure`.
    public var hierarchy: CapturePolicy?
    /// When to attach `transcript.txt`, every command sent to the device. Defaults to `.onFailure`.
    public var transcript: CapturePolicy?
    /// Launch suspended and wait for a debugger. `nil` follows `UIDRIVER_DEBUG_APP`
    /// (or `UIDRIVER_<PLATFORM>_DEBUG_APP`).
    public var waitForDebugger: Bool?
    /// The app's language and region, as a BCP 47 tag like `de-DE`.
    public var locale: String?
    /// Light or dark mode before launch, put back when the test ends.
    public var appearance: DeviceAppearance?
    /// The device's orientation before launch, put back when the test ends.
    public var orientation: DeviceOrientation?
    /// A simulated location before launch, cleared when the test ends.
    public var location: DeviceLocation?
    /// Permissions to grant, deny, or reset before launch, so the app sees a
    /// known state instead of a prompt.
    public var permissions: [AppPermission: PermissionState]
    /// When to attach `device-log.txt`, the app's log. Defaults to `.onFailure`.
    public var logs: CapturePolicy?
    /// When to attach `screen-recording.mp4`. Recording runs for every test
    /// case unless this is `.never` (the default). With `.onFailure`, passing
    /// tests' videos are thrown away.
    public var video: CapturePolicy?
    /// Whether each test case launches the app afresh (the default) or a
    /// suite's test cases share launches. See ``LaunchPolicy``.
    public var launchPolicy: LaunchPolicy?
    /// Before each action and read, wait until the app says it's idle. The app
    /// must link UIDriver's idle beacon (``IdleSync``). `nil` follows
    /// `UIDRIVER_WAIT_FOR_IDLE`.
    public var waitsForIdle: Bool?

    public init(
        app: TestApp? = nil,
        target: DeviceTarget? = nil,
        arguments: [String] = [],
        environment: [String: String] = [:],
        timeout: Duration? = nil,
        screenshot: CapturePolicy? = nil,
        hierarchy: CapturePolicy? = nil,
        transcript: CapturePolicy? = nil,
        waitForDebugger: Bool? = nil,
        locale: String? = nil,
        appearance: DeviceAppearance? = nil,
        orientation: DeviceOrientation? = nil,
        location: DeviceLocation? = nil,
        permissions: [AppPermission: PermissionState] = [:],
        logs: CapturePolicy? = nil,
        video: CapturePolicy? = nil,
        launchPolicy: LaunchPolicy? = nil,
        waitsForIdle: Bool? = nil
    ) {
        self.app = app
        self.target = target
        self.arguments = arguments
        self.environment = environment
        self.timeout = timeout
        self.screenshot = screenshot
        self.hierarchy = hierarchy
        self.transcript = transcript
        self.waitForDebugger = waitForDebugger
        self.locale = locale
        self.appearance = appearance
        self.orientation = orientation
        self.location = location
        self.permissions = permissions
        self.logs = logs
        self.video = video
        self.launchPolicy = launchPolicy
        self.waitsForIdle = waitsForIdle
    }

    /// `inner` (a test's trait) layered over `self` (its suite's): arguments
    /// append, environment and permission entries and set values override.
    func merging(_ inner: Self) -> Self {
        Self(
            app: inner.app ?? app,
            target: inner.target ?? target,
            arguments: arguments + inner.arguments,
            environment: environment.merging(inner.environment) { $1 },
            timeout: inner.timeout ?? timeout,
            screenshot: inner.screenshot ?? screenshot,
            hierarchy: inner.hierarchy ?? hierarchy,
            transcript: inner.transcript ?? transcript,
            waitForDebugger: inner.waitForDebugger ?? waitForDebugger,
            locale: inner.locale ?? locale,
            appearance: inner.appearance ?? appearance,
            orientation: inner.orientation ?? orientation,
            location: inner.location ?? location,
            permissions: permissions.merging(inner.permissions) { $1 },
            logs: inner.logs ?? logs,
            video: inner.video ?? video,
            launchPolicy: inner.launchPolicy ?? launchPolicy,
            waitsForIdle: inner.waitsForIdle ?? waitsForIdle
        )
    }
}

/// Sets up UI testing for each test case: the app to launch and how, and what
/// to collect when a test fails. Every app a test case launches is
/// terminated, and its device released, when the test case ends.
///
/// Apply it to a suite, a test, or both. A test's trait layers onto its
/// suite's. Test cases run in parallel, each on its own leased device.
///
/// With `launchPolicy: .perSuite`, a suite's test cases share launches (see
/// ``LaunchPolicy``). With `.retrying(upTo:)` on the test or its suite (or
/// `UIDRIVER_RETRIES` set), a failing test case runs again on a fresh launch.
public struct UITestTrait: TestTrait, SuiteTrait, TestScoping, RetryingTrait {

    public var configuration: UITestConfiguration
    private let id = UUID()

    public var isRecursive: Bool {
        true
    }

    public init(configuration: UITestConfiguration) {
        self.configuration = configuration
    }

    public func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        // Inherited suite traits come before a test's own, so the last `.uiTest`
        // is the innermost: it owns the scope and merges the others.
        guard test.innermostTrait(ofType: Self.self)?.id == id else {
            return nil
        }
        // Test cases get a scope. So does a suite whose launches are shared.
        if testCase != nil || Self.configuration(for: test).launchPolicy == .perSuite {
            return self
        }
        return nil
    }

    public func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        let configuration = Self.configuration(for: test)
        guard let testCase else {
            // A suite sharing launches: hold its idle apps until it ends. (A
            // parameterized test inside one uses its suite's pool.)
            guard test.isSuite || LaunchPool.current == nil else {
                return try await function()
            }
            let pool = LaunchPool()
            let result: Result<Void, any Error>
            do {
                result = try await .success(LaunchPool.$current.withValue(pool) { try await function() })
            } catch {
                result = .failure(error)
            }
            // Also when the run was cancelled: other processes want the devices.
            await withoutCancellation { await pool.drain() }
            return try result.get()
        }
        let pool = configuration.launchPolicy == .perSuite ? LaunchPool.current : nil
        let attempts = Retrying.attempts(for: test, default: 1 + UITestSettings.retries)
        try await Retrying.run(attempts: attempts, test: test, testCase: testCase) { attempt in
            let scope = UITestScope(
                configuration: configuration,
                owner: "\(test.id)",
                pool: pool,
                attachmentPrefix: attempts > 1 ? "attempt-\(attempt)-" : ""
            )
            try await SessionScope.run(test: test, testCase: testCase) {
                try await UITestScope.$current.withValue(scope) {
                    if let target = configuration.target {
                        _ = try await scope.launch(on: target, callSite: nil)
                    }
                    try await function()
                }
            } finish: { testFailed in
                await scope.finish(testFailed: testFailed)
            }
        }
    }

    /// Every `.uiTest` trait on `test`, the innermost layered last.
    static func configuration(for test: Test) -> UITestConfiguration {
        test.traits(ofType: Self.self)
            .map(\.configuration)
            .reduce(UITestConfiguration()) { $0.merging($1) }
    }
}

public extension Trait where Self == UITestTrait {

    /// UI testing for `app`. With `target`, the app launches there before each
    /// test case and is available as ``RunningApp/current``. Without it, a test
    /// calls ``launch(on:fileID:filePath:line:column:)``, typically with a
    /// ``DeviceTarget`` argument so the test runs on several platforms.
    static func uiTest(
        _ app: TestApp? = nil,
        on target: DeviceTarget? = nil,
        arguments: [String] = [],
        environment: [String: String] = [:],
        timeout: Duration? = nil,
        screenshot: CapturePolicy? = nil,
        hierarchy: CapturePolicy? = nil,
        transcript: CapturePolicy? = nil,
        waitForDebugger: Bool? = nil,
        locale: String? = nil,
        appearance: DeviceAppearance? = nil,
        orientation: DeviceOrientation? = nil,
        location: DeviceLocation? = nil,
        permissions: [AppPermission: PermissionState] = [:],
        logs: CapturePolicy? = nil,
        video: CapturePolicy? = nil,
        launchPolicy: LaunchPolicy? = nil,
        waitsForIdle: Bool? = nil
    ) -> Self {
        UITestTrait(configuration: UITestConfiguration(
            app: app,
            target: target,
            arguments: arguments,
            environment: environment,
            timeout: timeout,
            screenshot: screenshot,
            hierarchy: hierarchy,
            transcript: transcript,
            waitForDebugger: waitForDebugger,
            locale: locale,
            appearance: appearance,
            orientation: orientation,
            location: location,
            permissions: permissions,
            logs: logs,
            video: video,
            launchPolicy: launchPolicy,
            waitsForIdle: waitsForIdle
        ))
    }
}

/// Settings for the `.uiTest` trait, from the environment.
enum UITestSettings {

    /// `UIDRIVER_RETRIES`: extra attempts for every failing UI test case
    /// without a `.retrying(upTo:)` trait (for CI). Defaults to 0.
    static let retries: Int = {
        var settings = EnvironmentSettings(prefix: "UIDRIVER")
        let retries = settings.positiveInt("RETRIES") ?? 0
        settings.warnings.forEach { Notices.post($0) }
        return retries
    }()

    /// `UIDRIVER_WAIT_FOR_IDLE=1`: idle synchronization for tests that don't say.
    static let waitsForIdle = EnvironmentSettings(prefix: "UIDRIVER").flag("WAIT_FOR_IDLE")
}

/// Launches the app under test on `target` with the enclosing `.uiTest`
/// trait's configuration. It's terminated, and its device released, when the
/// test case ends.
public func launch(
    on target: DeviceTarget,
    fileID: String = #fileID,
    filePath: String = #filePath,
    line: Int = #line,
    column: Int = #column
) async throws -> RunningApp {
    let callSite = CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
    guard let scope = UITestScope.current else {
        throw UIDriverError(.launchFailed, "launch(on:) needs a .uiTest(…) trait on the test or its suite", callSite: callSite)
    }
    return try await scope.launch(on: target, callSite: callSite)
}

public extension RunningApp {

    /// The app most recently launched in the current test case, such as by
    /// `.uiTest(app, on: target)`.
    static var current: RunningApp {
        get throws {
            guard let app = UITestScope.current?.latestApp else {
                throw UIDriverError(.launchFailed, "No app is running for this test. Use .uiTest(app, on: target), or call launch(on:).")
            }
            return app
        }
    }
}

/// The apps launched in one test case.
final class UITestScope: RunningAppObserver, Sendable {

    /// What a test case changed on a device, to put back at the end.
    struct DeviceChanges: Sendable {

        var savedAppearance: DeviceAppearance?
        var savedOrientation: DeviceOrientation?
        var changedLocation = false
        var changedPermissions: Set<AppPermission> = []
        var recording: (any ScreenRecording)?

        /// Adds what `other` saved, keeping the values saved first.
        mutating func formUnion(_ other: Self) {
            savedAppearance = savedAppearance ?? other.savedAppearance
            savedOrientation = savedOrientation ?? other.savedOrientation
            changedLocation = changedLocation || other.changedLocation
            changedPermissions.formUnion(other.changedPermissions)
            recording = recording ?? other.recording
        }
    }

    struct Session: Sendable {

        var app: RunningApp
        var lease: DeviceLease
        var target: DeviceTarget
        var changes: DeviceChanges
        /// Set when the app may be kept for the suite's next test case.
        var poolKey: LaunchPool.Key?
    }

    @TaskLocal
    static var current: UITestScope?

    static var installRecords: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("UIDriver/installs", isDirectory: true)
    }

    let configuration: UITestConfiguration
    let owner: String
    /// The suite's shared launches, under ``LaunchPolicy/perSuite``.
    let pool: LaunchPool?
    /// Prepended to attachment names (`attempt-2-`) when a test case is retried.
    let attachmentPrefix: String
    /// When the test case started: logs and crash reports from a shared
    /// launch are read from here on.
    let startedAt = Date()
    private let sessions = Locked<[Session]>([])

    var latestApp: RunningApp? {
        sessions.value.last?.app
    }

    init(configuration: UITestConfiguration, owner: String, pool: LaunchPool? = nil, attachmentPrefix: String = "") {
        self.configuration = configuration
        self.owner = owner
        self.pool = pool
        self.attachmentPrefix = attachmentPrefix
    }

    func launch(on target: DeviceTarget, callSite: CallSite?) async throws -> RunningApp {
        do {
            guard let testApp = configuration.app else {
                throw UIDriverError(.launchFailed, "The .uiTest trait doesn't name an app to launch")
            }
            let artifact = try testApp.artifact(for: target.id)
            let options = launchOptions(for: target)
            // Only plain launches are shared: permissions and debuggers need a fresh process.
            let poolKey = pool != nil && configuration.permissions.isEmpty
                ? LaunchPool.Key(platformID: target.id, artifact: artifact, options: options)
                : nil
            if let pool, let poolKey, let app = try await reuse(poolKey, from: pool, target: target) {
                return app
            }
            let lease = try await LaunchPoolRegistry.shared.lease(target, owner: owner, preferring: pool?.id)
            var changes = DeviceChanges()
            do {
                try await prepare(&changes, on: lease.device, artifact: artifact)
                let app = try await launch(artifact, on: lease.device, target: target, options: options)
                sessions.withLock { $0.append(Session(app: app, lease: lease, target: target, changes: changes, poolKey: poolKey)) }
                return app
            } catch {
                await abandon(changes, of: artifact, on: lease)
                throw error
            }
        } catch var error as UIDriverError {
            error.callSite = error.callSite ?? callSite
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            throw UIDriverError(.launchFailed, "Couldn't launch on \(target): \(error)", callSite: callSite)
        }
    }

    /// The suite's idle app launched as `key`, adopted by this test case, if
    /// it's still running in front. Returns `nil` to launch afresh.
    private func reuse(_ key: LaunchPool.Key, from pool: LaunchPool, target: DeviceTarget) async throws -> RunningApp? {
        guard let entry = LaunchPoolRegistry.shared.checkOut(key, from: pool.id) else {
            return nil
        }
        let transcript = Transcript()
        transcript.record("reused", "\(entry.lease.device.name) (\(entry.lease.device.id)): \(entry.app.holds.name), launched \(entry.app.launchedAt)")
        let app = entry.app.adopted(by: self, transcript: transcript)
        guard await app.state() == .runningForeground else {
            // It stopped or left the screen since: launch afresh on the same device.
            transcript.record("not in front, relaunching")
            try? await app.terminate()
            var changes = DeviceChanges()
            do {
                try await prepare(&changes, on: entry.lease.device, artifact: key.artifact)
                let relaunched = try await launch(key.artifact, on: entry.lease.device, target: target, options: launchOptions(for: target), transcript: transcript)
                sessions.withLock { $0.append(Session(app: relaunched, lease: entry.lease, target: target, changes: changes, poolKey: key)) }
                return relaunched
            } catch {
                await abandon(changes, of: key.artifact, on: entry.lease)
                throw error
            }
        }
        var changes = DeviceChanges()
        do {
            try await prepare(&changes, on: entry.lease.device, artifact: key.artifact)
        } catch {
            await withoutCancellation { try? await entry.app.terminate() }
            await abandon(changes, of: key.artifact, on: entry.lease)
            throw error
        }
        sessions.withLock { $0.append(Session(app: app, lease: entry.lease, target: target, changes: changes, poolKey: key)) }
        return app
    }

    func finish(testFailed: Bool) async {
        let sessions = sessions.value
        for session in sessions {
            let app = session.app
            func name(_ base: String, _ ext: String) -> String {
                let base = attachmentPrefix + base
                return sessions.count > 1 ? "\(base)-\(session.target.id).\(ext)" : "\(base).\(ext)"
            }
            if (configuration.screenshot ?? .onFailure).shouldCapture(testFailed: testFailed),
               let screenshot = try? await app.screenshot()
            {
                Attachment.record(screenshot, named: name("final-state", "png"))
            }
            if (configuration.hierarchy ?? .onFailure).shouldCapture(testFailed: testFailed),
               await app.processState != .pausedInDebugger,
               let hierarchy = try? await app.hierarchy()
            {
                Attachment.record(hierarchy, named: name("ui-hierarchy", "txt"))
            }
            if let recording = session.changes.recording {
                if (configuration.video ?? .never).shouldCapture(testFailed: testFailed), let video = try? await recording.stop() {
                    Attachment.record(video, named: name("screen-recording", "mp4"))
                } else {
                    await recording.cancel()
                }
            }
            // Put settings back while the app is still in front: Android reverts
            // a rotation changed while a portrait-only launcher is.
            await restore(session.changes, on: session.lease.device)
            let exited = await app.processState == .notRunning
            // A passing test's app stays up for the suite's next test case.
            var keeps = false
            if let pool, let key = session.poolKey, !testFailed, !Task.isCancelled,
               !exited, [.running, .runningUnderDebugger].contains(await app.processState)
            {
                keeps = await LaunchPoolRegistry.shared.checkIn(
                    LaunchPool.Entry(app: app, lease: session.lease, key: key),
                    to: pool.id,
                    platform: session.target.platform
                )
            }
            if !keeps {
                try? await app.terminate()
                await resetPermissions(session.changes.changedPermissions, of: app.artifact, on: session.lease.device)
            }
            if (configuration.logs ?? .onFailure).shouldCapture(testFailed: testFailed),
               let log = try? await app.logs(since: startedAt), !log.isEmpty
            {
                Attachment.record(log, named: name("device-log", "txt"))
            }
            if testFailed {
                for report in await crashReports(of: app, exited: exited) {
                    Attachment.record(report.contents, named: name("crash-\(report.name)", "txt"))
                }
            }
            if (configuration.transcript ?? .onFailure).shouldCapture(testFailed: testFailed) {
                Attachment.record(app.transcript.text, named: name("transcript", "txt"))
            }
            if !keeps {
                await session.lease.release()
            }
        }
    }

    // MARK: RunningAppObserver

    func app(_ app: RunningApp, didRelaunchAs relaunched: RunningApp) {
        sessions.withLock { sessions in
            if let index = sessions.lastIndex(where: { $0.app.device.id == app.device.id }) {
                sessions[index].app = relaunched
                // Pooled as what it's running now, not as what it first was.
                if let key = sessions[index].poolKey {
                    sessions[index].poolKey = LaunchPool.Key(
                        platformID: key.platformID,
                        artifact: relaunched.artifact,
                        options: relaunched.launchOptions
                    )
                }
            }
        }
    }

    func app(_ app: RunningApp, willChange setting: DeviceSetting) async {
        guard var changes = sessions.value.last(where: { $0.app.device.id == app.device.id })?.changes else {
            return
        }
        await save(setting, of: &changes, on: app.device)
        sessions.withLock { sessions in
            guard let index = sessions.lastIndex(where: { $0.app.device.id == app.device.id }) else {
                return
            }
            sessions[index].changes.formUnion(changes)
            // Permissions reset only with the app ended, so it can't be shared.
            if case .permission = setting {
                sessions[index].poolKey = nil
            }
        }
    }

    // MARK: Private

    /// Records a setting's value before the test changes it, once per session.
    private func save(_ setting: DeviceSetting, of changes: inout DeviceChanges, on device: any Device) async {
        switch setting {
        case .appearance:
            if changes.savedAppearance == nil {
                changes.savedAppearance = try? await device.appearance()
            }
        case .orientation:
            if changes.savedOrientation == nil {
                changes.savedOrientation = (try? await device.orientation()) ?? .portrait
            }
        case .location:
            changes.changedLocation = true
        case let .permission(permission):
            changes.changedPermissions.insert(permission)
        }
    }

    /// Applies the trait's device settings and permissions, and starts recording.
    private func prepare(_ changes: inout DeviceChanges, on device: any Device, artifact: AppArtifact) async throws {
        if (configuration.video ?? .never) != .never {
            do {
                changes.recording = try await device.startRecording()
            } catch {
                Notices.post("\(device.name) can't record its screen, so the test runs without a video: \(error)")
            }
        }
        if let appearance = configuration.appearance {
            await save(.appearance, of: &changes, on: device)
            try await device.setAppearance(appearance)
        }
        if let orientation = configuration.orientation {
            await save(.orientation, of: &changes, on: device)
            try await device.setOrientation(orientation)
        }
        if let location = configuration.location {
            await save(.location, of: &changes, on: device)
            try await device.setLocation(location)
        }
        if !configuration.permissions.isEmpty {
            try await installIfNeeded(artifact, on: device, transcript: nil)
            for (permission, state) in configuration.permissions.sorted(by: { "\($0.key)" < "\($1.key)" }) {
                await save(.permission(permission), of: &changes, on: device)
                try await device.setPermission(permission, to: state, for: artifact)
            }
        }
    }

    /// Puts everything back and gives up the device after a failed launch, even
    /// if it failed because the test was cancelled.
    private func abandon(_ changes: DeviceChanges, of artifact: AppArtifact, on lease: DeviceLease) async {
        await withoutCancellation { [self] in
            await changes.recording?.cancel()
            await restore(changes, on: lease.device)
            await resetPermissions(changes.changedPermissions, of: artifact, on: lease.device)
            await lease.release()
        }
    }

    /// Crash reports from this test case. The system writes one a moment after
    /// the crash, so if the app is gone and there's none yet, this waits a little.
    private func crashReports(of app: RunningApp, exited: Bool) async -> [CrashReport] {
        let clock = ContinuousClock()
        let deadline = clock.now + (exited ? .seconds(3) : .zero)
        while true {
            guard let reports = try? await app.crashReports(since: startedAt) else {
                return []
            }
            guard reports.isEmpty, clock.now < deadline else {
                return reports
            }
            try? await Task.sleep(for: .milliseconds(300))
        }
    }

    /// Makes the app ask for permissions the test set again. Only once it has
    /// ended: changing a running app's permissions can end it.
    private func resetPermissions(_ permissions: Set<AppPermission>, of artifact: AppArtifact, on device: any Device) async {
        for permission in permissions {
            await attempt("\(permission) permission", on: device) { try await device.setPermission(permission, to: .reset, for: artifact) }
        }
    }

    private func attempt(_ what: String, on device: any Device, _ body: () async throws -> Void) async {
        do {
            try await body()
        } catch let error as UIDriverError where error.kind == .unsupported {
            // Then the test couldn't change it either.
        } catch {
            Notices.post("Couldn't put back \(device.name)'s \(what) after the test: \(error)")
        }
    }

    private func restore(_ changes: DeviceChanges, on device: any Device) async {
        if let appearance = changes.savedAppearance {
            await attempt("appearance", on: device) { try await device.setAppearance(appearance) }
        }
        if let orientation = changes.savedOrientation {
            await attempt("orientation", on: device) { try await device.setOrientation(orientation) }
        }
        if changes.changedLocation {
            await attempt("location", on: device) { try await device.setLocation(nil) }
        }
    }

    private func installIfNeeded(_ artifact: AppArtifact, on device: any Device, transcript: Transcript?) async throws {
        guard artifact.location != nil, !InstallRecords.isInstalled(artifact, on: device.id, in: Self.installRecords) else {
            return
        }
        try await install(artifact, on: device, transcript: transcript)
    }

    private func install(_ artifact: AppArtifact, on device: any Device, transcript: Transcript?) async throws {
        if let transcript {
            try await transcript.measure("install", artifact.location?.lastPathComponent) { try await device.install(artifact) }
        } else {
            try await device.install(artifact)
        }
        try InstallRecords.recordInstalled(artifact, on: device.id, in: Self.installRecords)
    }

    private func launchOptions(for target: DeviceTarget) -> LaunchOptions {
        LaunchOptions(
            arguments: configuration.arguments,
            environment: configuration.environment,
            waitForDebugger: configuration.waitForDebugger ?? DebugSettings.waitsForDebugger(platformID: target.id),
            locale: configuration.locale,
            waitsForIdle: configuration.waitsForIdle ?? UITestSettings.waitsForIdle
        )
    }

    /// Not when the test was cancelled, or when the app did start, and crashed:
    /// it would crash again.
    private static func mayNeedInstalling(_ error: any Error) -> Bool {
        !(error is CancellationError) && (error as? UIDriverError)?.kind != .appExited
    }

    private func launch(
        _ artifact: AppArtifact,
        on device: any Device,
        target: DeviceTarget,
        options: LaunchOptions,
        transcript: Transcript = Transcript()
    ) async throws -> RunningApp {
        transcript.record("leased", "\(device.name) (\(device.id))")
        try await installIfNeeded(artifact, on: device, transcript: transcript)
        do {
            return try await RunningApp.launch(
                artifact,
                on: device,
                options: options,
                timeout: configuration.timeout,
                transcript: transcript,
                observer: self
            )
        } catch where artifact.location != nil && !options.waitForDebugger && Self.mayNeedInstalling(error) {
            // The record said this build was installed, but the device disagrees
            // (it was erased, or the app was removed). Install and retry once.
            transcript.record("launch failed, reinstalling", "\(error)")
            try await install(artifact, on: device, transcript: transcript)
            return try await RunningApp.launch(
                artifact,
                on: device,
                options: options,
                timeout: configuration.timeout,
                transcript: transcript,
                observer: self
            )
        }
    }
}

// MARK: Attachments and audits

public extension RunningApp {

    /// Attaches a screenshot of the device to the current test.
    func attachScreenshot(named name: String = "screenshot", sourceLocation: SourceLocation = #_sourceLocation) async throws {
        Attachment.record(try await screenshot(), named: name.hasSuffix(".png") ? name : "\(name).png", sourceLocation: sourceLocation)
    }

    /// Attaches the app's UI hierarchy, as indented text, to the current test.
    func attachHierarchy(named name: String = "ui-hierarchy", sourceLocation: SourceLocation = #_sourceLocation) async throws {
        Attachment.record(try await hierarchy(), named: name.hasSuffix(".txt") ? name : "\(name).txt", sourceLocation: sourceLocation)
    }

    /// Audits the app's current screen and records one issue per finding at
    /// the caller's line. Returns the findings. `ignoring` excuses known ones.
    @discardableResult
    func auditAccessibility(
        _ checks: AccessibilityChecks = .all,
        ignoring: @Sendable (AccessibilityFinding) -> Bool = { _ in false },
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> [AccessibilityFinding] {
        let findings = try await accessibilityFindings(checks, ignoring: ignoring)
        for finding in findings {
            Issue.record(Comment(rawValue: "Accessibility: \(finding)"), sourceLocation: sourceLocation)
        }
        return findings
    }
}

public extension AppElement {

    /// Attaches a screenshot of just this element to the current test.
    func attachScreenshot(
        named name: String = "element",
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        let image = try await screenshot(fileID: fileID, filePath: filePath, line: line, column: column)
        Attachment.record(
            image,
            named: name.hasSuffix(".png") ? name : "\(name).png",
            sourceLocation: SourceLocation(fileID: fileID, filePath: filePath, line: line, column: column)
        )
    }
}
