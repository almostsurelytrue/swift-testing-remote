import DemoApp
import Foundation
import Testing
import UIDriverTesting

/// Run by `Scripts/debug-demo.sh`. The app launches waiting for a debugger on
/// each platform. The script's debuggers attach (LLDB on iOS, jdb through
/// UIDriver's JDWP proxy on Android) and stop the app in the Increment
/// handler for 8 seconds, then let it run. The 3-second wait below only
/// passes because UIDriver holds it while the app is paused.
@Suite(
    .enabled(if: TestApp.demo.isBuilt && ProcessInfo.processInfo.environment["UIDRIVER_DEBUGGER_DEMO"] == "1"),
    .uiTest(.demo, timeout: .seconds(3), waitForDebugger: true)
)
struct DebuggerTests {

    @Test(arguments: DeviceTarget.demoTargets)
    func `waits out A breakpoint in the app`(on target: DeviceTarget) async throws {
        let app = try await launch(on: target)
        #expect(await app.processState == .runningUnderDebugger)

        let clock = ContinuousClock()
        let start = clock.now
        try await app[id: "incrementButton"].tap()
        // The tap stops the app at the breakpoint while this wait is polling.
        try await app[id: "countLabel"].wait(until: .label("Count: 1"))
        #expect(clock.now - start > .seconds(6), "The wait should have spanned the 8-second breakpoint")

        // The debugger cleared its breakpoint, so this runs straight through.
        try await app[id: "incrementButton"].tap()
        try await app[id: "countLabel"].wait(until: .label("Count: 2"))
    }
}
