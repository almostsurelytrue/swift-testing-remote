import CBridgeProcess
import Foundation

/// What's known about an external target's process, in particular whether a
/// debugger has it stopped.
public enum TargetState: Sendable, Equatable, CustomStringConvertible {

    case running
    /// A debugger is attached and the target is running.
    case runningUnderDebugger
    /// A debugger is attached and has the target stopped.
    case pausedInDebugger
    /// Stopped with no debugger attached: launched to wait for one, stopped
    /// with SIGSTOP, or suspended by its OS.
    case suspended
    case notRunning

    public var isDebuggerAttached: Bool {
        self == .runningUnderDebugger || self == .pausedInDebugger
    }

    public var description: String {
        switch self {
        case .running: "running"
        case .runningUnderDebugger: "running under a debugger"
        case .pausedInDebugger: "paused in a debugger"
        case .suspended: "suspended"
        case .notRunning: "not running"
        }
    }
}

/// Reports a target's state. Implementations differ by how the target runs:
/// ``LocalProcessState`` asks the kernel about a local process, and
/// ``JDWPDebugProxy`` watches a JVM's debugger traffic.
public protocol TargetStateProvider: Sendable {

    func currentState() async -> TargetState
}

/// The state of a process on this machine, from the kernel. On macOS,
/// `P_TRACED` says a debugger is attached, and the Mach task's suspend count
/// says it's stopped. On Linux, `/proc/<pid>/status` says both.
/// (On macOS, the process status reads "running" at a breakpoint. The suspend count is
/// the reliable signal.) Covers iOS and tvOS simulator apps, which are Mac
/// processes, as well as Mac apps and tools.
public struct LocalProcessState: TargetStateProvider {

    public let processIdentifier: Int32

    public init(processIdentifier: Int32) {
        self.processIdentifier = processIdentifier
    }

    public static func state(of pid: Int32) -> TargetState {
        let info = cbp_process_info(pid)
        switch (info.exists, info.traced, info.suspendCount > 0) {
        case (false, _, _): return .notRunning
        case (true, true, true): return .pausedInDebugger
        case (true, true, false): return .runningUnderDebugger
        case (true, false, true): return .suspended
        case (true, false, false): return .running
        }
    }

    public func currentState() -> TargetState {
        Self.state(of: processIdentifier)
    }
}

/// Holds operations on a target while a debugger has it paused, and keeps
/// the held time off the clock of waits in progress.
///
/// A stopped target can't answer requests, so a test that kept polling would
/// time out while someone sat at a breakpoint. Callers check the gate before
/// each request (``waitWhilePaused()``) and pass it to ``Polling/until(_:every:holds:_:)``,
/// whose deadline moves out by however long the gate held.
public final class HoldGate: Sendable {

    /// The stretches of time the gate held, merged where they touch, so that
    /// waits held together count the same pause once.
    private struct Holds {

        var spans: [(start: ContinuousClock.Instant, end: ContinuousClock.Instant)] = []
        /// Whether the pause in progress has been announced.
        var announced = false

        mutating func add(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) {
            var (start, end) = (start, end)
            var index = spans.endIndex
            while index > 0, spans[index - 1].end >= start {
                index -= 1
                if spans[index].start <= end {
                    start = min(start, spans[index].start)
                    end = max(end, spans[index].end)
                    spans.remove(at: index)
                }
            }
            spans.insert((start, end), at: index)
        }

        func total(since: ContinuousClock.Instant?) -> Duration {
            spans.reduce(.zero) { total, span in
                let start = since.map { max($0, span.start) } ?? span.start
                return span.end > start ? total + (span.end - start) : total
            }
        }
    }

    /// How notices name the target, like "dev.example.App (pid 123)".
    public let name: String
    /// Labels the gate's notices.
    public let noticeSource: String
    private let provider: any TargetStateProvider
    private let holds = Locked(Holds())

    /// Total time spent held so far. Waits held at the same time count once.
    public var heldTime: Duration {
        holds.withLock { $0.total(since: nil) }
    }

