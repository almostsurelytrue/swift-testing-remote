#if canImport(UIKit)
import Foundation

/// When to capture a diagnostic attachment as a test case ends.
public enum CapturePolicy: Sendable, Equatable {

    case never
    case onFailure
    case always

    func shouldCapture(testFailed: Bool) -> Bool {
        switch self {
        case .never: false
        case .onFailure: testFailed
        case .always: true
        }
    }
}

/// When `.launchesApp` launches the app.
public enum LaunchPolicy: Sendable, Equatable {

    /// A fresh launch for every test case (the default).
    case perTestCase
    /// One launch for a whole suite: a test case that passes leaves the app
    /// running for the suite's next test case, which skips launching (most
    /// of a short test's time) if the app is still in front and is to be
    /// launched the same way (same app, arguments, and environment).
    /// Otherwise the next test case relaunches it. The suite holds the
    /// simulator for its whole run, so other suites' tests don't interleave.
    /// A test starts wherever the previous one left the app, so it should
    /// navigate to what it needs (a deep link works well). Tests that reset
    /// authorization always launch afresh.
    case perSuite
}

/// How to launch the app under test and what to collect when a test ends.
///
/// Every setting is optional so configurations can be layered: a test's
/// `.launchesApp(...)` trait is merged on top of its suite's (see ``merging(_:)``).
public struct AppLaunchConfiguration: Sendable {

    static let defaultTimeout: Duration = .seconds(5)

    /// The app to launch. `nil` means the UI-test target's app (`TEST_TARGET_NAME`).
    public var bundleIdentifier: String?
    public var arguments: [String]
    public var environment: [String: String]
    /// How long element actions and waits poll before failing.
    public var timeout: Duration?
    /// When to attach a `final-state` screenshot. Defaults to `.onFailure`.
    public var screenshot: CapturePolicy?
    /// When to attach the app's accessibility hierarchy. Defaults to `.onFailure`.
    public var hierarchy: CapturePolicy?
    /// The device orientation to launch in. Put back when the test case ends.
    public var orientation: Device.Orientation?
    /// Light or Dark Mode to launch in. Put back when the test case ends.
    public var appearance: Device.Appearance?
    /// Permissions to reset before launching, so the app is asked again.
    public var resettingAuthorization: [ProtectedResource]
    /// Fresh launch per test case (the default) or one per suite.
    public var policy: LaunchPolicy?
    /// When to attach `transcript.txt`, every action the test performed.
    /// Defaults to `.onFailure`.
    public var transcript: CapturePolicy?
    /// Turn VoiceOver on before launching, and off again when the test case
    /// ends (iOS 27 and later).
    public var voiceOver: Bool?
    /// How many times to launch the app, at most, if it doesn't come to the
    /// front. Defaults to 1. Failed launches that are followed by another are
    /// recorded as warnings.
    public var launchAttempts: Int?

    var resolvedTimeout: Duration {
        timeout ?? Self.defaultTimeout
    }

    var resolvedScreenshot: CapturePolicy {
        screenshot ?? .onFailure
    }

    var resolvedHierarchy: CapturePolicy {
        hierarchy ?? .onFailure
    }

    var resolvedPolicy: LaunchPolicy {
        policy ?? .perTestCase
    }

    var resolvedTranscript: CapturePolicy {
        transcript ?? .onFailure
    }

    var resolvedLaunchAttempts: Int {
        max(1, launchAttempts ?? 1)
    }

    public init(
        bundleIdentifier: String? = nil,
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
    ) {
        self.bundleIdentifier = bundleIdentifier
        self.arguments = arguments
        self.environment = environment
        self.timeout = timeout
        self.screenshot = screenshot
        self.hierarchy = hierarchy
        self.orientation = orientation
        self.appearance = appearance
        self.resettingAuthorization = resettingAuthorization
        self.policy = policy
        self.transcript = transcript
        self.voiceOver = voiceOver
        self.launchAttempts = launchAttempts
    }

    /// Layers `inner` (for example, a test's configuration) over `self` (its suite's).
    ///
    /// Arguments are appended, environment entries from `inner` win, resources
    /// to reset are combined, and any other setting `inner` specifies replaces
    /// the one from `self`.
    public func merging(_ inner: Self) -> Self {
        Self(
            bundleIdentifier: inner.bundleIdentifier ?? bundleIdentifier,
            arguments: arguments + inner.arguments,
            environment: environment.merging(inner.environment) { _, inner in inner },
            timeout: inner.timeout ?? timeout,
            screenshot: inner.screenshot ?? screenshot,
            hierarchy: inner.hierarchy ?? hierarchy,
            orientation: inner.orientation ?? orientation,
            appearance: inner.appearance ?? appearance,
            resettingAuthorization: resettingAuthorization + inner.resettingAuthorization.filter { !resettingAuthorization.contains($0) },
            policy: inner.policy ?? policy,
            transcript: inner.transcript ?? transcript,
            voiceOver: inner.voiceOver ?? voiceOver,
            launchAttempts: inner.launchAttempts ?? launchAttempts
        )
    }
}
#endif
