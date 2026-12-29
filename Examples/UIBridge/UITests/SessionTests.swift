import UITesting

// Suite-level launches, launch metrics, transcripts, VoiceOver, and waits
// that hold while a debugger has the app stopped.

/// Three test cases, one launch: each sees the count the previous one left.
/// Run in any order, the count before each tap is the number of test cases
/// that ran before it.
@MainActor
@Suite(.launchesApp(arguments: ["-UITesting"], policy: .perSuite))
struct SharedLaunchTests {

    static var testCasesRun = 0
    let app = LaunchedApp.current

    private func incrementAndCheck() async throws {
        let before = Self.testCasesRun
        try await app.staticTexts[.countLabel].wait(until: .label("Count: \(before)"))
        // Only the first test case launched. The others took its app over.
        #expect((app.launchDuration != nil) == (before == 0))
        try await app.buttons[.incrementButton].tap()
        Self.testCasesRun += 1
    }

    @Test
    func first() async throws {
        try await incrementAndCheck()
    }

    @Test
    func second() async throws {
        try await incrementAndCheck()
    }

    @Test
    func third() async throws {
        try await incrementAndCheck()
        #expect(app.transcript.contains("reuse the suite's launch") == (Self.testCasesRun > 1))
    }
}

/// The app exits during its first launches here, and `launchAttempts` gets past that.
@MainActor
@Suite(.launchesApp(arguments: ["-UITesting"], timeout: .seconds(3), launchAttempts: 3))
struct LaunchAttemptsTests {

    let app = LaunchedApp.current

    @Test(.launchesApp(environment: ["FAIL_LAUNCHES": "1"]))
    func launchesAgain() async throws {
        try await app.buttons[.incrementButton].tap()
        try await app.staticTexts[.countLabel].wait(until: .label("Count: 1"))
        #expect(app.transcript.components(separatedBy: "launch the app").count - 1 == 2)
    }

    @Test
    func relaunchesAgain() async throws {
        try await app.relaunch(environment: ["FAIL_LAUNCHES": "1", "START_COUNT": "7"])
        try await app.staticTexts[.countLabel].wait(until: .label("Count: 7"))
    }
}

@MainActor
@Suite(.launchesApp(arguments: ["-UITesting"]))
struct LaunchMetricsTests {

    let app = LaunchedApp.current

    @Test
    func measuresLaunches() async throws {
        #expect(app.launchDuration.map { $0 > .zero && $0 < .seconds(60) } == true)
        let launches = try await app.measureLaunch(iterations: 3, until: app.staticTexts[.countLabel])
        #expect(launches.durations.count == 3)
        #expect(launches.minimum > .zero)
        #expect(launches.maximum < .seconds(60))
        // The app is running from the last launch, ready for more steps.
        try await app.buttons[.incrementButton].tap()
        try await app.staticTexts[.countLabel].wait(until: .label("Count: 1"))
    }

    @Test
    func transcriptListsActions() async throws {
        try await app.buttons[.incrementButton].tap()
        try await app.textFields[.nameField].typeText("Ada")
        try await app.staticTexts[.greetingLabel].wait(until: .label("Hello, Ada!"))
        let transcript = app.transcript
        #expect(transcript.contains("launch "))
        #expect(transcript.contains("tap app.buttons[.incrementButton]"))
        #expect(transcript.contains("type into app.textFields[.nameField] (3 characters)"))
        #expect(transcript.contains("wait until app.staticTexts[.greetingLabel] have label \"Hello, Ada!\""))
    }
}

@MainActor
@Suite(.launchesApp(arguments: ["-UITesting"]))
struct VoiceOverTests {

    let app = LaunchedApp.current

    @Test(.launchesApp(voiceOver: true))
    func readsTheScreen() async throws {
        guard #available(iOS 27.0, *) else {
            return
        }
        let voiceOver = Device.current.voiceOver
        #expect(voiceOver.isEnabled)
        let order = try voiceOver.readingOrder(limit: 8)
        Attachment.record(order.joined(separator: "\n"), named: "reading-order.txt")
        #expect(order.first == "Count: 0")
        #expect(order.dropFirst().first == "Increment Button")
        // At the last element there's nothing more to read.
        #expect(try voiceOver.readingOrder() == order.suffix(1))
    }

    // Runs after `readsTheScreen` or not: either way VoiceOver is off here,
    // because the trait turned it off when that test ended.
    @Test
    func voiceOverIsOffByDefault() {
        guard #available(iOS 27.0, *) else {
            return
        }
        #expect(!Device.current.voiceOver.isEnabled)
    }
}

/// Only with `TEST_RUNNER_UITESTING_HOLD_DEMO=1`, from `Scripts/hold-demo.sh`,
/// which stops the app in LLDB for 8 seconds while this test polls it with
/// one-second waits. Each wait holds instead of failing.
@MainActor
@Suite(
    .launchesApp(arguments: ["-UITesting", "-HoldDemo"]),
    .enabled(if: ProcessInfo.processInfo.environment["UITESTING_HOLD_DEMO"] == "1")
)
struct DebuggerHoldDemo {

    let app = LaunchedApp.current

    @Test
    func waitsOutADebuggerPause() async throws {
        let clock = ContinuousClock()
        let start = clock.now
        while clock.now - start < .seconds(20), !app.transcript.contains("continued after") {
            try await app.staticTexts[.countLabel].wait(until: .exists, timeout: .seconds(1))
            try await Task.sleep(for: .milliseconds(250))
        }
        #expect(app.transcript.contains("is paused in the debugger"), "the script stopped the app")
        #expect(app.transcript.contains("continued after"))
        try await app.buttons[.incrementButton].tap()
        try await app.staticTexts[.countLabel].wait(until: .label("Count: 1"), timeout: .seconds(1))
    }
}
