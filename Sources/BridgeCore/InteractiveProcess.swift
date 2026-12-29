#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

/// A process a test talks to through its standard input and output, like a
/// REPL, a command-line tool that prompts, or a language server: send it
/// text, then wait for what it prints.
///
/// ```swift
/// let calc = try InteractiveProcess.launch(path, name: "calc")
/// try await calc.expect("> ")
/// try calc.sendLine("2 + 3")
/// let reply = try await calc.expect("> ")   // "5\n> "
/// ```
///
/// Output is consumed as it's matched: ``expect(_:timeout:fileID:filePath:line:column:)``
/// returns everything up to and including the match, and the next call starts
/// after it. Waits respect debugger holds (``holds``): while a debugger has the
/// process stopped, the clock stops too. Everything sent and received goes into
/// ``transcript`` with timing. Failures are ``InteractiveProcessError``s that
/// carry the caller's line, so `TestingBridge` reports them there.
public final class InteractiveProcess: Sendable {

    private struct Buffer {

        var output = UTF8Stream()
        /// How many bytes of `output` earlier reads consumed.
        var consumed = 0
        var errorOutput = UTF8Stream()
        var openPipes = 2

        var unread: ArraySlice<UInt8> {
            output.bytes[consumed...]
        }
    }

    public let name: String
    /// Holds waits while a debugger has the process stopped.
    public let holds: HoldGate
    public let transcript: Transcript
    private let child: ChildProcess
    /// The write end of its standard input, until it's closed.
    private let input: Locked<Int32?>
    private let readers = Locked<[PipeReader]>([])
    private let buffer = Locked(Buffer())

    public var processIdentifier: pid_t {
        child.processIdentifier
    }

    /// Everything the process has written to standard output so far.
    public var output: String {
        String(decoding: buffer.value.output.bytes, as: UTF8.self)
    }

    /// Standard output not yet consumed by a read.
    public var unreadOutput: String {
        String(decoding: buffer.value.unread, as: UTF8.self)
    }

    /// Everything the process has written to standard error so far.
    public var errorOutput: String {
        String(decoding: buffer.value.errorOutput.bytes, as: UTF8.self)
    }

    /// How the process ended, or `nil` while it runs. Its last output may still
    /// be on its way. ``waitForExit(timeout:)`` waits for that too.
    public var exit: ProcessExit? {
        child.exit
    }

    private init(name: String, child: ChildProcess, input: Int32, transcript: Transcript, noticeSource: String) {
        self.name = name
        self.child = child
        self.input = Locked(input)
        self.transcript = transcript
        self.holds = HoldGate(
            name: "\(name) (pid \(child.processIdentifier))",
            state: LocalProcessState(processIdentifier: child.processIdentifier),
            noticeSource: noticeSource
        )
    }

    deinit {
        child.send(signal: SIGKILL)
        readers.value.forEach { $0.cancel() }
        input.value.map { _ = close($0) }
    }

    /// Starts `executable` with pipes for its standard streams.
    ///
    /// - Parameter startSuspended: Start it stopped, before it runs any code, so
    ///   a debugger can attach first. Call ``waitForDebugger(timeout:)``.
    public static func launch(
        _ executable: URL,
        arguments: [String] = [],
        environment: [String: String] = [:],
        workingDirectory: URL? = nil,
        name: String? = nil,
        startSuspended: Bool = false,
        transcript: Transcript = Transcript(),
        noticeSource: String = "TestingBridge"
    ) throws -> InteractiveProcess {
        let pipes = try PipeEnds.make(3)
        let (input, output, error) = (pipes[0], pipes[1], pipes[2])
        // Only the three pipes are inherited: a child holding the test process's
        // other descriptors (sockets, say) would keep them open after the test
        // closes them. The test runner may ignore or block signals (SIGINT, say).
        // The child starts with every signal at its default and none blocked.
        let pid: pid_t
        do {
            pid = try Spawn.process(
                executable.path,
                arguments,
                environment: environment,
                workingDirectory: workingDirectory?.path,
                fileActions: [.dup2(input.read, 0), .dup2(output.write, 1), .dup2(error.write, 2)],
                startSuspended: startSuspended
            )
        } catch {
            pipes.forEach { $0.closeBoth() }
            throw HoldError("\(error)")
        }
        [input.read, output.write, error.write].forEach { close($0) }
        PipeEnds.disableSigPipe(input.write)
        // `send` watches for a process that doesn't read, instead of blocking.
        PipeEnds.setNonBlocking(input.write)

        let process = InteractiveProcess(
            name: name ?? executable.lastPathComponent,
            child: ChildProcess(processIdentifier: pid),
            input: input.write,
            transcript: transcript,
            noticeSource: noticeSource
        )
        transcript.record("launch", "\(process.holds.name)\(startSuspended ? ", suspended" : "")")
        let queue = DispatchQueue(label: "BridgeCore.InteractiveProcess")
        process.read(output.read, into: \.output, on: queue)
        process.read(error.read, into: \.errorOutput, on: queue)
        process.child.onExit { transcript.record("exit", "\($0)") }
        return process
    }

