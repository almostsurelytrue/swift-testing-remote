import UITesting

extension AccessibilityID {

    static let incrementButton: Self = "incrementButton"
    static let countLabel: Self = "countLabel"
    static let showMessageButton: Self = "showMessageButton"
    static let delayedMessage: Self = "delayedMessage"
    static let nameField: Self = "nameField"
    static let greetingLabel: Self = "greetingLabel"
    static let appearanceLabel: Self = "appearanceLabel"
    static let requestMicrophoneButton: Self = "requestMicrophoneButton"
    static let microphoneLabel: Self = "microphoneLabel"
}

// No `.serialized`: `.launchesApp` serializes its tests itself.
@MainActor
@Suite(.launchesApp(arguments: ["-UITesting"]))
struct CounterTests {

    let app = LaunchedApp.current

    @Test
    func incrementsOnce() async throws {
        try await app.buttons[.incrementButton].tap()
        try await app.staticTexts[.countLabel].wait(until: .label("Count: 1"))
    }

    // Each argument is its own test case with its own launch.
    @Test(arguments: [2, 3])
    func incrementsNTimes(_ n: Int) async throws {
        for _ in 0 ..< n {
            try await app.buttons[.incrementButton].tap()
        }
        // Plain `#expect` over dynamic-member reads captures values.
        #expect(app.staticTexts[.countLabel].label == "Count: \(n)")
    }

    // A test-level trait layers over the suite's: one launch, merged config.
    @Test(.launchesApp(environment: ["START_COUNT": "41"]))
    func layersLaunchConfiguration() async throws {
        #expect(app.launchArguments == ["-UITesting"])
        #expect(app.launchEnvironment == ["START_COUNT": "41"])
        try await app.buttons[.incrementButton].tap()
        try await app[.countLabel].wait(until: .label("Count: 42"))
    }

    @Test
    func relaunchLayersConfiguration() async throws {
        try await app.relaunch(environment: ["START_COUNT": "7"])
        #expect(app.launchArguments == ["-UITesting"])
        try await app.staticTexts[.countLabel].wait(until: .label("Count: 7"))
    }

    @Test
    func readsAfterWaitingForExistence() async throws {
        let label = try await app.staticTexts[.countLabel].read(\.label)
        #expect(label == "Count: 0")
    }
}

@MainActor
@Suite(.launchesApp())
struct InteractionTests {

    let app = LaunchedApp.current

    @Test
    func waitsForDelayedContent() async throws {
        #expect(!app.staticTexts[.delayedMessage].exists)
        try await app.buttons[.showMessageButton].tap()
        try await app.staticTexts[.delayedMessage].wait(until: .exists)
        #expect(await app.staticTexts[.delayedMessage].waitForExistence(timeout: .zero))
    }

    @Test
    func typesAndReplacesText() async throws {
        let field = app.textFields[.nameField]
        try await field.typeText("Ada")
        try await app.staticTexts[.greetingLabel].wait(until: .label("Hello, Ada!"))
        try await field.replaceText("Grace")
        try await app.staticTexts[.greetingLabel].wait(until: .label("Hello, Grace!"))
        try await field.clearText()
        try await app.staticTexts[.greetingLabel].wait(until: .label("Hello!"))
    }

    // Identifier subscripts match `identifier` only. String subscripts match as
    // XCUI's do, labels included.
    @Test
    func identifierVersusStringMatching() async throws {
        #expect(app.buttons["Increment"].exists)
        #expect(!app.buttons[AccessibilityID("Increment")].exists)
        #expect(app.buttons[.incrementButton].exists)
    }

    @Test
    func queriesCountAndWait() async throws {
        try await app.buttons.wait(until: .count(atLeast: 2))
        #expect(app.buttons.matching(labelContaining: "Incr").count == 1)
        #expect(app.buttons.elements.count == app.buttons.count)
        try await app.staticTexts.matching(.delayedMessage).wait(until: .isEmpty)
    }

    // A missing element is reported once, at this line, with the candidates on
    // screen, and the test stops.
    @Test
    func missingElementFailsAtCallSite() async throws {
        try await withKnownIssue("element intentionally missing") {
            try await app.buttons[AccessibilityID("doesNotExist")].timeout(.milliseconds(500)).tap()
            Issue.record("unreachable: the failed tap should have thrown")
        } matching: { issue in
            let text = issue.comments.map(\.rawValue).joined()
            return text.contains("app.buttons[.doesNotExist]") && text.contains("id=\"incrementButton\"")
        }
    }

    @Test
    func failedWaitDescribesObservedState() async throws {
        try await withKnownIssue("label intentionally wrong") {
            try await app.staticTexts[.countLabel].wait(until: .label("Count: 99"), timeout: .milliseconds(300))
        } matching: { issue in
            issue.comments.map(\.rawValue).joined().contains("label=\"Count: 0\"")
        }
    }

    @Test
    func attachesDiagnosticsOnRequest() async throws {
        app.attachScreenshot(named: "launch")
        app.attachHierarchy()
        try await app.buttons[.incrementButton].attachScreenshot(named: "increment-button")
    }

    @Test
    func auditsAccessibility() async throws {
        // The default button tint on white only "nearly passes" contrast. That's
        // covered by the next test.
        let findings = try await app.auditAccessibility(ignoring: { $0.auditType == .contrast })
        #expect(findings.isEmpty)
    }

    @Test
    func auditFindingsAreRecordedAsIssues() async throws {
        try await withKnownIssue("default button tint nearly fails contrast") {
            let findings = try await app.auditAccessibility(.contrast)
            #expect(findings.contains { $0.elementSummary?.contains("incrementButton") == true })
        } matching: { issue in
            issue.comments.map(\.rawValue).joined().contains("Accessibility audit [contrast]")
        }
    }
}

/// Behaviors that don't need a running app.
@MainActor
struct APIContractTests {

    @Test
    func currentAppWithoutTraitRecordsIssue() {
        withKnownIssue("no .launchesApp trait") {
            _ = LaunchedApp.current
        } matching: { issue in
            issue.comments.map(\.rawValue).joined().contains(".launchesApp()")
        }
    }

    @Test
    func runsInUITestRunner() {
        #expect(UIAutomationEnvironment.isUITestRunner)
    }
}

/// Deliberate failures for inspecting failure diagnostics (`final-state.png` and
/// `accessibility-hierarchy.txt`). Run with `TEST_RUNNER_UITESTING_DEMO_FAILURES=1`.
@MainActor
@Suite(
    .launchesApp(),
    .enabled(if: ProcessInfo.processInfo.environment["UITESTING_DEMO_FAILURES"] != nil)
)
struct FailureDiagnosticsDemo {

    let app = LaunchedApp.current

    @Test
    func failingExpectation() {
        #expect(app.staticTexts[.countLabel].label == "Count: 99")
    }

    @Test
    func failingInteraction() async throws {
        try await app.buttons[AccessibilityID("doesNotExist")].timeout(.seconds(1)).tap()
    }
}
