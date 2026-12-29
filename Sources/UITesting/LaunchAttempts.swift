#if canImport(UIKit)
import Foundation
import os
import Testing

/// How one launch of the app went.
struct LaunchResult: Sendable {

    var state: AppState
    /// From the launch until the app was in front, or until the wait for that ended.
    var duration: Duration

    var isInFront: Bool {
        state == .runningForeground
    }
}

/// Launches the app again when it doesn't come to the front (see `.launchesApp(launchAttempts:)`).
enum LaunchAttempts {

    /// Calls `launch` until the app is in front and nothing failed, at most
    /// `attempts` times, and returns how the last launch went.
    ///
    /// Failures recorded by a launch that's followed by another become
    /// warnings, so an unreliable launch stays visible without failing the
    /// test. The last launch reports as usual, and the caller decides what an
    /// app that still isn't in front means.
    @MainActor
    static func run(
        _ attempts: Int,
        for test: Test?,
        testCase: Test.Case?,
        sourceLocation: SourceLocation,
        _ launch: @escaping @MainActor @Sendable () async throws -> LaunchResult
    ) async throws -> LaunchResult {
        // Without a test, there's nothing to record warnings on.
        guard let test, attempts > 1 else {
            return try await launch()
        }
        for attempt in 1 ..< attempts {
            let notice = "Launch \(attempt) of \(attempts) failed. Launching again."
            let didFail = OSAllocatedUnfairLock(initialState: false)
            let result = OSAllocatedUnfairLock<LaunchResult?>(initialState: nil)
            let downgrade = IssueHandlingTrait.compactMapIssues { issue in
                guard issue.isFailure else {
                    return issue
                }
                didFail.withLock { $0 = true }
                var warning = issue
                warning.severity = .warning
                warning.comments.append(Comment(rawValue: notice))
                return warning
            }
            try await downgrade.provideScope(for: test, testCase: testCase) {
                let launched = try await launch()
                result.withLock { $0 = launched }
            }
            if let result = result.withLock({ $0 }) {
                if result.isInFront, !didFail.withLock({ $0 }) {
                    return result
                }
                if !result.isInFront {
                    Issue.record(
                        Comment(rawValue: "The app was \(result.state) after launch. \(notice)"),
                        severity: .warning,
                        sourceLocation: sourceLocation
                    )
                }
            }
            try Task.checkCancellation()
        }
        return try await launch()
    }
}
#endif
