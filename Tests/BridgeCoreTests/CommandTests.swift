@testable import BridgeCore
import Foundation
import Testing

struct CommandTests {

    @Test
    func `passes input and a working directory`() async throws {
        let directory = temporaryDirectory()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let result = try await Command.run("/bin/sh", ["-c", "pwd; cat"], workingDirectory: directory, input: Data("hello\n".utf8))
        let lines = result.output.split(separator: "\n").map(String.init)
        #expect(lines.first.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == directory.resolvingSymlinksInPath().path)
        #expect(lines.last == "hello")
    }

    @Test
    func `stops a command that runs past its timeout`() async throws {
        let clock = ContinuousClock()
        let started = clock.now
        let error = await #expect(throws: CommandTimeoutError.self) {
            try await Command.run("/bin/sh", ["-c", "echo started; sleep 30"], timeout: .milliseconds(300))
        }
        #expect(clock.now - started < .seconds(5))
        #expect(error?.result.output.contains("started") == true, "Output before the timeout is kept")
        #expect(error?.description.contains("didn't finish within") == true)
    }

    @Test
    func `cancelling the task stops the command`() async throws {
        let clock = ContinuousClock()
        let started = clock.now
        let task = Task { try await Command.run("/bin/sleep", ["30"]) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(clock.now - started < .seconds(5))
    }

    @Test
    func `synchronous runs time out too`() throws {
        #expect(throws: CommandTimeoutError.self) {
            try Command.runSynchronously("/bin/sleep", ["30"], timeout: .milliseconds(200))
        }
    }

    @Test
    func `a grandchild holding the pipes doesn't hang the run`() async throws {
        let clock = ContinuousClock()
        let started = clock.now
        // The background `sleep` inherits stdout and outlives the shell.
        let result = try await Command.run("/bin/sh", ["-c", "sleep 20 & echo done"])
        #expect(result.output.contains("done"))
        #expect(clock.now - started < .seconds(5))
    }
}

/// Timing-sensitive, so one at a time.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct CommandConcurrencyTests {

    @Test
    func `many commands run at once`() async throws {
        let clock = ContinuousClock()
        let started = clock.now
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 200 {
                group.addTask { _ = try await Command.run("/bin/sleep", ["1"]) }
            }
            try await group.waitForAll()
        }
        #expect(clock.now - started < .seconds(3), "all together, not a few at a time")
    }

    @Test
    func `cancelling at any moment stops the command`() async throws {
        let clock = ContinuousClock()
        for index in 0 ..< 40 {
            let started = clock.now
            let task = Task { try await Command.run("/bin/sleep", ["10"]) }
            try await Task.sleep(for: .microseconds(index * 100))
            task.cancel()
            await #expect(throws: CancellationError.self) { try await task.value }
            try #require(clock.now - started < .seconds(2), "cancelled after \(index * 100)µs")
        }
    }

    @Test
    func `commands start with default signal actions`() async throws {
        signal(SIGUSR1, SIG_IGN)
        defer { signal(SIGUSR1, SIG_DFL) }
        let result = try await Command.run("/bin/sh", ["-c", "kill -USR1 $$; echo survived"], allowFailure: true)
        #expect(!result.output.contains("survived"))
        #expect(result.exit == .signaled(SIGUSR1))
        #expect(result.status == 128 + SIGUSR1)
    }

    @Test
    func `input to a command that never reads it is harmless`() async throws {
        let result = try await Command.run("/bin/sh", ["-c", "exit 0"], input: Data(repeating: 65, count: 1_000_000))
        #expect(result.status == 0)
    }

    @Test
    func `large input and output pass through whole`() async throws {
        let input = Data((0 ..< 1_000_000).map { UInt8(truncatingIfNeeded: $0) })
        let result = try await Command.run("/bin/cat", [], input: input)
        #expect(result.standardOutput == input)
    }

    @Test
    func `withoutCancellation lets a cancelled task finish its work`() async throws {
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let direct = try? await Command.run("/bin/echo", ["direct"])
            let shielded = await withoutCancellation { try? await Command.run("/bin/echo", ["shielded"]) }
            return (direct?.output, shielded?.output)
        }
        let (direct, shielded) = await task.value
        #expect(direct == nil)
        #expect(shielded == "shielded\n")
    }
}

struct ChildProcessTests {

    @Test
    func `reports how a detached process ended, and reaps it`() async throws {
        let log = FileManager.default.temporaryDirectory.appendingPathComponent("child-\(UUID().uuidString).log")
        defer { try? FileManager.default.removeItem(at: log) }
        let pid = try Command.spawnDetached("/bin/sh", ["-c", "exit 7"], log: log)
        let child = ChildProcess(processIdentifier: pid)
        let exit = try await Polling.until(.seconds(5), every: .milliseconds(10)) { child.exit }
        #expect(exit == .exited(7))
        #expect(kill(pid, 0) == -1, "no zombie is left")
        #expect(!child.send(signal: SIGKILL), "its pid may be someone else's now")
        let late = Locked<ProcessExit?>(nil)
        child.onExit { late.value = $0 }
        #expect(late.value == .exited(7))
    }
}

struct UTF8StreamTests {

    @Test
    func `any split gives the same text`() {
        let text = "a é 東 🎉 z"
        let bytes = Array(text.utf8)
        for split in bytes.indices {
            var stream = UTF8Stream()
            stream.append(bytes[..<split])
            let first = stream.bytes
            stream.append(bytes[split...])
            stream.finish()
            #expect(stream.bytes == bytes, "split at \(split)")
            #expect(stream.bytes.starts(with: first), "what was there stays put")
        }
    }

