import CalcTesting
import Foundation
import Testing

extension URL {

    /// `calc`, built next to the test bundle by `swift test`.
    static let calc = Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent().appendingPathComponent("calc")
}

private final class BundleMarker {}

@Suite(.enabled(if: FileManager.default.isExecutableFile(atPath: URL.calc.path), "Run swift build first"), .calc(.calc))
struct CalcTests {

    @Test
    func `evaluates expressions and remembers names`() async throws {
        let calc = try CalcSession.current
        #expect(try await calc.evaluate("2 + 3") == "5")
        #expect(try await calc.evaluate("let x = 4 * 5") == "x = 20")
        #expect(try await calc.evaluate("x - 1 / 1") == "19")
    }

    @Test
    func `errors go to standard error and the prompt comes back`() async throws {
        let calc = try CalcSession.current
        #expect(try await calc.evaluate("1 / 0") == "")
        try await requireEventually("The error reaches standard error", holds: calc.process.holds) {
            calc.process.errorOutput.contains("error: division by zero")
        }
        #expect(try await calc.evaluate("7") == "7")
    }

    @Test
    func `keeps a history file in its workspace`() async throws {
        let calc = try CalcSession.current
        try await calc.evaluate("1 + 1")
        try await calc.evaluate("let y = 9")
        // Waits for the file and returns its contents.
        let history = try await requireEventually("History has both lines") { () -> String? in
            let text = try? String(contentsOf: calc.historyFile, encoding: .utf8)
            return text?.split(separator: "\n").count == 2 ? text : nil
        }
        #expect(history == "1 + 1\nlet y = 9\n")
    }

    /// Six cases run in parallel, each in an exclusively leased workspace that
    /// starts empty, even when other test processes use the same workspaces.
    @Test(arguments: 1 ... 6)
    func `each case has its own empty workspace`(case number: Int) async throws {
        let calc = try CalcSession.current
        let contents = try FileManager.default.contentsOfDirectory(atPath: calc.workspace.path)
        #expect(contents.allSatisfy { $0 == "history.txt" }, "\(contents)")
        try "\(number)".write(to: calc.workspace.appendingPathComponent("case.txt"), atomically: true, encoding: .utf8)
        try await calc.evaluate("\(number) * 2")
        #expect(try String(contentsOf: calc.workspace.appendingPathComponent("case.txt"), encoding: .utf8) == "\(number)")
    }

    @Test
    func `an interrupt ends it`() async throws {
        let calc = try CalcSession.current
        calc.process.send(signal: SIGINT)
        #expect(try await calc.process.waitForExit() == .signaled(SIGINT))
    }

    @Test
    func `quit exits cleanly`() async throws {
        let calc = try CalcSession.current
        try calc.process.sendLine("quit")
        #expect(try await calc.process.waitForExit() == .exited(0))
    }
}

/// One-shot runs through `Command`: input, exit status, and timeouts.
@Suite(.enabled(if: FileManager.default.isExecutableFile(atPath: URL.calc.path), "Run swift build first"))
struct CalcCommandTests {

    @Test
    func `evaluates once and exits`() async throws {
        let result = try await Command.run(URL.calc.path, ["--eval", "6 * 7"], timeout: .seconds(5))
        #expect(result.output == "42\n")
    }

    @Test
    func `reports errors with its exit status`() async throws {
        let result = try await Command.run(URL.calc.path, ["--eval", "nope"], timeout: .seconds(5), allowFailure: true)
        #expect(result.status == 1)
        #expect(result.errorOutput.contains("unknown name nope"))
    }

    @Test
    func `a run that hangs is stopped at its timeout`() async throws {
        await #expect(throws: CommandTimeoutError.self) {
            try await Command.run(URL.calc.path, ["--eval", "slow 10000"], timeout: .milliseconds(300))
        }
    }

    @Test
    func `reads a script from standard input`() async throws {
        let result = try await Command.run(URL.calc.path, [], input: Data("let a = 2\na * 21\nquit\n".utf8), timeout: .seconds(5))
        #expect(result.output.contains("a = 2"))
        #expect(result.output.contains("42"))
    }
}

/// `CALC_DEMO_FAILURES=1 swift test --filter FailureDemo`: what a failure looks
/// like. The issue lands on the test's line, with the unread output in the
/// message and the transcript and standard error attached.
@Suite(
    .enabled(if: ProcessInfo.processInfo.environment["CALC_DEMO_FAILURES"] == "1"),
    .calc(.calc)
)
struct FailureDemoTests {

    @Test
    func `expects output that never comes`() async throws {
        let calc = try CalcSession.current
        try calc.process.sendLine("2 + 2")
        try await calc.process.expect("5", timeout: .milliseconds(500))
    }
}
