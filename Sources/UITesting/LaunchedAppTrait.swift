#if canImport(UIKit)
import Foundation
import Testing

/// Launches a fresh copy of the app for every test case and makes it available
/// as ``LaunchedApp/current``.
///
/// Apply it to a suite, a test, or both. When both carry the trait, their
/// configurations are merged and the app still launches only once per test case.
/// Tests under this trait never run concurrently with each other, and test cases
/// across all suites that use it are serialized process-wide, because they all
/// drive the same simulator. With `policy: .perSuite`, a suite's test cases
/// share one launch (see ``LaunchPolicy``).
public struct LaunchedAppTrait: TestTrait, SuiteTrait, TestScoping {

    public var configuration: AppLaunchConfiguration

    /// Distinguishes this trait value from other `.launchesApp` traits that a
    /// test inherits from its suites.
    private let id = UUID()

    public var isRecursive: Bool {
        true
    }

    public init(configuration: AppLaunchConfiguration) {
        self.configuration = configuration
    }

    public func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        // Inherited suite traits come before a test's own traits, so the last
        // `.launchesApp` trait is the innermost one. It owns the scope and merges
        // the others.
        let innermost = test.traits.last { $0 is Self } as? Self
        return innermost?.id == id ? self : nil
    }

    public func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        let configuration = test.traits
            .compactMap { ($0 as? Self)?.configuration }
            .reduce(AppLaunchConfiguration()) { $0.merging($1) }
        guard let testCase else {
            // A suite, or a parameterized test function: its children all drive the
            // same app, so run them one at a time.
            if test.isSuite, configuration.resolvedPolicy == .perSuite, UIAutomationEnvironment.isUITestRunner {
                // The suite keeps the simulator, and its app, until it ends.
                try await SuiteLaunch.run {
                    try await ParallelizationTrait.serialized.provideScope(for: test, testCase: nil, performing: function)
                }
            } else {
                try await ParallelizationTrait.serialized.provideScope(for: test, testCase: nil, performing: function)
            }
            return
        }
        try await AppSession.run(configuration, for: test, testCase: testCase, performing: function)
    }
}

public extension Trait where Self == LaunchedAppTrait {

    /// Launches the app before each test case and terminates it afterwards.
    ///
    /// - Parameters:
    ///   - bundleIdentifier: The app to launch. `nil` launches the UI-test target's app.
    ///   - arguments: Launch arguments, appended to those of enclosing suites.
    ///   - environment: Launch environment, overriding entries from enclosing suites.
    ///   - timeout: How long element actions and waits poll. Defaults to 5 seconds.
    ///   - screenshot: When to attach a `final-state` screenshot. Defaults to `.onFailure`.
    ///   - hierarchy: When to attach the accessibility hierarchy. Defaults to `.onFailure`.
    ///   - orientation: The device orientation to launch in, put back afterwards.
    ///   - appearance: Light or Dark Mode to launch in, put back afterwards.
    ///   - resettingAuthorization: Permissions to reset before launching, so
    ///     the app is asked again.
    ///   - policy: `.perSuite` shares one launch across a suite's test cases.
    ///   - transcript: When to attach `transcript.txt`. Defaults to `.onFailure`.
    ///   - voiceOver: Turn VoiceOver on for the test case (iOS 27 and later).
    ///   - launchAttempts: How many times to launch the app, at most, if it
    ///     doesn't come to the front. Defaults to 1.
    static func launchesApp(
        _ bundleIdentifier: String? = nil,
        arguments: [String] = [],
        environment: [String: String] = [:],
        timeout: Duration? = nil,
        screenshot: CapturePolicy? = nil,
        hierarchy: CapturePolicy? = nil,
        orientation: Device.Orientation? = nil,
        appearance: Device.Appearance? = nil,
        resettingAuthorization: [ProtectedResource] = [],
        policy: LaunchPolicy? = nil,
        transcript: CapturePolicy? = nil,
        voiceOver: Bool? = nil,
        launchAttempts: Int? = nil
    ) -> Self {
        LaunchedAppTrait(configuration: AppLaunchConfiguration(
            bundleIdentifier: bundleIdentifier,
            arguments: arguments,
            environment: environment,
            timeout: timeout,
            screenshot: screenshot,
            hierarchy: hierarchy,
            orientation: orientation,
            appearance: appearance,
            resettingAuthorization: resettingAuthorization,
            policy: policy,
            transcript: transcript,
            voiceOver: voiceOver,
            launchAttempts: launchAttempts
        ))
    }

    static func launchesApp(_ configuration: AppLaunchConfiguration) -> Self {
        LaunchedAppTrait(configuration: configuration)
    }
}
#endif
