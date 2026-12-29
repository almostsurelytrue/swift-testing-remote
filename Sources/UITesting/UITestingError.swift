#if canImport(UIKit)
/// Errors thrown by UITesting outside of element interactions. (Element
/// interactions report failures as issues at the caller's source location and
/// throw `ExpectationFailedError`, like `#require`.)
public enum UITestingError: Error, CustomStringConvertible {

    /// `.launchesApp` was used outside a UI-test bundle.
    case notInUITestRunner
    /// The app was not in the foreground after it launched.
    case launchFailed(bundleIdentifier: String?, state: AppState)
    /// `.launchesApp(voiceOver: true)` needs iOS 27 and Xcode 27.
    case voiceOverUnavailable

    public var description: String {
        switch self {
        case .notInUITestRunner:
            "Apps can only be launched from a UI-test bundle (a target of type bundle.ui-testing). This process is not a UI-test runner, and launching from it would crash it."
        case let .launchFailed(bundleIdentifier, state):
            "\(bundleIdentifier ?? "The target app") was \(state) after launch instead of running in the foreground."
        case .voiceOverUnavailable:
            "VoiceOver can be controlled only on iOS 27 or later, with Xcode 27 or later."
        }
    }
}
#endif
