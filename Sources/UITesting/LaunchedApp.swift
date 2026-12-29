#if canImport(UIKit)
import Foundation
import Testing
import UIKit
import XCUIAutomation

/// The app launched for the current test case by `.launchesApp(...)`.
///
///     @MainActor
///     @Suite(.launchesApp())
///     struct CounterTests {
///       let app = LaunchedApp.current
///
///       @Test func increments() async throws {
///         try await app.buttons[.incrementButton].tap()
///         try await app.staticTexts[.countLabel].wait(until: .label("Count: 1"))
///       }
///     }
///
/// Other apps on the device are ``springboard`` (the Home Screen and system
/// alerts) and ``installed(_:)``. The raw application is ``xcuiApplication``.
@MainActor
public struct LaunchedApp: ElementQueryProviding {

    static let springboardIdentifier = "com.apple.springboard"

    /// The app launched for the current test case.
    ///
    /// When the test has no `.launchesApp(...)` trait, this records an issue and
    /// returns an app that was never launched.
    public static var current: LaunchedApp {
        current(sourceLocation: #_sourceLocation)
    }

    /// SpringBoard: the Home Screen, and the system alerts it shows, such as
    /// permission prompts.
    public static var springboard: LaunchedApp {
        LaunchedApp(XCUIApplication(bundleIdentifier: springboardIdentifier), session: nil, name: "LaunchedApp.springboard")
    }

    /// The underlying application. Using its members takes `import XCUIAutomation`.
    /// Nothing in UITesting needs it.
    public let xcuiApplication: XCUIApplication
    private let session: AppSession?
    /// How failure messages name this app: `app`, `LaunchedApp.springboard`, ….
    private let name: String

    /// The app itself as an element, for gestures on the whole window.
    public var element: AppElement {
        AppElement(xcuiApplication, context: context)
    }

    // MARK: State

    public var state: AppState {
        AppState(xcuiApplication.state)
    }

    /// The arguments the app was launched with: its `.launchesApp` traits', layered.
    public var launchArguments: [String] {
        xcuiApplication.launchArguments
    }

    /// The environment the app was launched with: its `.launchesApp` traits', layered.
    public var launchEnvironment: [String: String] {
        xcuiApplication.launchEnvironment
    }

    // MARK: Diagnostics

    /// The app's accessibility hierarchy, as XCUI prints it.
    public var hierarchy: String {
        xcuiApplication.debugDescription
    }

    /// Every action this test case performed so far, with timing: what
    /// `transcript.txt` holds when a test fails. Empty for apps the trait
    /// didn't launch.
    public var transcript: String {
        session?.transcript.text ?? ""
    }

    /// How long this test case's launch took, until XCUI saw the app idle in
    /// the foreground, or `nil` if it reused its suite's launch (`.perSuite`) or
    /// the trait didn't launch it. See also ``measureLaunch(iterations:until:sourceLocation:)``.
    public var launchDuration: Duration? {
        session?.launchDuration
    }

    var context: ElementContext {
        ElementContext(root: xcuiApplication, path: name)
    }

    private init(_ application: XCUIApplication, session: AppSession?, name: String = "app") {
        self.xcuiApplication = application
        self.session = session
        self.name = name
    }

    public static func current(sourceLocation: SourceLocation) -> LaunchedApp {
        if let session = AppSession.current {
            return LaunchedApp(session.app, session: session)
        }
        Issue.record(
            "No app is running for this test. Add `.launchesApp()` to the test or its suite.",
            sourceLocation: sourceLocation
        )
        return LaunchedApp(XCUIApplication(), session: nil)
    }

    /// Another app on the device, by bundle identifier. It isn't launched. Use
    /// ``activate()`` to bring it to the foreground.
    public static func installed(_ bundleIdentifier: String) -> LaunchedApp {
        LaunchedApp(
            XCUIApplication(bundleIdentifier: bundleIdentifier),
            session: nil,
            name: "LaunchedApp.installed(\"\(bundleIdentifier)\")"
        )
    }

    public func _descendants(matching type: ElementType, named name: String) -> AppQuery {
        AppQuery(xcuiApplication.descendants(matching: type.xcui), context: context.appending(".\(name)", elementType: type))
    }

    /// The element of any type whose `identifier` is `id`.
    public subscript(_ id: AccessibilityID) -> AppElement {
        AppElement(xcuiApplication, context: context)[id]
    }

    /// Terminates the app and launches it again, layering `arguments` and
    /// `environment` over the current launch configuration the same way a test's
    /// `.launchesApp` trait layers over its suite's. If the app doesn't come to
    /// the front, launches it again as often as the trait's `launchAttempts` allows.
    public func relaunch(
        arguments: [String] = [],
        environment: [String: String] = [:],
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        xcuiApplication.terminate()
        xcuiApplication.launchArguments += arguments
        xcuiApplication.launchEnvironment.merge(environment) { _, new in new }
        let app = xcuiApplication, name = name, timeout = context.resolvedTimeout
        let launched = try await LaunchAttempts.run(
            session?.configuration.resolvedLaunchAttempts ?? 1,
            for: Test.current,
            testCase: Test.Case.current,
            sourceLocation: sourceLocation
        ) {
            let result = try await LaunchGeneration.launch(app, toFrontWithin: timeout)
            Transcript.current?.record("relaunch \(name) (\(result.duration.shortDescription))")
            return result
        }
        let isInFront = launched.isInFront
        let message = isInFront ? "" : "\(name) was \(launched.state) after relaunching instead of running in the foreground."
        if !isInFront {
            Transcript.current?.recordFailure(message)
        }
        try #require(isInFront, Comment(rawValue: message), sourceLocation: sourceLocation)
    }

    public func terminate() {
        Transcript.current?.record("terminate \(name)")
        xcuiApplication.terminate()
    }

    /// Brings the app to the foreground, launching it if needed.
    public func activate() {
        Transcript.current?.record("activate \(name)")
        xcuiApplication.activate()
    }

    /// Opens `url` in the app, for testing deep links.
    public func open(_ url: URL) {
        Transcript.current?.record("open \(url.absoluteString) in \(name)")
        xcuiApplication.open(url)
    }

    /// Waits until the app reaches one of `states`. On timeout, records an
    /// issue at the caller and throws, like `#require`.
    ///
    ///     try await app.wait(for: .runningBackground, .runningBackgroundSuspended)
    public func wait(
        for states: AppState...,
        timeout: Duration? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let timeout = timeout ?? context.resolvedTimeout
        let wanted = states.map(\.description).joined(separator: " or ")
        Transcript.current?.record("wait for \(name) to be \(wanted)")
        let appReachedState = try await poll(for: timeout) { states.contains(self.state) }
        if !appReachedState {
            Transcript.current?.recordFailure("\(name) was not \(wanted) within \(timeout). It is \(state)")
        }
        try #require(
            appReachedState,
            Comment(
                rawValue: "\(name) was not \(states.map(\.description).joined(separator: " or ")) within \(timeout). It is \(self.state)."
            ),
            sourceLocation: sourceLocation
        )
    }

