import Foundation
#if canImport(Darwin)
import Darwin
#endif
#if canImport(UIKit)
import UIKit
#endif

/// Tells UIDriver when the app is busy, so a test's actions and reads wait
/// until it's idle instead of the test waiting for loading to finish.
///
/// Call ``startIfRequested(environment:)`` once, early (in the app's `init`).
/// It does nothing unless UIDriver launched the app with idle
/// synchronization (`.uiTest(waitsForIdle: true)`), which passes the socket
/// to serve on in `UIDRIVER_IDLE_SOCKET`. Then mark work that should hold
/// tests back:
///
/// ```swift
/// let tasks = try await UIDriverIdle.track("loading tasks") { try await api.tasks() }
/// ```
///
/// The app is busy while any such work is in flight, while its main thread
/// doesn't answer within a second, and (with UIKit) while Core Animation
/// animations run, other than ones that repeat forever (activity indicators).
public enum UIDriverIdle {

    /// The environment variable UIDriver passes the beacon's socket path in.
    public static let environmentKey = "UIDRIVER_IDLE_SOCKET"

    /// Starts serving idle state on the socket in `UIDRIVER_IDLE_SOCKET`, if
    /// it's set. Returns whether it started.
    @discardableResult
    public static func startIfRequested(environment: [String: String] = ProcessInfo.processInfo.environment) -> Bool {
        guard let path = environment[environmentKey], !path.isEmpty else {
            return false
        }
        return IdleBeacon.shared.start(path: path)
    }

    /// Marks the start of work that should hold tests back. The app is busy
    /// until ``BusyToken/end()``.
    public static func begin(_ reason: String) -> BusyToken {
        BusyWork.shared.begin(reason)
    }

    /// Runs `work`, with the app busy for `reason` meanwhile. `work` runs in
    /// the caller's isolation (on the main actor, from a view).
    public static func track<T>(
        _ reason: String,
        isolation: isolated (any Actor)? = #isolation,
        _ work: () async throws -> sending T
    ) async rethrows -> T {
        let token = begin(reason)
        defer { token.end() }
        return try await work()
    }

    /// Runs `work`, with the app busy for `reason` meanwhile.
    public static func track<T>(_ reason: String, _ work: () throws -> T) rethrows -> T {
        let token = begin(reason)
        defer { token.end() }
        return try work()
    }

    /// Whether the app is idle now, and what keeps it busy if not: what the
    /// beacon answers. On the main thread.
    @MainActor
    public static func status() -> (isIdle: Bool, reasons: [String]) {
        var reasons = BusyWork.shared.reasons
        #if canImport(UIKit) && !os(watchOS)
        if CoreAnimationActivity.hasFiniteAnimations() {
            reasons.append("animations")
        }
        #endif
        return (reasons.isEmpty, reasons)
    }

    /// The beacon's reply line for ``status()``.
    @MainActor
    static func reply() -> String {
        let status = status()
        return status.isIdle ? "idle" : (["busy"] + status.reasons.map { $0.replacingOccurrences(of: "\t", with: " ") }).joined(separator: "\t")
    }
}

/// Work in flight, from ``UIDriverIdle/begin(_:)``. Ending it twice is harmless.
public final class BusyToken: Sendable {

    private let id: UInt64

    init(id: UInt64) {
        self.id = id
    }

    public func end() {
        BusyWork.shared.end(id)
    }
}

final class BusyWork: @unchecked Sendable {

    static let shared = BusyWork()

    private let lock = NSLock()
    private var next: UInt64 = 0
    private var work: [UInt64: String] = [:]

    func begin(_ reason: String) -> BusyToken {
        lock.withLock {
            next += 1
            work[next] = reason
            return BusyToken(id: next)
        }
    }

    func end(_ id: UInt64) {
        lock.withLock { _ = work.removeValue(forKey: id) }
    }

    /// Each reason once, in the order the work began.
    var reasons: [String] {
        lock.withLock {
            var seen = Set<String>()
            return work.sorted { $0.key < $1.key }.map(\.value).filter { seen.insert($0).inserted }
        }
    }
}

#if canImport(UIKit) && !os(watchOS)
@MainActor
enum CoreAnimationActivity {

    /// Whether any window's layers have an animation that will end on its own.
    static func hasFiniteAnimations() -> Bool {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .filter { !$0.isHidden }
        return windows.contains { hasFiniteAnimations($0.layer) }
    }

    private static func hasFiniteAnimations(_ layer: CALayer) -> Bool {
        for key in layer.animationKeys() ?? [] {
            guard let animation = layer.animation(forKey: key) else { continue }
            // Repeating forever (a spinner) never settles. One left in place when
            // done (removedOnCompletion off) would read as busy forever.
            let forever = animation.repeatCount.isInfinite || animation.repeatDuration.isInfinite || animation.duration.isInfinite
            if !forever, animation.isRemovedOnCompletion {
                return true
            }
        }
        return (layer.sublayers ?? []).contains { hasFiniteAnimations($0) }
    }
}
#endif

/// Serves `status\n` requests on a Unix socket, answering from the main thread.
final class IdleBeacon: @unchecked Sendable {

    static let shared = IdleBeacon()

    private let lock = NSLock()
    private var listening: Int32 = -1

    func start(path: String) -> Bool {
        lock.withLock {
            guard listening < 0 else {
                return true
            }
            let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
            guard descriptor >= 0 else {
                return false
            }
            var address = sockaddr_un()
            address.sun_family = sa_family_t(AF_UNIX)
            guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
                close(descriptor)
                return false
            }
            withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8 + [0]) }
            unlink(path)
            let bound = withUnsafePointer(to: &address) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
            }
            guard bound == 0, listen(descriptor, 4) == 0 else {
                NSLog("UIDriverIdle: couldn't serve on %@: %s", path, strerror(errno))
                close(descriptor)
                return false
            }
            listening = descriptor
            let thread = Thread { [descriptor] in Self.accept(on: descriptor) }
            thread.name = "UIDriverIdle"
            thread.start()
            return true
        }
    }

    private static func accept(on descriptor: Int32) {
        while true {
            let client = Darwin.accept(descriptor, nil, nil)
            guard client >= 0 else {
                if errno == EINTR { continue }
                return
            }
            var yes: Int32 = 1
            setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
            let thread = Thread { serve(client) }
            thread.name = "UIDriverIdle client"
            thread.start()
        }
    }

    private static func serve(_ client: Int32) {
        defer { close(client) }
        var line: [UInt8] = []
        var byte: UInt8 = 0
        while read(client, &byte, 1) == 1 {
            guard byte == UInt8(ascii: "\n") else {
                line.append(byte)
                continue
            }
            let request = String(decoding: line, as: UTF8.self)
            line.removeAll()
            let reply = request == "status" ? DispatchQueue.main.sync { MainActor.assumeIsolated { UIDriverIdle.reply() } } : "error\tunknown request"
            let bytes = Array((reply + "\n").utf8)
            guard bytes.withUnsafeBytes({ write(client, $0.baseAddress, $0.count) }) == bytes.count else {
                return
            }
        }
    }
}
