# TestingBridge

The building blocks for testing an external process with Swift Testing: a server, a command-line program, a device. [UIDriver](UIDriver.md) is built on it.

```swift
import Testing
import TestingBridge

@Test func multiplies() async throws {
    let calc = try InteractiveProcess.launch(calcURL)
    try await calc.expect("> ")
    try calc.sendLine("6 * 7")
    #expect(try await calc.readLine() == "42")
    await calc.terminate()
}
```

## What's in it

`BridgeCore` doesn't depend on Swift Testing, so tools can use it too.

| Type | Purpose |
|---|---|
| `Command` | Run a tool to completion, with input, a timeout, and cancellation. |
| `InteractiveProcess` | Talk to a program through its standard input and output. |
| `ChildProcess` | Watch a long-lived process and learn how it ended. |
| `ResourcePool`, `Lease` | Share devices, ports, or accounts between tests, across processes. |
| `HoldGate`, `Polling` | Wait for a condition, not counting time spent at a breakpoint. |
| `TargetStateProvider` | Tell whether a debugger has the target stopped: `LocalProcessState` for local processes, `JDWPDebugProxy` for Java ones. |
| `Transcript` | Record every command and its timing. |
| `EnvironmentSettings` | Read settings from prefixed environment variables. |

`TestingBridge` re-exports `BridgeCore` and adds the Swift Testing side.

| API | Purpose |
|---|---|
| `expectEventually`, `requireEventually` | Assert that something becomes true. `requireEventually` can also return the value it waited for. |
| `.retrying(upTo:)` | Run a failing test again. Earlier failures stay in the results as warnings. |
| `SessionScope.run` | Run a test case against a target, report failures at the test's line, and always clean up. |

```swift
let result = try await Command.run("/usr/bin/xcrun", ["simctl", "list"], timeout: .seconds(30))

let session = try await requireEventually("A session is issued") {
    try await store.value(for: "session")
}
```

## Writing your own trait

A trait that gives each test case its own target takes about 100 lines: lease what it needs from a `ResourcePool`, start the target, and wrap the test body in `SessionScope.run`. [`CalcTesting.swift`](../Examples/cli-testing-example/Sources/CalcTesting/CalcTesting.swift) is a complete one. Conform the trait to `RetryingTrait` if each retry should start with a fresh target.

## Good to know

- Processes started by the bridge don't inherit the test's open files or its ignored signals.
- Cancelling a task stops the command it's running. Use `withoutCancellation { … }` for cleanup that has to finish.
- `.retrying` doesn't rerun a failure inside `withKnownIssue`, since that isn't a failure.
