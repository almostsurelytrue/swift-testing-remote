#if canImport(UIKit)
import Foundation
import os
import Testing
import UIKit
import XCUIAutomation

/// The app launched for the current test case, and how it was configured.
final class AppSession: Sendable {

    @TaskLocal
    static var current: AppSession?

    let app: XCUIApplication
    let configuration: AppLaunchConfiguration
    /// Every action the test case performs, for `transcript.txt`.
    let transcript: Transcript
    /// How long this test case's launch took, or `nil` if it reused the
    /// suite's (``LaunchPolicy/perSuite``).
    let launchDuration: Duration?
    /// The device as it was before this test case changed anything.
    private let deviceBefore: DeviceState

    private init(
        app: XCUIApplication,
        configuration: AppLaunchConfiguration,
        transcript: Transcript,
        launchDuration: Duration?,
        deviceBefore: DeviceState
    ) {
        self.app = app
        self.configuration = configuration
        self.transcript = transcript
        self.launchDuration = launchDuration
        self.deviceBefore = deviceBefore
    }

    /// Launches the app (or takes over the suite's, under `.perSuite`), runs
    /// `body` with it bound to ``current``, then collects diagnostics and
    /// terminates the app, whether `body` succeeds or not. Under `.perSuite`
    /// an app whose test passed is left running for the next test case.
    static func run(
        _ configuration: AppLaunchConfiguration,
        for test: Test,
        testCase: Test.Case,
        performing body: @Sendable () async throws -> Void
    ) async throws {
        try UIAutomationEnvironment.requireUITestRunner()
        try await UIAutomationLock.shared.withLock {
            let suite = configuration.resolvedPolicy == .perSuite ? SuiteLaunch.current : nil
            let session = try await launch(configuration, for: test, testCase: testCase, suite: suite)
            let failures = FailureObserver()
            do {
                try await $current.withValue(session) {
                    try await failures.observe(test: test, testCase: testCase, performing: body)
                }
            } catch {
                await session.tearDown(testFailed: true, suite: suite)
                throw error
            }
            await session.tearDown(testFailed: failures.testFailed, suite: suite)
        }
    }

    @MainActor
    private static func launch(
        _ configuration: AppLaunchConfiguration,
        for test: Test,
        testCase: Test.Case,
        suite: SuiteLaunch?
    ) async throws -> AppSession {
        let transcript = Transcript()
        let deviceBefore = DeviceState.capture()
        Device.current.apply(orientation: configuration.orientation, appearance: configuration.appearance)
        if configuration.voiceOver == true {
            do {
                try Device.current.enableVoiceOverForLaunch(transcript: transcript)
            } catch {
                deviceBefore.restore()
                throw error
            }
        }
        let name = configuration.bundleIdentifier ?? "the app"
        let key = LaunchKey(
            bundleIdentifier: configuration.bundleIdentifier,
            arguments: configuration.arguments,
            environment: configuration.environment
        )
        if let suite, configuration.resettingAuthorization.isEmpty, let app = suite.takeReusableApp(for: key) {
            transcript.record("reuse the suite's launch of \(name)")
            return AppSession(app: app, configuration: configuration, transcript: transcript, launchDuration: nil, deviceBefore: deviceBefore)
        }
        let app = configuration.bundleIdentifier.map(XCUIApplication.init(bundleIdentifier:)) ?? XCUIApplication()
        for resource in configuration.resettingAuthorization {
            app.resetAuthorizationStatus(for: resource.xcui)
            transcript.record("reset authorization: \(resource)")
        }
        app.launchArguments = configuration.arguments
        app.launchEnvironment = configuration.environment
        do {
            let launched = try await LaunchAttempts.run(
                configuration.resolvedLaunchAttempts,
                for: test,
                testCase: testCase,
                sourceLocation: test.sourceLocation
            ) {
                let result = try await LaunchGeneration.launch(app, toFrontWithin: configuration.resolvedTimeout)
                transcript.record("launch \(name) (\(result.duration.shortDescription))")
                return result
            }
            guard launched.isInFront else {
                throw UITestingError.launchFailed(bundleIdentifier: configuration.bundleIdentifier, state: launched.state)
            }
            return AppSession(
                app: app,
                configuration: configuration,
                transcript: transcript,
                launchDuration: launched.duration,
                deviceBefore: deviceBefore
            )
        } catch {
            deviceBefore.restore()
            throw error
        }
    }