    // MARK: Sending

    /// Writes `text` to the process's standard input as UTF-8. Fails if the
    /// process has ended, or doesn't read it all within ``sendTimeout``.
    public func send(
        _ text: String,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) throws {
        let callSite = CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
        if let exit = exit {
            throw failure("can't receive input: it \(exit)", callSite: callSite)
        }
        if let problem = write(Array(text.utf8)) {
            throw failure(problem, callSite: callSite)
        }
        transcript.record("send", Self.visible(text))
    }

    /// How long ``send(_:fileID:filePath:line:column:)`` waits for a process that
    /// isn't reading its input. (A pipe holds 64 KB, so this matters only for
    /// more than that.) Time stopped in a debugger doesn't count.
    public static let sendTimeout = Duration.seconds(5)

    /// Writes all of `bytes`, or returns what went wrong.
    private func write(_ bytes: [UInt8]) -> String? {
        input.withLock { input in
            guard let input else {
                return "can't receive input: its standard input was closed"
            }
            let clock = ContinuousClock()
            var lastProgress = clock.now
            var written = 0
            while written < bytes.count {
                let count = bytes.withUnsafeBytes { systemWrite(input, $0.baseAddress! + written, $0.count - written) }
                if count > 0 {
                    written += count
                    lastProgress = clock.now
                    continue
                }
                let error = errno
                if count < 0, error == EINTR {
                    continue
                }
                guard count < 0, error == EAGAIN else {
                    return "stopped reading its input (\(String(cString: strerror(error))))"
                }
                var writable = pollfd(fd: input, events: Int16(POLLOUT), revents: 0)
                _ = poll(&writable, 1, 100)
                if LocalProcessState.state(of: processIdentifier) == .pausedInDebugger {
                    lastProgress = clock.now
                } else if clock.now - lastProgress > Self.sendTimeout {
                    return "didn't read its input for \(Self.sendTimeout) (it took \(written) of \(bytes.count) bytes)"
                }
            }
            return nil
        }
    }

    /// Writes `line` and a newline.
    public func sendLine(
        _ line: String,
        fileID: String = #fileID,
        filePath: String = #filePath,
        lineNumber: Int = #line,
        column: Int = #column
    ) throws {
        try send(line + "\n", fileID: fileID, filePath: filePath, line: lineNumber, column: column)
    }

    /// Closes standard input, which tells most programs no more input is coming.
    public func closeInput() {
        let open = input.withLock { input in
            defer { input = nil }
            return input
        }
        if let open {
            close(open)
            transcript.record("close input")
        }
    }

    // MARK: Reading

