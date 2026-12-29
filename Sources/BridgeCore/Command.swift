#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

public struct CommandResult: Sendable {

    /// How the command ended.
    public var exit: ProcessExit
    public var standardOutput: Data
    public var standardError: Data

    /// The exit status, or 128 plus the signal that killed it, as in a shell.
    public var status: Int32 {
        exit.status
    }

    public var output: String {
        String(decoding: standardOutput, as: UTF8.self)
    }

    public var errorOutput: String {
        String(decoding: standardError, as: UTF8.self)
    }
}

public struct CommandError: Error, CustomStringConvertible, Sendable {

    public var command: String
    public var result: CommandResult

    public var description: String {
        let details = [result.errorOutput, result.output]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? "no output"
        return "`\(command)` \(result.exit): \(details)"
    }
}

/// A command that didn't finish within its timeout. It was terminated
/// (SIGTERM, then SIGKILL two seconds later). `result` holds what it printed.
public struct CommandTimeoutError: Error, CustomStringConvertible, Sendable {

    public var command: String
    public var timeout: Duration
    public var result: CommandResult

    public var description: String {
        let output = [result.errorOutput, result.output]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty }
            .map { " Last output: \($0.suffix(400))" } ?? ""
        return "`\(command)` didn't finish within \(timeout) and was stopped.\(output)"
    }
}

/// Runs the tools that talk to an external system (`xcrun simctl`, `adb`, …).
public enum Command {

    /// Sets spawn attributes so the child starts with every signal at its
    /// default action and none blocked. Ignored signals survive `exec`, and test
    /// runners (and ``ExitCleanup``) ignore some, which would make a child
    /// immune to Ctrl-C or SIGTERM. Use with `POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK`.
    public static func resetSignals(_ attributes: inout SpawnAttributes) {
        var all = sigset_t()
        sigfillset(&all)
        posix_spawnattr_setsigdefault(&attributes, &all)
        var none = sigset_t()
        sigemptyset(&none)
        posix_spawnattr_setsigmask(&attributes, &none)
    }

