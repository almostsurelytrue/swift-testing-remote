import BridgeCore
import Foundation
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// Idle synchronization with the app: an app that links UIDriver's idle
// beacon (`UIDriverApp`: `UIDriverIdle` for iOS, `UIDriverIdle.java`
// for Android) serves whether it's busy (work it marked, its main thread, its
// animations) on a local socket. With `LaunchOptions.waitsForIdle`, every
// action and read waits until the app says it's idle, so tests don't need
// waits for loading to finish.

/// What the app's idle beacon reports.
public struct AppIdleStatus: Sendable, Hashable, CustomStringConvertible {

    public var isIdle: Bool
    /// What keeps it busy: names the app gave its work ("loading tasks"),
    /// "main thread", "animations".
    public var reasons: [String]

    public static let idle = Self(isIdle: true, reasons: [])

    public init(isIdle: Bool, reasons: [String] = []) {
        self.isIdle = isIdle
        self.reasons = reasons
    }

    /// Parses a beacon reply: `idle`, or `busy` and tab-separated reasons.
    public init?(reply: String) {
        let fields = reply.trimmingCharacters(in: .newlines).split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        switch fields.first {
        case "idle": self.init(isIdle: true)
        case "busy": self.init(isIdle: false, reasons: fields.dropFirst().filter { !$0.isEmpty })
        default: return nil
        }
    }

    public var description: String {
        isIdle ? "idle" : "busy (\(reasons.isEmpty ? "no reason given" : reasons.joined(separator: ", ")))"
    }
}

/// A connection to an app's idle beacon.
public protocol AppIdleChannel: Sendable {

    /// Asks once. Throws if the beacon can't be reached. A beacon that takes
    /// too long to answer (its main thread is blocked) reads as busy.
    func status() async throws -> AppIdleStatus
    func close() async
}

/// Where a launch's beacon serves, and how the host reaches it. A backend
/// makes one per launch (``Device/idleEndpoint()``). The address goes to the
/// app as the environment variable ``environmentKey`` (an intent extra on
/// Android).
public struct IdleEndpoint: Sendable {

    public static let environmentKey = "UIDRIVER_IDLE_SOCKET"

    /// A socket path (iOS Simulator) or an abstract socket name (Android).
    public var address: String
    public var connect: @Sendable () async throws -> any AppIdleChannel
    /// Removes what the endpoint set up (a socket file, an `adb forward`).
    public var cleanUp: @Sendable () async -> Void

    public init(
        address: String,
        connect: @escaping @Sendable () async throws -> any AppIdleChannel,
        cleanUp: @escaping @Sendable () async -> Void = {}
    ) {
        self.address = address
        self.connect = connect
        self.cleanUp = cleanUp
    }
}

/// The beacon's protocol over a connected stream socket: `status\n` asks, and
/// the reply is one line (see ``AppIdleStatus/init(reply:)``).
public final class SocketIdleChannel: AppIdleChannel, @unchecked Sendable {

    private let descriptor: Int32
    private let lock = NSLock()
    private var closed = false
    /// A reply slower than this means the app's main thread is busy.
    private let replyTimeout: Duration

    private init(descriptor: Int32, replyTimeout: Duration) {
        self.descriptor = descriptor
        self.replyTimeout = replyTimeout
    }

    deinit {
        if !closed {
            Sockets.close(descriptor)
        }
    }

    /// Connects to a Unix socket at `path` (a simulator app's beacon).
    public static func connect(unixPath path: String, replyTimeout: Duration = .seconds(1)) throws -> SocketIdleChannel {
        guard let descriptor = Sockets.connect(toUnixPath: path) else {
            throw IdleChannelError("Couldn't connect to the app's idle beacon at \(path): \(String(cString: strerror(errno)))")
        }
        return configured(descriptor, replyTimeout: replyTimeout)
    }

    /// Connects to `127.0.0.1:port` (an `adb forward` to an Android app's beacon).
    public static func connect(localPort port: UInt16, replyTimeout: Duration = .seconds(1)) throws -> SocketIdleChannel {
        guard let descriptor = Sockets.connect(toPort: port) else {
            throw IdleChannelError("Couldn't connect to localhost:\(port): \(String(cString: strerror(errno)))")
        }
        return configured(descriptor, replyTimeout: replyTimeout)
    }

    public func status() async throws -> AppIdleStatus {
        try await withCheckedThrowingContinuation { continuation in
            DispatchQueue.global().async {
                continuation.resume(with: Result { try self.exchange() })
            }
        }
    }

    public func close() async {
        lock.withLock {
            guard !closed else { return }
            closed = true
            Sockets.close(descriptor)
        }
    }