    /// Waits until the unread output contains `text`, then returns the output up
    /// to and including it, and consumes it.
    @discardableResult
    public func expect(
        _ text: String,
        timeout: Duration = .seconds(5),
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws -> String {
        try await read(
            "\"\(Self.visible(text))\"",
            timeout: timeout,
            callSite: CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
        ) { unread in
            if let end = Self.end(of: Array(text.utf8), in: unread) {
                return end
            }
            // Other encodings of the same characters (e + ´ for é) match too.
            guard !text.utf8.allSatisfy({ $0 < 0x80 }) else {
                return nil
            }
            let unread = String(decoding: unread, as: UTF8.self)
            return unread.range(of: text).map { unread.utf8.distance(from: unread.startIndex, to: $0.upperBound) }
        }
    }

    /// Waits until the unread output matches `pattern`, then returns the output
    /// up to and including the match, and consumes it.
    @discardableResult
    public func expect(
        matching pattern: Regex<AnyRegexOutput>,
        timeout: Duration = .seconds(5),
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws -> String {
        let box = RegexBox(pattern)
        return try await read("a match", timeout: timeout, callSite: CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) { unread in
            let unread = String(decoding: unread, as: UTF8.self)
            return (try? box.regex.firstMatch(in: unread)).map { unread.utf8.distance(from: unread.startIndex, to: $0.range.upperBound) }
        }
    }

    /// Waits for the next complete line and returns it without its newline.
    public func readLine(
        timeout: Duration = .seconds(5),
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws -> String {
        let text = try await expect("\n", timeout: timeout, fileID: fileID, filePath: filePath, line: line, column: column)
        return String(text.dropLast())
    }

    // MARK: Lifetime

    /// For a process launched with `startSuspended`: waits until a debugger
    /// attaches, printing how to attach.
    public func waitForDebugger(timeout: Duration) async throws {
        try await holds.waitForDebugger(
            timeout: timeout,
            instructions: "  Attach with:  xcrun lldb -p \(processIdentifier)   (then `continue`)"
        )
        transcript.record("debugger attached")
    }

    /// Lets a process launched with `startSuspended` run, without a debugger.
    public func resume() {
        child.send(signal: SIGCONT)
    }

    /// Sends `signal` (SIGINT, say, to interrupt a REPL). Does nothing if the
    /// process has ended.
    public func send(signal: Int32) {
        child.send(signal: signal)
        transcript.record("signal", "\(signal)")
    }

    /// Waits for the process to exit and returns how it ended, or `nil` if it's
    /// still running after `timeout`. Time held in a debugger doesn't count.
    /// Once it returns, ``output`` and ``errorOutput`` are complete.
    @discardableResult
    public func waitForExit(timeout: Duration = .seconds(5)) async throws -> ProcessExit? {
        let exit = try await Polling.until(timeout, every: .milliseconds(20), startingEvery: .milliseconds(1), holds: holds) { () -> ProcessExit? in
            try await holds.waitWhilePaused()
            return child.exit
        }
        if exit != nil {
            try await waitForLastOutput()
        }
        return exit
    }

    /// Asks the process to end (SIGTERM), then kills it if it's still running
    /// after `grace`. One that's stopped, or under a debugger that would stop it
    /// at the signal, is killed straight away.
    public func terminate(grace: Duration = .seconds(2)) async {
        guard exit == nil else {
            return
        }
        let state = LocalProcessState.state(of: processIdentifier)
        if !state.isDebuggerAttached, state != .suspended {
            child.send(signal: SIGTERM)
            if await (try? Polling.until(grace, every: .milliseconds(20), startingEvery: .milliseconds(1)) { exit }) != nil {
                return
            }
        }
        child.send(signal: SIGKILL)
        _ = await (try? Polling.until(.seconds(2), every: .milliseconds(20), startingEvery: .milliseconds(1)) { exit })
    }

    // MARK: Private

    /// After the process ended: waits for what it wrote last. Briefly, since a
    /// process it started may still hold the pipes open.
    private func waitForLastOutput() async throws {
        _ = try await Polling.until(.seconds(1), every: .milliseconds(10), startingEvery: .milliseconds(1)) {
            buffer.withLock { $0.openPipes } == 0 ? true : nil
        }
    }

    /// Waits until `match` finds the end (a byte offset) of what it looks for in
    /// the unread output, and consumes the output up to there.
    private func read(
        _ description: String,
        timeout: Duration,
        callSite: CallSite,
        match: (ArraySlice<UInt8>) -> Int?
    ) async throws -> String {
        let clock = ContinuousClock()
        let started = clock.now
        var examined: Int?
        func find() -> String? {
            buffer.withLock { buffer -> String? in
                // Nothing new since the last look.
                guard buffer.output.bytes.count != examined else {
                    return nil
                }
                examined = buffer.output.bytes.count
                guard let end = match(buffer.unread) else {
                    return nil
                }
                defer { buffer.consumed += end }
                return String(decoding: buffer.unread.prefix(end), as: UTF8.self)
            }
        }
        enum Outcome {

            case found(String)
            case ended
        }
        let outcome = try await Polling.until(timeout, every: .milliseconds(10), startingEvery: .milliseconds(1), holds: holds) { () -> Outcome? in
            try await holds.waitWhilePaused()
            if let text = find() {
                return .found(text)
            }
            guard exit != nil else {
                return nil
            }
            // It ended: no more is coming, except what it wrote last.
            try await waitForLastOutput()
            return find().map(Outcome.found) ?? .ended
        }
        if case let .found(text) = outcome {
            transcript.record("receive", "\(Self.visible(text)) (\(Int((clock.now - started) / .milliseconds(1)))ms)")
            return text
        }
        let ended = exit.map { "before it \($0)" } ?? "within \(timeout)"
        let unread = unreadOutput
        let shown = unread.isEmpty ? "nothing" : "\"\(Self.visible(String(unread.suffix(300))))\""
        throw failure("didn't print \(description) \(ended). Unread output: \(shown).", callSite: callSite)
    }

    /// The offset just past the first `needle` in `haystack`.
    static func end(of needle: [UInt8], in haystack: ArraySlice<UInt8>) -> Int? {
        guard let first = needle.first else {
            return 0
        }
        var start = haystack.startIndex
        while let index = haystack[start...].firstIndex(of: first), index + needle.count <= haystack.endIndex {
            if haystack[index ..< index + needle.count].elementsEqual(needle) {
                return index + needle.count - haystack.startIndex
            }
            start = index + 1
        }
        return nil
    }

    private func failure(_ message: String, callSite: CallSite) -> InteractiveProcessError {
        var text = "\(holds.name) \(message)"
        let errors = errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        if !errors.isEmpty {
            text += "\nLast standard error:\n" + errors.split(separator: "\n").suffix(8).joined(separator: "\n")
        }
        transcript.record("failed", message)
        return InteractiveProcessError(message: text, callSite: callSite)
    }

    private func read(_ descriptor: Int32, into stream: WritableKeyPath<Buffer, UTF8Stream> & Sendable, on queue: DispatchQueue) {
        let reader = PipeReader(descriptor, queue: queue) { [buffer] data in
            buffer.withLock { $0[keyPath: stream].append(data) }
        } onEnd: { [buffer] in
            buffer.withLock {
                $0[keyPath: stream].finish()
                $0.openPipes -= 1
            }
        }
        readers.withLock { $0.append(reader) }
    }

    /// Text with newlines and tabs shown as escapes, for one-line logs.
    static func visible(_ text: String) -> String {
        text.replacingOccurrences(of: "\n", with: "\\n").replacingOccurrences(of: "\t", with: "\\t")
    }
}

/// `write`, which ``InteractiveProcess`` has a method of the same name as.
private func systemWrite(_ descriptor: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
    write(descriptor, bytes, count)
}

/// A failure talking to an ``InteractiveProcess``, at the caller's line.
public struct InteractiveProcessError: CallSiteError, Sendable {

    public var message: String
    public var callSite: CallSite?

    public var description: String {
        message
    }

    public init(message: String, callSite: CallSite?) {
        self.message = message
        self.callSite = callSite
    }
}

/// `Regex` isn't `Sendable`. Reads use it only inside the buffer's lock.
private final class RegexBox: @unchecked Sendable {

    let regex: Regex<AnyRegexOutput>

    init(_ regex: Regex<AnyRegexOutput>) {
        self.regex = regex
    }
}