    /// Runs a process to completion. Nothing blocks while it runs, so slow tools
    /// never hold up Swift's cooperative pool, or each other.
    ///
    /// - Parameters:
    ///   - input: Written to the process's standard input, which is then
    ///     closed. Without it, standard input is `/dev/null`.
    ///   - timeout: How long the process may run. When it passes, the process
    ///     is terminated and ``CommandTimeoutError`` is thrown. `nil` waits
    ///     indefinitely.
    ///
    /// Cancelling the calling task terminates the process and throws
    /// `CancellationError`. To run a command from a task that may already be
    /// cancelled (teardown after a time limit, say), use
    /// ``withoutCancellation(_:)``.
    public static func run(
        _ executable: String,
        _ arguments: [String],
        environment: [String: String] = [:],
        workingDirectory: URL? = nil,
        input: Data? = nil,
        timeout: Duration? = nil,
        allowFailure: Bool = false
    ) async throws -> CommandResult {
        try Task.checkCancellation()
        let execution = try Execution(executable, arguments, environment: environment, workingDirectory: workingDirectory, input: input, timeout: timeout)
        // The process already runs, so a cancellation at any point finds it.
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                execution.onFinish { continuation.resume(returning: $0) }
            }
        } onCancel: {
            execution.cancel()
        }
        if execution.wasCancelled {
            throw CancellationError()
        }
        return try execution.check(result, allowFailure: allowFailure)
    }

    /// Blocks until the process exits (or `timeout` passes, which throws
    /// ``CommandTimeoutError``), whatever its status. For contexts without
    /// async, like `atexit`.
    public static func runSynchronously(
        _ executable: String,
        _ arguments: [String],
        environment: [String: String] = [:],
        workingDirectory: URL? = nil,
        input: Data? = nil,
        timeout: Duration? = nil
    ) throws -> CommandResult {
        let execution = try Execution(executable, arguments, environment: environment, workingDirectory: workingDirectory, input: input, timeout: timeout)
        let result = Locked<CommandResult?>(nil)
        let finished = DispatchSemaphore(value: 0)
        execution.onFinish {
            result.value = $0
            finished.signal()
        }
        finished.wait()
        return try execution.check(result.value!, allowFailure: true)
    }

    /// One run of a process, which another thread can cancel. Its events (output,
    /// the exit, the timeout) all arrive on one queue.
    private final class Execution: Sendable {

        private struct State {

            var cancelled = false
            var timedOut = false
            var openPipes = 2
            var output = Data()
            var errorOutput = Data()
            var result: CommandResult?
            var completion: (@Sendable (CommandResult) -> Void)?
        }

        private let command: String
        private let timeout: Duration?
        private let child: ChildProcess
        private let queue = DispatchQueue(label: "BridgeCore.Command")
        private let state = Locked(State())
        private let readers = Locked<[PipeReader]>([])
        private let writer: PipeWriter?

        var wasCancelled: Bool {
            state.value.cancelled
        }

        init(
            _ executable: String,
            _ arguments: [String],
            environment: [String: String],
            workingDirectory: URL?,
            input: Data?,
            timeout: Duration?
        ) throws {
            command = ([executable] + arguments).joined(separator: " ")
            self.timeout = timeout
            let pipes = try PipeEnds.make(input == nil ? 2 : 3)
            let (output, error, standardInput) = (pipes[0], pipes[1], pipes.dropFirst(2).first)
            do {
                child = try ChildProcess(processIdentifier: Spawn.process(
                    executable,
                    arguments,
                    environment: environment,
                    workingDirectory: workingDirectory?.path,
                    fileActions: [
                        standardInput.map { .dup2($0.read, 0) } ?? .open(0, "/dev/null", O_RDONLY, 0),
                        .dup2(output.write, 1),
                        .dup2(error.write, 2),
                    ]
                ))
            } catch {
                pipes.forEach { $0.closeBoth() }
                throw error
            }
            close(output.write)
            close(error.write)
            if let input, let standardInput {
                close(standardInput.read)
                writer = PipeWriter(standardInput.write, data: input, queue: queue)
            } else {
                writer = nil
            }

            // Read both pipes as data arrives, so neither can fill up and stall the
            // child, and so a stopped child's output is still collected.
            let ended: @Sendable () -> Void = { [weak self] in
                self?.state.withLock { $0.openPipes -= 1 }
                self?.finishIfDone()
            }
            readers.value = [
                PipeReader(output.read, queue: queue, onData: { [state] data in state.withLock { $0.output.append(contentsOf: data) } }, onEnd: ended),
                PipeReader(error.read, queue: queue, onData: { [state] data in state.withLock { $0.errorOutput.append(contentsOf: data) } }, onEnd: ended),
            ]
            child.onExit { [weak self, queue] _ in
                queue.async { [weak self] in self?.finishIfDone() }
                // A grandchild that inherited the pipes (a daemon a tool started) can
                // keep them open after the process exits. Don't wait on it for long.
                queue.asyncAfter(deadline: .now() + 2) { [weak self] in self?.finishIfDone(waitingForOutput: false) }
            }
            if let timeout {
                queue.asyncAfter(deadline: .now() + timeout.timeInterval) { [weak self] in
                    guard let self, child.exit == nil else { return }
                    state.withLock { $0.timedOut = true }
                    stop()
                }
            }
        }

        deinit {
            readers.value.forEach { $0.cancel() }
            writer?.cancel()
        }

        /// Calls `completion` once, when the process has ended and its output is in.
        func onFinish(_ completion: @escaping @Sendable (CommandResult) -> Void) {
            let result = state.withLock { state -> CommandResult? in
                if state.result == nil {
                    state.completion = completion
                }
                return state.result
            }
            if let result {
                completion(result)
            }
        }

        func cancel() {
            state.withLock { $0.cancelled = true }
            stop()
        }

        /// Throws if the command timed out, or failed when it mustn't.
        func check(_ result: CommandResult, allowFailure: Bool) throws -> CommandResult {
            if state.value.timedOut, let timeout {
                throw CommandTimeoutError(command: command, timeout: timeout, result: result)
            }
            guard allowFailure || result.status == 0 else {
                throw CommandError(command: command, result: result)
            }
            return result
        }

        private func finishIfDone(waitingForOutput: Bool = true) {
            guard let exit = child.exit else {
                return
            }
            let finished = state.withLock { state -> (CommandResult, (@Sendable (CommandResult) -> Void)?)? in
                guard state.result == nil, state.openPipes == 0 || !waitingForOutput else {
                    return nil
                }
                let result = CommandResult(exit: exit, standardOutput: state.output, standardError: state.errorOutput)
                state.result = result
                defer { state.completion = nil }
                return (result, state.completion)
            }
            if let (result, completion) = finished {
                readers.value.forEach { $0.cancel() }
                writer?.cancel()
                completion?(result)
            }
        }

        /// SIGTERM, then SIGKILL if it's still running two seconds later.
        private func stop() {
            child.send(signal: SIGTERM)
            queue.asyncAfter(deadline: .now() + 2) { [child] in child.send(signal: SIGKILL) }
        }
    }

    /// Starts a long-lived process (an emulator, a server) in its own session,
    /// so it outlives this process and isn't hit by signals sent to its
    /// process group. Output goes to `log`. Returns its pid.
    ///
    /// With `startSuspended`, it starts with its task suspended, before running
    /// any code, so a debugger can attach first (``LocalProcessState`` reports
    /// it as `.suspended` until one does).
    ///
    /// It's still a child of this process: wrap the pid in a ``ChildProcess`` to
    /// reap it and learn when it ends. Until something does, `kill(pid, 0)`
    /// succeeds even after it has ended.
    @discardableResult
    public static func spawnDetached(
        _ executable: String,
        _ arguments: [String],
        environment: [String: String] = [:],
        log: URL,
        startSuspended: Bool = false
    ) throws -> pid_t {
        // The process inherits only the descriptors set up here, not the test
        // process's sockets or files, which it would otherwise keep open for as
        // long as it runs.
        do {
            return try Spawn.process(
                executable,
                arguments,
                environment: environment,
                fileActions: [
                    .open(0, "/dev/null", O_RDONLY, 0),
                    .open(1, log.path, O_WRONLY | O_CREAT | O_TRUNC, 0o644),
                    .dup2(1, 2),
                ],
                newSession: true,
                startSuspended: startSuspended
            )
        } catch let error as SpawnError {
            throw CommandError(
                command: ([executable] + arguments).joined(separator: " "),
                result: CommandResult(
                    exit: .exited(error.status),
                    standardOutput: Data(),
                    standardError: Data(String(cString: strerror(error.status)).utf8)
                )
            )
        }
    }
}

/// Runs `body` to its end even if the calling task is cancelled meanwhile, or
/// already was.
///
/// Cancellation reaches everything a task awaits, so in a test stopped by its
/// time limit, teardown (commands, timed waits) would fail at its first step
/// and leave the target running. This gives it a task of its own, which keeps
/// the caller's task-local values.
public func withoutCancellation<Result: Sendable>(_ body: @escaping @Sendable () async -> Result) async -> Result {
    await Task { await body() }.value
}

public extension Duration {

    /// Seconds, for Foundation and Dispatch APIs.
    var timeInterval: TimeInterval {
        Double(components.seconds) + Double(components.attoseconds) / 1e18
    }
}
