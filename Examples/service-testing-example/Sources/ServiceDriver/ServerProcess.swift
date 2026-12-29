import BridgeCore
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// A server program and how to start it in a slot.
public struct ServerExecutable: Sendable {

    public var name: String
    public var path: URL
    public var environment: [String: String]
    /// Its command-line arguments for a slot: where to listen, where its files go.
    public var arguments: @Sendable (ServerSlot) -> [String]

    public var isBuilt: Bool {
        FileManager.default.isExecutableFile(atPath: path.path)
    }

    public init(name: String, path: URL, environment: [String: String] = [:], arguments: @escaping @Sendable (ServerSlot) -> [String]) {
        self.name = name
        self.path = path
        self.environment = environment
        self.arguments = arguments
    }
}

/// A server running in a leased slot: a child process of the test, with its
/// output in a log, its debugger state from the kernel, and a transcript of
/// everything sent to it.
public final class ServerProcess: Sendable {

    public let executable: ServerExecutable
    public let slot: ServerSlot
    public let processIdentifier: pid_t
    /// The server's stdout and stderr.
    public let log: URL
    /// Holds requests while a debugger has the server stopped, and keeps that
    /// time off the clock of waits in progress.
    public let holds: HoldGate
    /// Every launch, connection, and request, with timing.
    public let transcript: Transcript
    private let child: ChildProcess

    /// For messages: `kv-server (pid 123, port 7400)`.
    public var name: String {
        "\(executable.name) (pid \(processIdentifier), port \(slot.port))"
    }

    /// How the server ended, or `nil` while it's running.
    public var exit: ProcessExit? {
        child.exit
    }

    /// Whether it's running, and whether a debugger has it stopped.
    public var state: TargetState {
        get async { await holds.state() }
    }

    public var logText: String {
        (try? String(contentsOf: log, encoding: .utf8)) ?? ""
    }

    var isPausedInDebugger: Bool {
        LocalProcessState.state(of: processIdentifier) == .pausedInDebugger
    }

    private init(executable: ServerExecutable, slot: ServerSlot, processIdentifier pid: pid_t, log: URL, transcript: Transcript) {
        self.executable = executable
        self.slot = slot
        self.processIdentifier = pid
        self.log = log
        self.transcript = transcript
        self.holds = HoldGate(
            name: "\(executable.name) (pid \(pid))",
            state: LocalProcessState(processIdentifier: pid),
            noticeSource: "ServiceDriver"
        )
        // Reaps the server when it ends, and keeps how it ended for error messages.
        child = ChildProcess(processIdentifier: pid)
        let name = executable.name
        child.onExit { transcript.record("\(name) \($0)") }
    }

    /// Launches the server in `slot` and waits until it accepts connections.
    /// With `waitForDebugger`, it starts suspended, publishes a debug-session
    /// file, and waits for a debugger to attach first.
    public static func launch(
        _ executable: ServerExecutable,
        in slot: ServerSlot,
        log: URL,
        waitForDebugger: Bool = false,
        attachTimeout: Duration = ServiceSettings.attachTimeout,
        startupTimeout: Duration = .seconds(10),
        transcript: Transcript = Transcript()
    ) async throws -> ServerProcess {
        let process: ServerProcess
        do {
            let pid = try await transcript.measure("launch", "\(executable.name) on port \(slot.port)") {
                try Command.spawnDetached(
                    executable.path.path,
                    executable.arguments(slot),
                    environment: executable.environment,
                    log: log,
                    startSuspended: waitForDebugger
                )
            }
            process = ServerProcess(executable: executable, slot: slot, processIdentifier: pid, log: log, transcript: transcript)
        } catch {
            throw ServiceError(.launchFailed, "Couldn't launch \(executable.name): \(error)")
        }
        do {
            if waitForDebugger {
                try await process.waitForDebugger(timeout: attachTimeout)
            }
            try await process.waitUntilListening(timeout: startupTimeout)
        } catch {
            await withoutCancellation { await process.stop() }
            throw error
        }
        return process
    }

    /// Stops the server: SIGTERM, then SIGKILL if it's still running after
    /// `grace`. A server under a debugger gets SIGKILL straight away, since the
    /// debugger would stop it at the signal instead.
    public func stop(grace: Duration = .seconds(2)) async {
        guard exit == nil else {
            return
        }
        await transcript.measure("stop", name) {
            let state = LocalProcessState.state(of: processIdentifier)
            if state.isDebuggerAttached || state == .suspended {
                child.send(signal: SIGKILL)
            } else {
                child.send(signal: SIGTERM)
                if await waitForExit(timeout: grace) == nil {
                    child.send(signal: SIGKILL)
                }
            }
            _ = await waitForExit(timeout: .seconds(5))
        }
    }

    /// Waits up to `timeout` for the server to end, and returns how it did.
    public func waitForExit(timeout: Duration) async -> ProcessExit? {
        try? await Polling.until(timeout, every: .milliseconds(10)) { self.exit }
    }

    /// The end of the log, for error messages.
    public func logTail(_ count: Int = 12) -> String {
        let lines = logText.split(separator: "\n").suffix(count)
        return lines.isEmpty ? "(\(log.lastPathComponent) is empty)" : "Last lines of \(log.lastPathComponent):\n" + lines
            .joined(separator: "\n")
    }

    /// For contexts that can't await, like a connection's queue.
    func waitForExitSynchronously(timeout: Duration) -> ProcessExit? {
        let ended = DispatchSemaphore(value: 0)
        child.onExit { _ in ended.signal() }
        _ = ended.wait(timeout: .now() + .milliseconds(Int(timeout / .milliseconds(1))))
        return exit
    }

    private func waitUntilListening(timeout: Duration) async throws {
        let listening = try await Polling.until(timeout, every: .milliseconds(20), holds: holds) { () -> Bool? in
            try await holds.waitWhilePaused()
            if let exit = self.exit {
                throw ServiceError(.launchFailed, "\(name) \(exit) while starting.\n\(logTail())")
            }
            return Sockets.connect(toPort: slot.port).map { Sockets.close($0) } != nil ? true : nil
        }
        guard listening != nil else {
            throw ServiceError(.launchFailed, "\(name) wasn't accepting connections within \(timeout).\n\(logTail())")
        }
        transcript.record("listening", "port \(slot.port)")
    }

    /// Publishes the waiting server for tools (`swift test` holds back test
    /// output until the run ends, so printed instructions arrive too late for a
    /// script), then waits for a debugger.
    private func waitForDebugger(timeout: Duration) async throws {
        let directory = ServiceSettings.debugSessionsDirectory
        let session = directory.appendingPathComponent("\(executable.name)-\(processIdentifier).json")
        let command = ["lldb", "-p", "\(processIdentifier)"]
        let record: [String: Any] = ["server": executable.name, "pid": Int(processIdentifier), "port": Int(slot.port), "command": command]
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? JSONSerialization.data(withJSONObject: record).write(to: session, options: .atomic)
        defer { try? FileManager.default.removeItem(at: session) }
        do {
            try await holds.waitForDebugger(timeout: timeout, instructions: "  " + command.joined(separator: " "))
        } catch let error as HoldError {
            throw ServiceError(.launchFailed, error.description)
        }
        transcript.record("debugger attached")
    }
}
