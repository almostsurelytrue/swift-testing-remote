@_exported import BridgeCore
import Foundation
import Synchronization
import Testing

/// When to attach a diagnostic to a test.
public enum CapturePolicy: Sendable {

    case never
    case onFailure
    case always

    public func shouldCapture(testFailed: Bool) -> Bool {
        switch self {
        case .never: false
        case .onFailure: testFailed
        case .always: true
        }
    }
}

/// Runs test cases against external targets and reports what happened in
/// Swift Testing's terms. Traits that manage a target build on this.
public enum SessionScope {

    /// Runs `body` for `testCase` while watching the issues it records, then
    /// calls `finish` with whether the test failed (collect diagnostics and
    /// tear down there), whether `body` returned or threw. `finish` always runs
    /// to its end: when the test case is cancelled (its time limit passed,
    /// say), commands and waits in `finish` still work, and the test counts as
    /// failed.
    ///
    /// A thrown ``CallSiteError`` that has a call site is recorded as an issue
    /// at that line, like `#require`, and doesn't propagate: the test stops
    /// there with a failure that points at the test's own code. Other errors
    /// propagate as usual.
    public static func run(
        test: Test,
        testCase: Test.Case,
        performing body: @Sendable () async throws -> Void,
        finish: @escaping @Sendable (_ testFailed: Bool) async -> Void
    ) async throws {
        let failures = FailureObserver()
        do {
            try await failures.observe(test: test, testCase: testCase, performing: body)
        } catch let error as any CallSiteError where error.callSite != nil {
            record(error)
            await withoutCancellation { await finish(true) }
            return
        } catch {
            await withoutCancellation { await finish(true) }
            throw error
        }
        let testFailed = failures.testFailed || Task.isCancelled
        await withoutCancellation { await finish(testFailed) }
    }

    /// Records `error` as an issue at its call site (or at `fallback`).
    public static func record(_ error: any CallSiteError, fallback: SourceLocation = #_sourceLocation) {
        Issue.record(Comment(rawValue: error.description), sourceLocation: error.callSite.map(SourceLocation.init) ?? fallback)
    }
}

public extension Test {

    /// This test's traits of type `T`, outermost first: traits inherited from
    /// enclosing suites come before the test's own.
    func traits<T: Trait>(ofType type: T.Type) -> [T] {
        traits.compactMap { $0 as? T }
    }

    /// The innermost trait of type `T`: the test's own if it has one,
    /// otherwise the nearest suite's. Traits that set up a target per test case
    /// let only this one provide the scope, so a test's trait can override or
    /// layer onto its suite's without setting up the target twice.
    func innermostTrait<T: Trait>(ofType type: T.Type) -> T? {
        traits.last { $0 is T } as? T
    }
}

public extension SourceLocation {

    init(_ callSite: CallSite) {
        self.init(fileID: callSite.fileID, filePath: callSite.filePath, line: callSite.line, column: callSite.column)
    }
}

/// Watches the issues recorded while a test case runs.
private final class FailureObserver: Sendable {

    private let didFail = Mutex(false)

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

// MARK: Eventually

/// Expects `condition` to become true within `timeout`, polling it. Time the
/// target spends held in a debugger (`holds`) doesn't count. Records an issue
/// at the caller if it never does, and returns whether it did.
@discardableResult
public func expectEventually(
    _ comment: Comment? = nil,
    timeout: Duration = .seconds(5),
    every interval: Duration = .milliseconds(100),
    holds gate: HoldGate? = nil,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async throws -> Bool
) async -> Bool {
    let outcome = await evaluateEventually(timeout: timeout, every: interval, holds: gate, condition)
    if !outcome.met {
        Issue.record(failureComment(comment, timeout: timeout, lastError: outcome.lastError), sourceLocation: sourceLocation)
    }
    return outcome.met
}

/// Like ``expectEventually(_:timeout:every:holds:sourceLocation:_:)``, but
/// throws when the condition isn't met, ending the test like `#require`.
public func requireEventually(
    _ comment: Comment? = nil,
    timeout: Duration = .seconds(5),
    every interval: Duration = .milliseconds(100),
    holds gate: HoldGate? = nil,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: () async throws -> Bool
) async throws {
    let outcome = await evaluateEventually(timeout: timeout, every: interval, holds: gate, condition)
    try #require(outcome.met, failureComment(comment, timeout: timeout, lastError: outcome.lastError), sourceLocation: sourceLocation)
}

/// Waits for `value` to return something (not `nil`) within `timeout`,
/// polling it, and returns it. Time the target spends held in a debugger
/// (`holds`) doesn't count. Records an issue at the caller and returns `nil`
/// if it never does.
@discardableResult
public func expectEventually<Value>(
    _ comment: Comment? = nil,
    timeout: Duration = .seconds(5),
    every interval: Duration = .milliseconds(100),
    holds gate: HoldGate? = nil,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ value: () async throws -> Value?
) async -> Value? {
    let outcome = await evaluateEventually(timeout: timeout, every: interval, holds: gate, value)
    if outcome.value == nil {
        Issue.record(failureComment(comment, timeout: timeout, lastError: outcome.lastError), sourceLocation: sourceLocation)
    }
    return outcome.value
}

/// Like the value-returning `expectEventually`, but throws when no value
/// arrives, ending the test like `#require`.
///
/// ```swift
/// let session = try await requireEventually("A session is issued") { try await kv.get("session") }
/// ```
public func requireEventually<Value>(
    _ comment: Comment? = nil,
    timeout: Duration = .seconds(5),
    every interval: Duration = .milliseconds(100),
    holds gate: HoldGate? = nil,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ value: () async throws -> Value?
) async throws -> Value {
    let outcome = await evaluateEventually(timeout: timeout, every: interval, holds: gate, value)
    return try #require(outcome.value, failureComment(comment, timeout: timeout, lastError: outcome.lastError), sourceLocation: sourceLocation)
}

private func evaluateEventually<Value>(
    timeout: Duration,
    every interval: Duration,
    holds gate: HoldGate?,
    _ value: () async throws -> Value?
) async -> (value: Value?, lastError: (any Error)?) {
    var lastError: (any Error)?
    let result = await (try? Polling.until(timeout, every: interval, holds: gate) { () -> Value? in
        try await gate?.waitWhilePaused()
        do {
            lastError = nil
            return try await value()
        } catch {
            lastError = error
            return nil
        }
    }) ?? nil
    return (result, lastError)
}

private func evaluateEventually(
    timeout: Duration,
    every interval: Duration,
    holds gate: HoldGate?,
    _ condition: () async throws -> Bool
) async -> (met: Bool, lastError: (any Error)?) {
    var lastError: (any Error)?
    let met = await (try? Polling.until(timeout, every: interval, holds: gate) { () -> Bool? in
        try await gate?.waitWhilePaused()
        do {
            lastError = nil
            return try await condition() ? true : nil
        } catch {
            lastError = error
            return nil
        }
    }) != nil
    return (met, lastError)
}

private func failureComment(_ comment: Comment?, timeout: Duration, lastError: (any Error)?) -> Comment {
    var text = Task.isCancelled
        ? "Condition wasn't met before the test was cancelled."
        : "Condition wasn't met within \(timeout)."
    if let lastError {
        text += " Last error: \(lastError)"
    }
    if let comment {
        text = "\(comment.rawValue) — \(text)"
    }
    return Comment(rawValue: text)
}