    @Test
    func `bytes that aren't UTF-8 are replaced`() {
        var stream = UTF8Stream()
        stream.append([0xFF, 0x61, 0xE6, 0x9D])
        #expect(String(decoding: stream.bytes, as: UTF8.self) == "\u{FFFD}a", "the last character may still be completed")
        stream.finish()
        #expect(String(decoding: stream.bytes, as: UTF8.self) == "\u{FFFD}a\u{FFFD}")
    }
}

struct InteractiveProcessTests {

    /// A tiny REPL: echoes each line back in upper case after a prompt.
    func launchShout(startSuspended: Bool = false) throws -> InteractiveProcess {
        let script = #"printf '> '; while IFS= read -r line; do [ "$line" = quit ] && exit 3; echo "$line" | tr a-z A-Z; printf '> '; done"#
        return try InteractiveProcess.launch(
            URL(fileURLWithPath: "/bin/sh"),
            arguments: ["-c", script],
            name: "shout",
            startSuspended: startSuspended
        )
    }

    @Test
    func `sends lines and reads replies`() async throws {
        let shout = try launchShout()
        try await shout.expect("> ")
        try shout.sendLine("hello")
        #expect(try await shout.readLine() == "HELLO")
        try await shout.expect("> ")
        try shout.sendLine("again")
        let reply = try await shout.expect(matching: try Regex(#"[A-Z]+\n> "#))
        #expect(reply == "AGAIN\n> ")
        try shout.sendLine("quit")
        #expect(try await shout.waitForExit() == .exited(3))
        #expect(shout.transcript.text.contains("send  hello\\n"))
    }

    @Test
    func `a missing reply fails at the callers line with the unread output`() async throws {
        let shout = try launchShout()
        try await shout.expect("> ")
        try shout.sendLine("hi")
        let line = #line + 2
        do {
            try await shout.expect("never", timeout: .milliseconds(200))
            Issue.record("Expected a failure")
        } catch let error as InteractiveProcessError {
            #expect(error.callSite?.line == line)
            #expect(error.description.contains("Unread output: \"HI\\n> \""))
        }
        await shout.terminate()
        #expect(shout.exit != nil)
    }

    @Test
    func `waits are held while the process is stopped`() async throws {
        let shout = try launchShout()
        try await shout.expect("> ")
        kill(shout.processIdentifier, SIGSTOP)
        // SIGSTOP without a debugger reads as suspended, not paused, so stand in
        // for a debugger by checking that the state is reported.
        #expect(await shout.holds.state() == .suspended)
        kill(shout.processIdentifier, SIGCONT)
        try shout.sendLine("ok")
        #expect(try await shout.readLine() == "OK")
        await shout.terminate()
    }

    @Test
    func `starts suspended until resumed`() async throws {
        let shout = try launchShout(startSuspended: true)
        #expect(await shout.holds.state() == .suspended)
        shout.resume()
        try await shout.expect("> ")
        await shout.terminate()
    }

    @Test
    func `input to an exited process fails clearly`() async throws {
        let shout = try launchShout()
        try shout.sendLine("quit")
        _ = try await shout.waitForExit()
        #expect(throws: InteractiveProcessError.self) { try shout.sendLine("late") }
    }

    @Test
    func `a character split across writes is read whole`() async throws {
        // é is C3 A9. The halves arrive 300ms apart, after a prompt-like marker.
        let process = try InteractiveProcess.launch(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", #"printf 'a>\303'; sleep 0.4; printf '\251b>c>'"#])
        #expect(try await process.expect("a>") == "a>")
        try await Task.sleep(for: .milliseconds(200))
        #expect(try await process.expect("b>") == "éb>")
        #expect(try await process.expect("c>") == "c>")
    }

    @Test
    func `invalid bytes don't shift later reads`() async throws {
        let process = try InteractiveProcess.launch(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", #"printf '\377\377>12345>rest>'; sleep 1"#])
        _ = try await process.expect(">")
        #expect(try await process.expect(">") == "12345>")
        #expect(try await process.expect(">") == "rest>")
    }

    @Test
    func `an exited process fails a wait at once`() async throws {
        let process = try InteractiveProcess.launch(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo bye; exit 4"])
        let clock = ContinuousClock()
        let started = clock.now
        let error = await #expect(throws: InteractiveProcessError.self) { try await process.expect("never", timeout: .seconds(5)) }
        #expect(clock.now - started < .seconds(2))
        #expect(error?.description.contains("exited with status 4") == true)
    }

    @Test(.timeLimit(.minutes(1)))
    func `sending to a process that doesn't read fails instead of hanging`() async throws {
        let process = try InteractiveProcess.launch(URL(fileURLWithPath: "/bin/sleep"), arguments: ["8"])
        let clock = ContinuousClock()
        let started = clock.now
        #expect(throws: InteractiveProcessError.self) { try process.send(String(repeating: "x", count: 1_000_000)) }
        #expect(clock.now - started < .seconds(7))
        await process.terminate()
    }

    @Test
    func `output is complete once waitForExit returns`() async throws {
        for _ in 0 ..< 20 {
            let process = try InteractiveProcess.launch(URL(fileURLWithPath: "/bin/sh"), arguments: ["-c", "echo last words; echo oops >&2"])
            #expect(try await process.waitForExit() == .exited(0))
            #expect(process.output == "last words\n")
            #expect(process.errorOutput == "oops\n")
        }
    }

    @Test
    func `closed input can't be sent to`() async throws {
        let process = try InteractiveProcess.launch(URL(fileURLWithPath: "/bin/cat"))
        try process.sendLine("hi")
        process.closeInput()
        process.closeInput()
        #expect(throws: InteractiveProcessError.self) { try process.sendLine("late") }
        #expect(try await process.waitForExit() == .exited(0))
        #expect(process.output == "hi\n")
    }
}
