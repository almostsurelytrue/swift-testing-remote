import Foundation
import Testing
import TestingBridge

struct TargetFailure: CallSiteError {

    var callSite: CallSite?
    var description: String {
        "The target didn't respond"
    }
}

struct SessionScopeTests {

    @Test
    func `call site errors are recorded at their line`() async throws {
        let failedLine = #line + 4
        let outcome = Locked<Bool?>(nil)
        try await withKnownIssue {
            try await SessionScope.run(test: .current!, testCase: .current!) {
                throw TargetFailure(callSite: CallSite())
            } finish: { testFailed in
                outcome.value = testFailed
            }
        } matching: { issue in
            issue.sourceLocation?.line == failedLine && issue.comments.first?.rawValue == "The target didn't respond"
        }
        #expect(outcome.value == true, "finish runs and sees the failure")
    }

    @Test
    func `passing bodies finish as passed`() async throws {
        let outcome = Locked<Bool?>(nil)
        try await SessionScope.run(test: #require(.current), testCase: #require(.current)) {} finish: { outcome.value = $0 }
        #expect(outcome.value == false)
    }
}

struct CancelledSessionTests {

    /// What a test's time limit does: it cancels the task the test case runs in.
    @Test(.timeLimit(.minutes(1)))
    func `teardown still works after the test case is cancelled`() async throws {
        let test = try #require(Test.current)
        let testCase = try #require(Test.Case.current)
        let output = Locked<String?>(nil)
        let outcome = Locked<Bool?>(nil)
        let task = Task {
            try await SessionScope.run(test: test, testCase: testCase) {
                try await Task.sleep(for: .seconds(30))
            } finish: { testFailed in
                outcome.value = testFailed
                output.value = try? await Command.run("/bin/echo", ["torn down"]).output
            }
        }
        try await Task.sleep(for: .milliseconds(50))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(outcome.value == true)
        #expect(output.value == "torn down\n")
    }

    @Test
    func `a cancelled wait says so`() async throws {
        await withKnownIssue {
            await Task {
                withUnsafeCurrentTask { $0?.cancel() }
                await expectEventually("Loaded", timeout: .seconds(5)) { false }
            }.value
        } matching: { issue in
            issue.comments.first?.rawValue == "Loaded — Condition wasn't met before the test was cancelled."
        }
    }
}

struct EventuallyTests {

    @Test
    func `passes once the condition holds`() async throws {
        let start = ContinuousClock.now
        try await requireEventually(timeout: .seconds(2)) { ContinuousClock.now - start > .milliseconds(150) }
    }

    @Test
    func `records an issue at the caller when it never holds`() async {
        let line = #line + 2
        await withKnownIssue {
            await expectEventually("Count reaches 5", timeout: .milliseconds(150)) { false }
        } matching: { issue in
            issue.sourceLocation?.line == line && issue.comments.first?.rawValue.hasPrefix("Count reaches 5") == true
        }
    }

    @Test
    func `reports the last error`() async throws {
        struct Unreachable: Error {}
        try await withKnownIssue {
            try await requireEventually(timeout: .milliseconds(100)) { throw Unreachable() }
        } matching: { issue in
            issue.comments.contains { $0.rawValue.contains("Last error: Unreachable()") }
        }
    }

    @Test
    func `returns the value it waited for`() async throws {
        let start = ContinuousClock.now
        let value = try await requireEventually(timeout: .seconds(2)) { () -> String? in
            ContinuousClock.now - start > .milliseconds(100) ? "ready" : nil
        }
        #expect(value == "ready")
    }

    @Test
    func `records an issue when no value arrives`() async {
        let line = #line + 2
        await withKnownIssue {
            let value: Int? = await expectEventually("A value", timeout: .milliseconds(100)) { () -> Int? in nil }
            #expect(value == nil)
        } matching: { issue in
            issue.sourceLocation?.line == line
        }
    }
}

struct TraitLookupTests {

    @Test(.tags(.example))
    func `finds the innermost trait`() throws {
        let test = try #require(Test.current)
        #expect(test.traits(ofType: Tag.List.self).count == 1)
        #expect(test.innermostTrait(ofType: Tag.List.self) != nil)
        #expect(test.innermostTrait(ofType: ConditionTrait.self) == nil)
    }
}

extension Tag {

    @Tag static var example: Self
}

struct RetryTests {

    /// Collects every issue recorded in `body`, passing failures on and
    /// keeping warnings out of the run's output.
    private func issues(suppressingFailures: Bool = false, in body: @Sendable () async throws -> Void) async throws -> [Issue] {
        let seen = Locked<[Issue]>([])
        let collect = IssueHandlingTrait.compactMapIssues { issue in
            seen.withLock { $0.append(issue) }
            return issue.isFailure && !suppressingFailures ? issue : nil
        }
        try await collect.provideScope(for: #require(Test.current), testCase: Test.Case.current, performing: body)
        return seen.value
    }

    @Test
    func `passes when a later attempt passes, keeping earlier failures as warnings`() async throws {
        let attempts = Locked(0)
        let recorded = try await issues {
            try await Retrying.run(attempts: 3, test: #require(.current), testCase: #require(.current)) { attempt in
                attempts.withLock { $0 += 1 }
                #expect(attempt == 3, "fails until the third attempt")
            }
        }
        #expect(attempts.value == 3)
        #expect(recorded.count == 2)
        #expect(recorded.allSatisfy { $0.severity == .warning && !$0.isFailure })
        #expect(recorded.first?.comments.contains { $0.rawValue == "Attempt 1 of 3 failed. Trying again." } == true)
    }

    @Test
    func `stops at the first passing attempt`() async throws {
        let attempts = Locked(0)
        try await Retrying.run(attempts: 5, test: #require(.current), testCase: #require(.current)) { _ in
            attempts.withLock { $0 += 1 }
        }
        #expect(attempts.value == 1)
    }

    @Test
    func `the last attempt's failure is reported`() async throws {
        // Suppressed here once seen, so this test passes. (Inside `withKnownIssue`,
        // an attempt's issue is known, not a failure, so it wouldn't be retried.)
        let recorded = try await issues(suppressingFailures: true) {
            try await Retrying.run(attempts: 2, test: #require(.current), testCase: #require(.current)) { _ in
                Issue.record("always")
            }
        }
        #expect(recorded.map(\.severity) == [.warning, .error], "attempt 1 downgraded, attempt 2 reported")
        #expect(recorded.last?.isFailure == true)
    }

    @Test
    func `an error thrown by an earlier attempt becomes a warning`() async throws {
        struct Flake: Error {}
        let attempts = Locked(0)
        let recorded = try await issues {
            try await Retrying.run(attempts: 2, test: #require(.current), testCase: #require(.current)) { _ in
                if attempts.withLock({ $0 += 1; return $0 }) == 1 {
                    throw Flake()
                }
            }
        }
        #expect(attempts.value == 2)
        #expect(recorded.count == 1)
        #expect(recorded.first?.severity == .warning)
        #expect(recorded.first?.comments.first?.rawValue.contains("Attempt 1 of 2 threw Flake()") == true)
    }

    private static let flakyRuns = Locked(0)

    @Test(.retrying(upTo: 2))
    func `the trait reruns a failing test`() {
        let run = Self.flakyRuns.withLock { $0 += 1; return $0 }
        // Fails the first time (a warning, since another attempt follows).
        #expect(run >= 2, "flaky on purpose: fails on the first attempt")
    }
}
