import Foundation
import Synchronization
import Testing

/// Runs a failing test case again, up to `attempts` times in all, and passes
/// if any attempt passes. Failures from attempts that were followed by another
/// are kept as warnings, so a flaky test stays visible in the results without
/// failing the run.
///
/// ```swift
/// @Test(.retrying(upTo: 3))
/// func syncsWithTheServer() async throws { … }
/// ```
///
/// Apply it to a suite to cover all of its tests. A trait that sets up a
/// target for each test case (a launched app, a started server) and conforms
/// to ``RetryingTrait`` runs the attempts itself, so each attempt gets a fresh
/// target. Otherwise only the test body runs again.
public struct RetryTrait: TestTrait, SuiteTrait, TestScoping {

    /// Attempts in all, the first included. At least 1.
    public var attempts: Int
    private let id = UUID()

    public var isRecursive: Bool {
        true
    }

    public init(attempts: Int) {
        self.attempts = max(1, attempts)
    }

    public func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        guard testCase != nil, test.innermostTrait(ofType: Self.self)?.id == id else {
            return nil
        }
        // A trait that owns per-test-case setup runs the attempts, around its setup.
        if test.traits.contains(where: { $0 is any RetryingTrait }) {
            return nil
        }
        return self
    }

    public func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        guard let testCase else {
            return try await function()
        }
        try await Retrying.run(attempts: attempts, test: test, testCase: testCase) { _ in
            try await function()
        }
    }
}

public extension Trait where Self == RetryTrait {

    /// Runs a failing test case again, up to `attempts` times in all (the
    /// first attempt included). Earlier attempts' failures become warnings.
    static func retrying(upTo attempts: Int) -> Self {
        RetryTrait(attempts: attempts)
    }
}

/// A trait that sets up a target per test case and honors ``RetryTrait`` by
/// running its attempts itself (with ``Retrying/run(attempts:test:testCase:_:)``),
/// setting up a fresh target for each.
public protocol RetryingTrait: Trait {}

public enum Retrying {

    /// How many attempts `test` gets: its innermost ``RetryTrait``'s, or
    /// `defaultAttempts` without one.
    public static func attempts(for test: Test, default defaultAttempts: Int = 1) -> Int {
        test.innermostTrait(ofType: RetryTrait.self)?.attempts ?? max(1, defaultAttempts)
    }

    /// Runs `body` (given the attempt number, from 1) until an attempt
    /// records no failures and throws nothing, at most `attempts` times.
    ///
    /// Failures recorded by an attempt that's followed by another are
    /// downgraded to warnings, with a comment saying which attempt they came
    /// from. An error it throws becomes a warning too. The last attempt
    /// reports as usual.
    public static func run(
        attempts: Int,
        test: Test,
        testCase: Test.Case,
        _ body: @Sendable (_ attempt: Int) async throws -> Void
    ) async throws {
        let attempts = max(1, attempts)
        for attempt in 1 ..< attempts {
            let failed = Mutex(false)
            let downgrade = IssueHandlingTrait.compactMapIssues { issue in
                guard issue.isFailure else {
                    return issue
                }
                failed.withLock { $0 = true }
                var warning = issue
                warning.severity = .warning
                warning.comments.append(Comment(rawValue: "Attempt \(attempt) of \(attempts) failed. Trying again."))
                return warning
            }
            do {
                try await downgrade.provideScope(for: test, testCase: testCase) {
                    try await body(attempt)
                }
            } catch {
                failed.withLock { $0 = true }
                // `#require` already recorded its issue (as a warning, above).
                if !(error is ExpectationFailedError) {
                    Issue.record(
                        Comment(rawValue: "Attempt \(attempt) of \(attempts) threw \(error) (trying again)"),
                        severity: .warning
                    )
                }
            }
            if !failed.withLock({ $0 }) {
                return
            }
            try Task.checkCancellation()
        }
        try await body(attempts)
    }
}