    @MainActor
    private func tearDown(testFailed: Bool, suite: SuiteLaunch?) {
        // XCUI records its own failure when asked to screenshot or describe an app
        // that isn't running (for example, after a crash), so fall back to the screen.
        let isRunning = app.state != .notRunning && app.state != .unknown
        if configuration.resolvedScreenshot.shouldCapture(testFailed: testFailed) {
            let screenshot = isRunning ? app.screenshot() : XCUIScreen.main.screenshot()
            Attachment.record(screenshot.image, named: "final-state")
        }
        if isRunning, configuration.resolvedHierarchy.shouldCapture(testFailed: testFailed) {
            Attachment.record(app.debugDescription, named: "accessibility-hierarchy.txt")
        }
        if configuration.resolvedTranscript.shouldCapture(testFailed: testFailed) {
            Attachment.record(transcript.text, named: "transcript.txt")
        }
        if let suite, !testFailed, configuration.resettingAuthorization.isEmpty, app.state == .runningForeground {
            // Settings go back while the app runs. It stays up for the next test case.
            deviceBefore.restore()
            suite.keep(app, bundleIdentifier: configuration.bundleIdentifier)
        } else {
            app.terminate()
            deviceBefore.restore()
        }
    }
}

/// What makes a kept launch reusable: the same app, launched the same way.
struct LaunchKey: Equatable, Sendable {

    var bundleIdentifier: String?
    var arguments: [String]
    var environment: [String: String]
}

/// Counts launches made through UITesting, so a kept app is reused only if
/// nothing has launched since (a launch of the same app replaces it).
@MainActor
enum LaunchGeneration {

    private(set) static var current = 0

    /// Launches `app` and returns how long `launch()` took: until XCUI saw the
    /// app running in the foreground and idle.
    static func launch(_ app: XCUIApplication) -> Duration {
        let clock = ContinuousClock()
        let start = clock.now
        app.launch()
        current += 1
        return clock.now - start
    }

    /// Launches `app` and waits for it to come to the front. XCUI can report
    /// an app that's starting as not running until the test gives up the main
    /// actor, so its state right after `launch()` isn't the last word.
    static func launch(_ app: XCUIApplication, toFrontWithin timeout: Duration) async throws -> LaunchResult {
        let clock = ContinuousClock()
        let start = clock.now
        _ = launch(app)
        _ = try await poll(for: timeout) { app.state == .runningForeground }
        return LaunchResult(state: AppState(app.state), duration: clock.now - start)
    }
}

/// A suite running under ``LaunchPolicy/perSuite``, and the app its last
/// passing test case left running.
final class SuiteLaunch: Sendable {

    @TaskLocal
    static var current: SuiteLaunch?

    private struct Kept: Sendable {

        var app: XCUIApplication
        var key: LaunchKey
        var generation: Int
    }

    private let kept = OSAllocatedUnfairLock<Kept?>(initialState: nil)

    /// Runs a suite's tests holding the simulator throughout, so no other
    /// suite's test replaces the app between them, then ends the app.
    static func run(_ body: () async throws -> Void) async throws {
        try await UIAutomationLock.shared.withLock {
            let suite = SuiteLaunch()
            do {
                try await $current.withValue(suite) {
                    try await body()
                }
            } catch {
                await suite.end()
                throw error
            }
            await suite.end()
        }
    }