    public init(name: String, state provider: any TargetStateProvider, noticeSource: String = "UIDriver") {
        self.name = name
        self.provider = provider
        self.noticeSource = noticeSource
    }

    /// Time spent held since `start`.
    public func heldTime(since start: ContinuousClock.Instant) -> Duration {
        holds.withLock { $0.total(since: start) }
    }

    public func state() async -> TargetState {
        await provider.currentState()
    }

    public func isPaused() async -> Bool {
        await provider.currentState() == .pausedInDebugger
    }

    /// Counts the last `duration` as held: time that was lost to a pause some
    /// other way (a request that was in flight when the target stopped, say).
    public func recordHeld(_ duration: Duration) {
        let now = ContinuousClock.now
        holds.withLock { $0.add(from: now - duration, to: now) }
    }

    /// Returns once the target isn't paused in a debugger. Pauses longer than a
    /// second are announced. Debuggers also stop targets briefly on their own.
    public func waitWhilePaused() async throws {
        guard await isPaused() else {
            return
        }
        let clock = ContinuousClock()
        let start = clock.now
        var counted = start
        // Counted as it goes, so other waits' deadlines move along too.
        func count() {
            let now = clock.now
            holds.withLock { $0.add(from: counted, to: now) }
            counted = now
        }
        defer { count() }
        while await isPaused() {
            if clock.now - start > .seconds(1), holds.withLock({ holds in
                defer { holds.announced = true }
                return !holds.announced
            }) {
                Notices.post("\(name) is paused in the debugger. Waits are on hold until it continues.", from: noticeSource)
            }
            try await Task.sleep(for: .milliseconds(100))
            count()
        }
        if holds.withLock({ holds in
            defer { holds.announced = false }
            return holds.announced
        }) {
            Notices.post(
                "\(name) continued after \((clock.now - start).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)))).",
                from: noticeSource
            )
        }
    }

    /// For a target launched to wait for a debugger: prints `instructions`, then
    /// waits until a debugger has attached.
    public func waitForDebugger(timeout: Duration, instructions: String) async throws {
        Notices.post("\(name) is waiting for a debugger.\n\(instructions)", from: noticeSource)
        let attached = try await Polling.until(timeout, every: .milliseconds(250)) { () -> Bool? in
            switch await provider.currentState() {
            case .runningUnderDebugger, .pausedInDebugger: true
            case .notRunning: throw HoldError("\(name) exited while waiting for a debugger")
            default: nil
            }
        }
        guard attached != nil else {
            throw HoldError("No debugger attached to \(name) within \(timeout)")
        }
    }
}

public struct HoldError: Error, CustomStringConvertible, Sendable {

    public var description: String

    public init(_ description: String) {
        self.description = description
    }
}

public enum Polling {

    /// Calls `attempt` until it returns a value or `timeout` passes. Always
    /// tries at least once, and stops early if the task is cancelled. Time the
    /// `holds` gate spends holding (the target sitting at a breakpoint) extends
    /// the deadline.
    ///
    /// - Parameter startingEvery: The first interval, which then doubles up to
    ///   `interval`: notices something that's usually quick right away, without
    ///   asking that often for long. `nil` uses `interval` throughout.
    public static func until<Value>(
        _ timeout: Duration,
        every interval: Duration = .milliseconds(100),
        startingEvery: Duration? = nil,
        holds gate: HoldGate? = nil,
        _ attempt: () async throws -> Value?
    ) async throws -> Value? {
        let clock = ContinuousClock()
        let started = clock.now
        var pause = min(startingEvery ?? interval, interval)
        while true {
            if let value = try await attempt() {
                return value
            }
            let held = gate?.heldTime(since: started) ?? .zero
            let remaining = started + timeout + held - clock.now
            if remaining <= .zero {
                return nil
            }
            try await Task.sleep(for: min(pause, remaining))
            pause = min(pause * 2, interval)
        }
    }
}