    private func exchange() throws -> AppIdleStatus {
        try lock.withLock {
            guard !closed else {
                throw IdleChannelError("The idle channel is closed")
            }
            guard Sockets.sendAll(descriptor, "status\n".utf8) else {
                throw IdleChannelError("Couldn't ask the app's idle beacon: \(String(cString: strerror(errno)))")
            }
            var line: [UInt8] = []
            var byte: UInt8 = 0
            while true {
                let count = recv(descriptor, &byte, 1, 0)
                if count == 1 {
                    if byte == UInt8(ascii: "\n") {
                        break
                    }
                    line.append(byte)
                } else if count < 0, errno == EINTR {
                    continue
                } else if count < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                    // No answer in time: the main thread is busy. The reply still
                    // comes, so this connection is out of step. Drop it.
                    closed = true
                    Sockets.close(descriptor)
                    return AppIdleStatus(isIdle: false, reasons: ["main thread (no reply within \(replyTimeout))"])
                } else {
                    throw IdleChannelError("The app's idle beacon hung up")
                }
            }
            guard let status = AppIdleStatus(reply: String(decoding: line, as: UTF8.self)) else {
                throw IdleChannelError("The app's idle beacon sent an unexpected reply: \(String(decoding: line, as: UTF8.self))")
            }
            return status
        }
    }

    private static func configured(_ descriptor: Int32, replyTimeout: Duration) -> SocketIdleChannel {
        Sockets.setReadTimeout(descriptor, replyTimeout)
        return SocketIdleChannel(descriptor: descriptor, replyTimeout: replyTimeout)
    }
}

public struct IdleChannelError: Error, CustomStringConvertible, Sendable {

    public var description: String

    public init(_ description: String) {
        self.description = description
    }
}

/// A launch's idle synchronization: connects to the beacon on first use and
/// again after a dropped connection. If the beacon can't be reached at all
/// (the app doesn't link it), it says so once and stops waiting.
///
/// After input, "idle" counts only once it has lasted ``quietWindow``. With no
/// input since the app was last found idle, one "idle" is enough, so a run of
/// reads costs one short exchange each.
public final class IdleSync: Sendable {

    public let endpoint: IdleEndpoint
    /// How long the app must stay idle before an action goes ahead. Input
    /// reaches the app's handlers a moment after it's injected, so a single
    /// "idle" right after a tap could predate the work the tap starts.
    public let quietWindow: Duration
    private let channel = Locked<(any AppIdleChannel)?>(nil)
    private let unavailable = Locked(false)
    /// How much input was sent, and how much of it the app has settled after.
    /// The launch itself counts as the first.
    private let inputs = Locked((sent: 1, settled: 0))
    private let appName: String

    public init(endpoint: IdleEndpoint, appName: String, quietWindow: Duration = .milliseconds(150)) {
        self.endpoint = endpoint
        self.appName = appName
        self.quietWindow = quietWindow
    }

    /// Whether the beacon has turned out to be unreachable.
    public var isUnavailable: Bool {
        unavailable.value
    }

    /// Tells it that the app was just given something to react to. Actions on
    /// elements and on ``RunningApp`` do this themselves. Call it after driving
    /// ``RunningApp/device`` directly.
    public func noteInput() {
        inputs.withLock { $0.sent += 1 }
    }

    /// One status, connecting if needed.
    public func status() async throws -> AppIdleStatus {
        if let channel = channel.value {
            do {
                return try await channel.status()
            } catch {
                await channel.close()
                self.channel.value = nil
            }
        }
        let connected = try await endpoint.connect()
        channel.value = connected
        return try await connected.status()
    }

    /// Waits until the app is idle. Returns the last status if it was still
    /// busy after `timeout` (time held in a debugger doesn't count). Returns `nil` once
    /// idle, or if the beacon can't be reached.
    public func waitForIdle(timeout: Duration, holds: HoldGate, transcript: Transcript) async throws -> AppIdleStatus? {
        guard !unavailable.value else {
            return nil
        }
        let clock = ContinuousClock()
        let start = clock.now
        let (sent, settled) = inputs.value
        let quietWindow = sent == settled ? .zero : self.quietWindow
        var last = AppIdleStatus.idle
        var failures = 0
        var idleSince: ContinuousClock.Instant?
        let idle = try await Polling.until(timeout + quietWindow, every: .milliseconds(20), holds: holds) { () -> Bool? in
            try await holds.waitWhilePaused()
            do {
                last = try await status()
                failures = 0
            } catch let error as CancellationError {
                throw error
            } catch {
                failures += 1
                // Give a just-launched app a moment to start its beacon.
                if failures >= 25 {
                    unavailable.value = true
                    Notices.post(
                        "Couldn't reach \(appName)'s idle beacon (\(endpoint.address)): \(error). Does the app call UIDriverIdle.startIfRequested()? Actions won't wait for it to be idle."
                    )
                    return true
                }
                return nil
            }
            guard last.isIdle else {
                idleSince = nil
                return nil
            }
            let since = idleSince ?? clock.now
            idleSince = since
            return clock.now - since >= quietWindow ? true : nil
        }
        let waited = clock.now - start
        if idle == nil {
            transcript.record("idle", "still \(last) after \(timeout)")
            return last
        }
        inputs.withLock { $0.settled = max($0.settled, sent) }
        if waited > quietWindow + .milliseconds(100), !unavailable.value {
            transcript.record("idle", "waited \(waited.formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 2))))")
        }
        return nil
    }

    public func close() async {
        await channel.withLock { channel in
            defer { channel = nil }
            return channel
        }?.close()
        await endpoint.cleanUp()
    }
}
