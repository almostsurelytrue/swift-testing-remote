#if canImport(UIKit)
import os
import Testing
@testable import UITesting

// Runs in a unit-test bundle, where XCUIApplication.launch() would crash the
// host. `.launchesApp` has to refuse up front instead.
struct UIAutomationEnvironmentTests {

    @Test
    func `unit test bundle is not AUI test runner`() {
        #expect(!UIAutomationEnvironment.isUITestRunner)
        #expect(throws: UITestingError.self) {
            try UIAutomationEnvironment.requireUITestRunner()
        }
    }
}

struct UIAutomationLockTests {

    // Many concurrent "test cases" contend for the lock. At most one may hold it.
    @Test
    func `admits one holder at A time`() async throws {
        let lock = UIAutomationLock()
        let tracker = ConcurrencyTracker()
        try await withThrowingTaskGroup { group in
            for _ in 0 ..< 20 {
                group.addTask {
                    try await lock.withLock {
                        await tracker.enter()
                        try await Task.sleep(for: .milliseconds(5))
                        await tracker.exit()
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(await tracker.maximum == 1)
        #expect(await tracker.completed == 20)
    }

    @Test
    func `releases when body throws`() async throws {
        struct Failure: Error {}
        let lock = UIAutomationLock()
        await #expect(throws: Failure.self) {
            try await lock.withLock { throw Failure() }
        }
        // A second acquisition would hang if the first didn't release.
        try await lock.withLock {}
    }

    @Test(.timeLimit(.minutes(1)))
    func `a cancelled wait ends without the lock`() async throws {
        let lock = UIAutomationLock()
        try await lock.withLock {
            // Detached, so it isn't nested in the task that holds the lock.
            let waiter = Task.detached {
                try await lock.withLock { Issue.record("The lock was still held") }
            }
            try await Task.sleep(for: .milliseconds(50))
            waiter.cancel()
            await #expect(throws: CancellationError.self) { try await waiter.value }
        }
        // It isn't handed to the wait that ended.
        try await lock.withLock {}
    }
}

private actor ConcurrencyTracker {

    private(set) var maximum = 0
    private(set) var completed = 0
    private var current = 0

    func enter() {
        current += 1
        maximum = max(maximum, current)
    }

    func exit() {
        current -= 1
        completed += 1
    }
}

/// Relaunching, with a stand-in for the app.
@MainActor
struct LaunchAttemptsTests {

    private let inFront = LaunchResult(state: .runningForeground, duration: .zero)
    private let notRunning = LaunchResult(state: .notRunning, duration: .zero)

    /// Runs up to three launches and returns the last result, how many there
    /// were, and the issues they recorded, which don't reach this test.
    private func attempt(
        _ launch: @escaping @MainActor @Sendable (_ attempt: Int) throws -> LaunchResult
    ) async throws -> (result: LaunchResult?, launches: Int, issues: [Issue]) {
        let issues = OSAllocatedUnfairLock<[Issue]>(initialState: [])
        let launches = OSAllocatedUnfairLock(initialState: 0)
        let result = OSAllocatedUnfairLock<LaunchResult?>(initialState: nil)
        let collect = IssueHandlingTrait.compactMapIssues { issue in
            issues.withLock { $0.append(issue) }
            return nil
        }
        try await collect.provideScope(for: #require(Test.current), testCase: Test.Case.current) {
            let last = try await LaunchAttempts.run(3, for: Test.current, testCase: Test.Case.current, sourceLocation: #_sourceLocation) {
                try launch(launches.withLock { $0 += 1; return $0 })
            }
            result.withLock { $0 = last }
        }
        return (result.withLock { $0 }, launches.withLock { $0 }, issues.withLock { $0 })
    }

    @Test
    func `an app that starts is launched once`() async throws {
        let run = try await attempt { _ in inFront }
        #expect(run.launches == 1)
        #expect(run.result?.isInFront == true)
        #expect(run.issues.isEmpty)
    }

    @Test
    func `launches again until the app is in front, keeping warnings`() async throws {
        let run = try await attempt { $0 == 3 ? inFront : notRunning }
        #expect(run.launches == 3)
        #expect(run.result?.isInFront == true)
        #expect(run.issues.count == 2)
        #expect(run.issues.allSatisfy { !$0.isFailure })
        #expect(run.issues.first?.comments.first?.rawValue == "The app was not running after launch. Launch 1 of 3 failed. Launching again.")
    }

    @Test
    func `gives up after the last attempt`() async throws {
        let run = try await attempt { _ in notRunning }
        #expect(run.launches == 3)
        #expect(run.result?.state == .notRunning)
        #expect(run.issues.count == 2)
    }

    @Test
    func `a failure recorded while launching counts, even if the app is in front`() async throws {
        let run = try await attempt { attempt in
            if attempt == 1 {
                Issue.record("Failed to terminate the app")
            }
            return inFront
        }
        #expect(run.launches == 2)
        #expect(run.issues.map(\.severity) == [.warning])
    }

    @Test
    func `the last launch's failure stays a failure`() async throws {
        let run = try await attempt { _ in
            Issue.record("Failed to terminate the app")
            return inFront
        }
        #expect(run.launches == 3)
        #expect(run.issues.map(\.severity) == [.warning, .warning, .error])
    }
}

struct AppLaunchConfigurationTests {

    @Test
    func `inner configuration layers over outer`() {
        let suite = AppLaunchConfiguration(
            arguments: ["-a"],
            environment: ["SHARED": "suite", "SUITE_ONLY": "1"],
            timeout: .seconds(10),
            screenshot: .always
        )
        let test = AppLaunchConfiguration(
            bundleIdentifier: "com.example.Other",
            arguments: ["-b"],
            environment: ["SHARED": "test"],
            hierarchy: .never
        )
        let merged = suite.merging(test)
        #expect(merged.bundleIdentifier == "com.example.Other")
        #expect(merged.arguments == ["-a", "-b"])
        #expect(merged.environment == ["SHARED": "test", "SUITE_ONLY": "1"])
        #expect(merged.timeout == .seconds(10))
        #expect(merged.resolvedScreenshot == .always)
        #expect(merged.resolvedHierarchy == .never)
    }

    @Test
    func defaults() {
        let configuration = AppLaunchConfiguration()
        #expect(configuration.bundleIdentifier == nil)
        #expect(configuration.resolvedTimeout == .seconds(5))
        #expect(configuration.resolvedScreenshot == .onFailure)
        #expect(configuration.resolvedHierarchy == .onFailure)
    }

    @Test(arguments: [
        (CapturePolicy.never, false, false),
        (.never, true, false),
        (.onFailure, false, false),
        (.onFailure, true, true),
        (.always, false, true),
        (.always, true, true),
    ])
    func `capture policy`(_ policy: CapturePolicy, testFailed: Bool, captures: Bool) {
        #expect(policy.shouldCapture(testFailed: testFailed) == captures)
    }

    @Test
    func `accessibility ID matches identifier only`() {
        let id: AccessibilityID = "saveButton"
        #expect(id.predicate.predicateFormat == #"identifier == "saveButton""#)
    }
}

struct SuiteLaunchSupportTests {

    @Test
    func `the lock is reentrant within the task that holds it`() async throws {
        let lock = UIAutomationLock()
        let reached = Locked(false)
        try await lock.withLock {
            // A suite holding the lock runs its test cases, which take it again.
            try await lock.withLock {
                try await withThrowingTaskGroup { group in
                    group.addTask { try await lock.withLock { reached.set(true) } }
                    try await group.waitForAll()
                }
            }
        }
        #expect(reached.get())
    }

    @Test
    func `another lock isn't held by holding one`() async throws {
        let first = UIAutomationLock()
        let second = UIAutomationLock()
        let tracker = ConcurrencyTracker()
        try await first.withLock {
            try await withThrowingTaskGroup { group in
                for _ in 0 ..< 5 {
                    group.addTask {
                        try await second.withLock {
                            await tracker.enter()
                            try await Task.sleep(for: .milliseconds(5))
                            await tracker.exit()
                        }
                    }
                }
                try await group.waitForAll()
            }
        }
        #expect(await tracker.maximum == 1)
    }

    @Test
    func `new settings layer`() {
        let suite = AppLaunchConfiguration(policy: .perSuite, transcript: .always)
        let test = AppLaunchConfiguration(voiceOver: true, launchAttempts: 3)
        let merged = suite.merging(test)
        #expect(merged.resolvedPolicy == .perSuite)
        #expect(merged.resolvedTranscript == .always)
        #expect(merged.voiceOver == true)
        #expect(merged.resolvedLaunchAttempts == 3)
        #expect(merged.merging(AppLaunchConfiguration()).resolvedLaunchAttempts == 3)
        #expect(AppLaunchConfiguration().resolvedPolicy == .perTestCase)
        #expect(AppLaunchConfiguration().resolvedTranscript == .onFailure)
        #expect(AppLaunchConfiguration().resolvedLaunchAttempts == 1)
        #expect(AppLaunchConfiguration(launchAttempts: 0).resolvedLaunchAttempts == 1)
        #expect(test.merging(AppLaunchConfiguration(policy: .perTestCase)).resolvedPolicy == .perTestCase)
    }

    @Test
    func `the transcript timestamps each entry`() {
        let transcript = Transcript()
        transcript.record("tap app.buttons[.save]")
        transcript.recordFailure("couldn't tap app.buttons[.save]")
        let lines = transcript.text.split(separator: "\n")
        #expect(lines.count == 2)
        #expect(lines[0].hasPrefix("+0.0") && lines[0].hasSuffix("s  tap app.buttons[.save]"))
        #expect(lines[1].hasSuffix("✗ couldn't tap app.buttons[.save]"))
    }

    @Test
    func `a process no debugger has isn't held`() {
        #expect(!DebuggerHolds.isPausedInDebugger(getpid()))
        #expect(!DebuggerHolds.isPausedInDebugger(999_999))
    }
}

private final class Locked<Value: Sendable>: @unchecked Sendable {

    private let lock = NSLock()
    private var value: Value

    init(_ value: Value) {
        self.value = value
    }

    func get() -> Value {
        lock.withLock { value }
    }

    func set(_ newValue: Value) {
        lock.withLock { value = newValue }
    }
}
#endif