    // MARK: System alerts

    /// Taps `button` on the alert that's showing, and waits for it to go away.
    /// Looks in SpringBoard, which shows system alerts such as permission
    /// prompts, and in the app itself. Waits up to `timeout` for an alert to
    /// appear. Returns the alert's title.
    ///
    ///     try await app.buttons[.enableMicrophone].tap()
    ///     try await app.handleSystemAlert(tapping: "Allow")
    ///
    /// (XCTest's `addUIInterruptionMonitor` isn't available to Swift Testing
    /// tests.)
    @discardableResult
    public func handleSystemAlert(
        tapping button: String,
        timeout: Duration? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> String {
        let timeout = timeout ?? context.resolvedTimeout
        Transcript.current?.record("handle system alert, tapping \"\(button)\"")
        let roots = [XCUIApplication(bundleIdentifier: Self.springboardIdentifier), xcuiApplication]
        var alert: XCUIElement?
        let appeared = try await poll(for: timeout) {
            alert = roots.lazy.map(\.alerts.firstMatch).first { $0.exists }
            return alert != nil
        }
        if !appeared {
            Transcript.current?.recordFailure("no alert appeared within \(timeout)")
        }
        try #require(
            appeared,
            Comment(rawValue: "No alert appeared within \(timeout) to tap \"\(button)\" on."),
            sourceLocation: sourceLocation
        )
        let title = (try? alert!.snapshot())?.label ?? ""
        // iOS can list each of an alert's buttons twice, so a plain
        // `buttons[button]` query matches two elements and is never hittable.
        let matches = alert!.buttons.matching(NSPredicate(format: "label == %@ OR identifier == %@", button, button))
        var target = matches.firstMatch
        let hasButton = try await poll(for: min(timeout, .seconds(2))) {
            guard let hittable = matches.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) else {
                return false
            }
            target = hittable
            return true
        }
        if !hasButton {
            let buttons = alert!.buttons.allElementsBoundByIndex.compactMap { (try? $0.snapshot())?.label }
            try #require(
                hasButton,
                Comment(
                    rawValue: "The alert \"\(title)\" has no \"\(button)\" button. Its buttons: \(buttons.map { "\"\($0)\"" }.joined(separator: ", "))."
                ),
                sourceLocation: sourceLocation
            )
        }
        target.tap()
        let dismissed = try await poll(for: timeout) { !alert!.exists }
        try #require(
            dismissed,
            Comment(rawValue: "The alert \"\(title)\" was still showing \(timeout) after tapping \"\(button)\"."),
            sourceLocation: sourceLocation
        )
        return title
    }

    public func attachScreenshot(named name: String = "screenshot", sourceLocation: SourceLocation = #_sourceLocation) {
        Attachment.record(xcuiApplication.screenshot().image, named: name, sourceLocation: sourceLocation)
    }

    public func attachHierarchy(
        named name: String = "accessibility-hierarchy.txt",
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        Attachment.record(hierarchy, named: name, sourceLocation: sourceLocation)
    }
}

