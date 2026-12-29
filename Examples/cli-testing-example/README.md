# cli-testing-example

Tests an interactive command-line program with [TestingBridge](../../Documentation/TestingBridge.md). Each test case talks to its own running copy, in its own scratch directory.

```swift
@Suite(.calc(.calc))
struct CalcTests {

    @Test func remembersNames() async throws {
        let calc = try CalcSession.current
        #expect(try await calc.evaluate("let x = 4 * 5") == "x = 20")
        #expect(try await calc.evaluate("x + 1") == "21")
    }
}
```

```sh
xcrun swift test
```

## What's in it

- **`Calc`** is the program under test: a small calculator with a prompt.
- **`CalcTesting`** is the whole test integration: the `.calc` trait and `CalcSession.current`, in [one file](Sources/CalcTesting/CalcTesting.swift). Copy it as a starting point for your own program.

The tests also cover one-shot runs, standard input, signals, exit statuses, and timeouts.

## What a failure looks like

```
✘ Test "expects output that never comes" recorded an issue at CalcTests.swift:119:38
  calc (pid 7532) didn't print "5" within 0.5 seconds. Unread output: "4\n> ".
```

The transcript and standard error are attached. To see it yourself:

```sh
CALC_DEMO_FAILURES=1 xcrun swift test --filter FailureDemo
```

Set `CALC_DEBUG=1` to start `calc` suspended, waiting for a debugger.
