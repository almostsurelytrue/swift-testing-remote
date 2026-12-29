import CoreGraphics
import DemoApp
import Foundation
import Testing
import UIDriverTesting

/// New tests that lean on what one source for two platforms makes possible:
/// comparing the platforms with each other, writing a screen object once,
/// and recording where the platforms really differ as known issues, in the
/// same file as the tests that pass everywhere.
@Suite(
    .enabled(if: TestApp.demo.isBuilt, "Run Scripts/build-apps.sh first"),
    .uiTest(.demo),
    .tags(.crossPlatform)
)
struct CrossPlatformShowcaseTests {

    // MARK: Parity

    /// One test case drives every enabled platform at once and compares them.
    /// A per-platform suite can only check each app against expectations. This
    /// checks the apps against each other, so a twin that drifts (a renamed
    /// identifier, a different greeting, an extra button) fails here.
    @Test(.enabled(if: DeviceTarget.demoTargets.count > 1, "Needs two platforms, and UIDRIVER_TARGETS names one"))
    func `every platform shows the same screen after the same steps`() async throws {
        let results = try await withThrowingTaskGroup(of: (String, [String]).self) { group in
            for target in DeviceTarget.demoTargets {
                group.addTask {
                    let screen = try await CounterScreen(app: launch(on: target))
                    try await screen.increment(times: 3)
                    try await screen.expectCount(3)
                    try await screen.enterName("Ann Lee")
                    try await screen.expectGreeting(for: "Ann Lee")
                    let contents = try await screen.normalizedContents()
                    return (target.id, contents)
                }
            }
            var results: [String: [String]] = [:]
            for try await (id, contents) in group {
                results[id] = contents
            }
            return results
        }
        let platforms = results.keys.sorted()
        for (id, contents) in results.sorted(by: { $0.key < $1.key }) {
            Attachment.record(contents.joined(separator: "\n"), named: "\(id)-contents.txt")
        }
        let reference = try #require(results[platforms[0]])
        #expect(reference.count == CounterScreen.identifiers.count, "\(reference)")
        for id in platforms.dropFirst() {
            #expect(results[id] == reference, "\(id) differs from \(platforms[0])")
        }
    }

    /// Frames are in each backend's own space (points on iOS, pixels on
    /// Android), so absolute sizes can't be compared, but layout relations can.
    @Test(arguments: DeviceTarget.demoTargets)
    func `layout order holds in each coordinate space`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        var frames: [CGRect] = []
        for identifier in CounterScreen.identifiers {
            let frame = try await app[id: identifier].read(\.frame)
            frames.append(frame)
        }
        #expect(frames.allSatisfy { $0.width > 0 && $0.height > 0 })
        for (above, below) in zip(frames, frames.dropFirst()) {
            #expect(above.midY < below.midY, "\(above) should be above \(below)")
        }
    }

    /// iOS hit-tests natively. Android computes it from the snapshot
    /// (`DeviceCapabilities.hasNativeHitTest`). Tests see one API either way.
    @Test(arguments: DeviceTarget.demoTargets)
    func `hit tests find the element at its center`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        for identifier in ["incrementButton", "nameField"] {
            let element = try await app[id: identifier].read(\.self)
            let found = try await app.element(at: element.center)
            let hit = try #require(found, "Nothing at the center of \(identifier)")
            // The element itself, or something inside it (a button's text).
            #expect(
                hit.identifier == identifier || element.allElements.contains { $0.isSameElement(as: hit) },
                "\(identifier): the hit test found \(hit.summary)"
            )
        }
        #expect(app.device.capabilities.hasNativeHitTest == (target == .iOS))
    }

    // MARK: Known platform gaps, in the same source

    /// Swift Testing makes both arguments a cartesian product: 2 platforms × 3
    /// names. The iOS backend types ASCII on a US hardware keyboard and pastes
    /// the rest ("Zoë", "東京"). Android's agent inserts them with the
    /// accessibility set-text action. Without the agent, Android's `input text`
    /// is ASCII only, and `withKnownIssue(when:)` records that gap for that
    /// configuration only, so the test still fails anywhere typing breaks.
    @Test(arguments: DeviceTarget.demoTargets, ["Ann Lee", "Zoë", "東京"])
    func `typed names round trip`(on target: DeviceTarget, name: String) async throws {
        let app = try await launch(on: target)
        let screen = CounterScreen(app: app)
        let isASCII = name.allSatisfy(\.isASCII)
        try await withKnownIssue("Android without UIDriver's agent types ASCII only") {
            try await screen.enterName(name)
            try await screen.expectGreeting(for: name)
        } when: {
            !isASCII && target == .android && Self.androidAgentIsOff
        } matching: { issue in
            (issue.error as? UIDriverError)?.kind == .unsupported
        }
    }

    /// Android has a Back button and iOS doesn't. The same body runs on both,
    /// and the iOS case is recorded as expected rather than skipped.
    @Test(arguments: DeviceTarget.demoTargets)
    func `back leaves the app where there is a back button`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await withKnownIssue("iOS has no Back button") {
            try await app.press(.back)
            try await requireEventually("Back leaves the app", timeout: .seconds(10)) {
                try await !app.process.owns(app.snapshot(maxDepth: 1))
            }
        } when: {
            target == .iOS
        } matching: { issue in
            (issue.error as? UIDriverError)?.kind == .unsupported
        }
    }

    // MARK: Diagnostics

    /// The transcript reads the same on every platform, so a failure's
    /// `transcript.txt` from iOS and one from Android can be compared line by
    /// line. Attached on success here too (`transcript: .always`).
    @Test(.uiTest(transcript: .always), arguments: DeviceTarget.demoTargets)
    func `every command is in the transcript`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        try await CounterScreen(app: app).increment()
        let actions = app.transcript.allEntries.map(\.action)
        for action in ["leased", "launch", "snapshot", "tap"] {
            #expect(actions.contains(action), "\(actions)")
        }
        let tap = try #require(app.transcript.allEntries.last { $0.action == "tap" })
        #expect(tap.error == nil && tap.duration != nil)
        #expect(app.transcript.text.contains("app.buttons[id: \"incrementButton\"]"))
    }

    /// A failure inside the screen object points at this test's line, on
    /// either platform, because each step forwards its caller's location.
    @Test(arguments: DeviceTarget.demoTargets)
    func `a screen object reports failures at the tests line`(on target: DeviceTarget) async throws {
        let screen = try await CounterScreen(app: launch(on: target))
        try await screen.increment()
        let line = #line + 2
        try await withKnownIssue("count intentionally wrong") {
            try await screen.expectCount(99, timeout: .milliseconds(500))
        } matching: { issue in
            guard let error = issue.error as? UIDriverError else { return false }
            return error.callSite?.line == line && error.message.contains("label=\"Count: 1\"")
        }
    }

    /// `UIDRIVER_ANDROID_AGENT=0` falls back to `input text`, which is ASCII only.
    static var androidAgentIsOff: Bool {
        let environment = ProcessInfo.processInfo.environment
        return ["UIDRIVER_ANDROID_AGENT", "TEST_RUNNER_UIDRIVER_ANDROID_AGENT"].contains { environment[$0] == "0" }
    }
}
