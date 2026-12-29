#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import CBridgeProcess
import Foundation

/// A child process someone spawned: reaps it when it ends, keeps how it ended,
/// and never signals its pid after that.
///
/// A pid belongs to a process only until it's reaped. Then the system may give
/// it to an unrelated one. So reaping and signaling share a lock here, and
/// ``send(signal:)`` does nothing once the process has ended.
public final class ChildProcess: Sendable {

    private struct State {

        var exit: ProcessExit?
        var observers: [@Sendable (ProcessExit) -> Void] = []
    }

    public let processIdentifier: pid_t
    private let state = Locked(State())

    /// How the process ended, or `nil` while it runs.
    public var exit: ProcessExit? {
        state.value.exit
    }

    /// Takes over a child of this process that nothing else waits for, such as
    /// one from ``Command/spawnDetached(_:_:environment:log:startSuspended:)``.
    public init(processIdentifier pid: pid_t) {
        processIdentifier = pid
        // One mostly idle thread per child: the only way to wait for a process
        // that works the same on macOS and Linux.
        let thread = Thread { [state] in
            while true {
                _ = cbp_wait_for_exit(pid)
                // Never waits with the lock held: everyone asking about the process would too.
                let ended = state.withLock { state -> (ProcessExit, [@Sendable (ProcessExit) -> Void])? in
                    var status: Int32 = 0
                    let result = waitpid(pid, &status, WNOHANG)
                    guard result == pid || (result < 0 && errno != EINTR) else {
                        return nil
                    }
                    // -1 when something else reaped it, taking its status along.
                    let exit = result == pid ? ProcessExit(waitStatus: status) : .exited(-1)
                    state.exit = exit
                    defer { state.observers = [] }
                    return (exit, state.observers)
                }
                if let (exit, observers) = ended {
                    observers.forEach { $0(exit) }
                    return
                }
                usleep(1000)
            }
        }
        thread.name = "ChildProcess \(pid)"
        thread.stackSize = 256 * 1024
        thread.start()
    }

    /// Sends `signal`, unless the process has ended. Returns whether it was sent.
    @discardableResult
    public func send(signal: Int32) -> Bool {
        state.withLock { $0.exit == nil && kill(processIdentifier, signal) == 0 }
    }

    /// Calls `body` once the process has ended (at once, if it has).
    public func onExit(_ body: @escaping @Sendable (ProcessExit) -> Void) {
        let exit = state.withLock { state -> ProcessExit? in
            if state.exit == nil {
                state.observers.append(body)
            }
            return state.exit
        }
        if let exit {
            body(exit)
        }
    }
}

/// How a process ended.
public enum ProcessExit: Sendable, Equatable, CustomStringConvertible {

    case exited(Int32)
    case signaled(Int32)

    public var description: String {
        switch self {
        case let .exited(status):
            return "exited with status \(status)"
        case let .signaled(signal):
            let names = [
                SIGHUP: "SIGHUP", SIGINT: "SIGINT", SIGQUIT: "SIGQUIT", SIGILL: "SIGILL", SIGTRAP: "SIGTRAP",
                SIGABRT: "SIGABRT", SIGBUS: "SIGBUS", SIGFPE: "SIGFPE", SIGKILL: "SIGKILL", SIGSEGV: "SIGSEGV",
                SIGPIPE: "SIGPIPE", SIGALRM: "SIGALRM", SIGTERM: "SIGTERM",
            ]
            return "was killed by \(names[signal] ?? "signal \(signal)")"
        }
    }

    /// As a shell reports it: the exit status, or 128 plus the signal.
    public var status: Int32 {
        switch self {
        case let .exited(status): status
        case let .signaled(signal): 128 + signal
        }
    }

    public init(waitStatus status: Int32) {
        // WIFEXITED / WEXITSTATUS / WTERMSIG are macros Swift doesn't import.
        let signal = status & 0x7F
        self = signal == 0 ? .exited((status >> 8) & 0xFF) : .signaled(signal)
    }
}