// MARK: Launch metrics

/// How long a series of launches took, from ``LaunchedApp/measureLaunch(iterations:until:sourceLocation:)``:
/// the Swift Testing counterpart of XCTest's `XCTApplicationLaunchMetric`.
public struct LaunchMeasurement: Sendable, Hashable, CustomStringConvertible {

    /// Each launch, in order.
    public var durations: [Duration]

    public init(durations: [Duration]) {
        self.durations = durations
    }

    public var minimum: Duration {
        durations.min() ?? .zero
    }

    public var maximum: Duration {
        durations.max() ?? .zero
    }

    public var mean: Duration {
        durations.isEmpty ? .zero : durations.reduce(.zero, +) / durations.count
    }

    /// The middle launch (the mean of the middle two for an even count),
    /// which one slow launch doesn't move.
    public var median: Duration {
        let sorted = durations.sorted()
        guard !sorted.isEmpty else {
            return .zero
        }
        let middle = sorted.count / 2
        return sorted.count.isMultiple(of: 2) ? (sorted[middle - 1] + sorted[middle]) / 2 : sorted[middle]
    }

    public var description: String {
        "\(durations.count) launches: median \(median.shortDescription), mean \(mean.shortDescription), "
            + "min \(minimum.shortDescription), max \(maximum.shortDescription) ("
            + durations.map(\.shortDescription).joined(separator: ", ") + ")"
    }
}

public extension LaunchedApp {

    /// Terminates and relaunches the app `iterations` times, with the
    /// arguments and environment it has now, and measures each launch: until
    /// XCUI sees it idle in the foreground, or, with `ready`, until that
    /// element exists (time to first meaningful content). Attaches the
    /// results as `launch-metrics.txt`. The app is left running from the last
    /// launch, so the test can go on.
    ///
    ///     let launches = try await app.measureLaunch(iterations: 5, until: app.staticTexts[.title])
    ///     #expect(launches.median < .seconds(2))
    @discardableResult
    func measureLaunch(
        iterations: Int = 5,
        until ready: AppElement? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> LaunchMeasurement {
        let clock = ContinuousClock()
        var durations: [Duration] = []
        for iteration in 1 ... max(1, iterations) {
            xcuiApplication.terminate()
            let start = clock.now
            _ = LaunchGeneration.launch(xcuiApplication)
            if let ready {
                let timeout = ready.context.resolvedTimeout
                let appeared = try await poll(for: timeout, every: .milliseconds(10)) { ready.xcuiElement.exists }
                try #require(
                    appeared,
                    Comment(rawValue: "\(ready.context.path) did not appear within \(timeout) of launch \(iteration) of \(iterations)."),
                    sourceLocation: sourceLocation
                )
            }
            let duration = clock.now - start
            Transcript.current?.record("measured launch \(iteration) of \(iterations): \(duration.shortDescription)")
            durations.append(duration)
        }
        let measurement = LaunchMeasurement(durations: durations)
        Attachment.record(measurement.description, named: "launch-metrics.txt", sourceLocation: sourceLocation)
        return measurement
    }
}
#endif