    /// The kept app, if it was launched as `key`, nothing launched since, and
    /// it's still in front. It's no longer kept either way.
    @MainActor
    func takeReusableApp(for key: LaunchKey) -> XCUIApplication? {
        guard let kept = kept.withLock({ kept in
            defer { kept = nil }
            return kept
        }) else {
            return nil
        }
        if kept.key == key, kept.generation == LaunchGeneration.current, kept.app.state == .runningForeground {
            return kept.app
        }
        // Launching the same app ends this copy anyway. Another app is ended here.
        if kept.key.bundleIdentifier != key.bundleIdentifier {
            kept.app.terminate()
        }
        return nil
    }

    @MainActor
    func keep(_ app: XCUIApplication, bundleIdentifier: String?) {
        let key = LaunchKey(bundleIdentifier: bundleIdentifier, arguments: app.launchArguments, environment: app.launchEnvironment)
        let generation = LaunchGeneration.current
        kept.withLock { $0 = Kept(app: app, key: key, generation: generation) }
    }

    @MainActor
    func end() {
        kept.withLock { kept in
            defer { kept = nil }
            return kept
        }?.app.terminate()
    }
}

/// Watches the issues recorded while a test case runs, to decide whether
/// failure diagnostics are needed.
private final class FailureObserver: Sendable {

    private let didFail = OSAllocatedUnfairLock(initialState: false)

    var testFailed: Bool {
        didFail.withLock { $0 }
    }

    func observe(test: Test, testCase: Test.Case, performing body: @Sendable () async throws -> Void) async throws {
        let observer = IssueHandlingTrait.compactMapIssues { [self] issue in
            if issue.isFailure {
                didFail.withLock { $0 = true }
            }
            return issue
        }
        try await observer.provideScope(for: test, testCase: testCase, performing: body)
    }
}

/// Process-wide mutual exclusion for UI automation. Swift Testing runs suites in
/// parallel by default, but every test case drives the same simulator, so only
/// one may hold an app at a time.
actor UIAutomationLock {

    static let shared = UIAutomationLock()

    /// The locks the current task (or a task it's nested in) holds, so a
    /// suite that holds the lock for all its test cases doesn't deadlock them.
    @TaskLocal
    private static var held: Set<ObjectIdentifier> = []

    private var isHeld = false
    private var waiters: [(id: UUID, continuation: CheckedContinuation<Void, any Error>)] = []

    nonisolated func withLock(_ body: () async throws -> Void) async throws {
        let identity = ObjectIdentifier(self)
        if Self.held.contains(identity) {
            return try await body()
        }
        try await acquire()
        do {
            try await Self.$held.withValue(Self.held.union([identity])) {
                try await body()
            }
        } catch {
            await release()
            throw error
        }
        await release()
    }

    /// Waits its turn, or throws `CancellationError` as soon as the task is
    /// cancelled (by a time limit, say).
    private func acquire() async throws {
        try Task.checkCancellation()
        guard isHeld else {
            isHeld = true
            return
        }
        let id = UUID()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    waiters.append((id: id, continuation: continuation))
                }
            }
        } onCancel: {
            Task { await self.abandon(id) }
        }
    }

    /// Ends a cancelled wait, unless the lock was just handed to it.
    private func abandon(_ id: UUID) {
        guard let index = waiters.firstIndex(where: { $0.id == id }) else {
            return
        }
        waiters.remove(at: index).continuation.resume(throwing: CancellationError())
    }

    private func release() {
        if waiters.isEmpty {
            isHeld = false
        } else {
            // Ownership passes straight to the next waiter.
            waiters.removeFirst().continuation.resume()
        }
    }
}

public enum UIAutomationEnvironment {

    /// Whether this process is a UI-test runner, the only place XCUIApplication
    /// can launch apps. In a unit-test bundle, `launch()` raises an Objective-C
    /// exception that crashes the test host.
    public static var isUITestRunner: Bool {
        if Bundle.main.bundleIdentifier?.hasSuffix(".xctrunner") == true {
            return true
        }
        return Bundle.allBundles.contains { $0.object(forInfoDictionaryKey: "XCTContainsUITests") as? Bool == true }
    }

    static func requireUITestRunner() throws {
        guard isUITestRunner else {
            throw UITestingError.notInUITestRunner
        }
    }
}
#endif
