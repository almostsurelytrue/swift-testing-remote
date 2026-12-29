import BridgeCore
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// How messages are delimited on a connection.
public struct MessageFraming: Sendable {

    /// Each message is one line of UTF-8 text (the reply's trailing `\r\n` or
    /// `\n` is dropped). The default.
    public static let lines = MessageFraming(
        name: "lines",
        encode: { $0 + Data("\n".utf8) },
        decode: { buffer in
            guard let newline = buffer.firstIndex(of: UInt8(ascii: "\n")) else {
                return nil
            }
            var line = Data(buffer[..<newline])
            buffer.removeSubrange(...newline)
            if line.last == UInt8(ascii: "\r") {
                line.removeLast()
            }
            return line
        }
    )

    /// Each message is a 4-byte big-endian length, then that many bytes: the
    /// usual framing for binary protocols.
    public static let lengthPrefixed = MessageFraming(
        name: "length-prefixed",
        encode: { payload in
            let length = UInt32(payload.count)
            return Data([UInt8(length >> 24), UInt8(length >> 16 & 0xFF), UInt8(length >> 8 & 0xFF), UInt8(length & 0xFF)]) + payload
        },
        decode: { buffer in
            guard buffer.count >= 4 else {
                return nil
            }
            let length = Int(buffer[0]) << 24 | Int(buffer[1]) << 16 | Int(buffer[2]) << 8 | Int(buffer[3])
            guard buffer.count >= 4 + length else {
                return nil
            }
            let payload = Data(buffer[4 ..< 4 + length])
            buffer.removeSubrange(..<(4 + length))
            return payload
        }
    )

    public let name: String
    /// Turns a message into the bytes sent.
    public let encode: @Sendable (Data) -> Data
    /// Takes one complete message off the front of `buffer`, or returns `nil`
    /// until one has arrived.
    public let decode: @Sendable (inout [UInt8]) -> Data?

    public init(name: String, encode: @escaping @Sendable (Data) -> Data, decode: @escaping @Sendable (inout [UInt8]) -> Data?) {
        self.name = name
        self.encode = encode
        self.decode = decode
    }
}

/// A connection to a server that answers each request with one reply,
/// delimited by a ``MessageFraming``: lines of text by default.
///
/// Requests wait out a server stopped in a debugger. Time it spends paused
/// doesn't count against the timeout, and is added to the server's
/// ``ServerProcess/holds`` so that waits in progress (``Polling``,
/// `expectEventually`) are extended too. A server that ends mid-request is
/// reported with how it ended and the end of its log, not as a dropped
/// connection.
///
/// Requests on one connection run one at a time. Open more connections to
/// send concurrently. Cancelling a task that's waiting for a reply closes its
/// connection, since the reply may still come.
public final class ServiceConnection: Sendable {

    public let server: ServerProcess
    /// How long a request may wait for its reply, not counting time the server
    /// spends paused in a debugger.
    public let timeout: Duration
    /// Names this connection in the transcript (`:53122 GET name`), as the
    /// server names its clients: by the client's port.
    public let name: String
    /// How requests and replies are delimited.
    public let framing: MessageFraming
    private let queue = DispatchQueue(label: "ServiceConnection")
    private let socket: LineSocket

    private init(server: ServerProcess, descriptor: Int32, timeout: Duration, framing: MessageFraming) {
        self.server = server
        self.framing = framing
        self.socket = LineSocket(descriptor)
        var address = sockaddr_in()
        var size = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(descriptor, $0, &size) }
        }
        self.name = ":\(UInt16(bigEndian: address.sin_port))"
        self.timeout = timeout
    }

    static func open(to server: ServerProcess, timeout: Duration, framing: MessageFraming = .lines, at callSite: CallSite?) async throws -> ServiceConnection {
        guard let descriptor = Sockets.connect(toPort: server.slot.port) else {
            let reason = server.exit.map { "it \($0)" } ?? "nothing is accepting connections on port \(server.slot.port)"
            server.transcript.record("connect", "✗ \(reason)")
            throw ServiceError(.connectionFailed, "Couldn't connect to \(server.name): \(reason).", callSite: callSite)
        }
        let connection = ServiceConnection(server: server, descriptor: descriptor, timeout: timeout, framing: framing)
        server.transcript.record("connect", connection.name)
        return connection
    }

    /// Sends `request` and returns the reply line. Failures are reported at the
    /// caller's line.
    public func send(
        _ request: String,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws -> String {
        try await send(request, at: CallSite(fileID: fileID, filePath: filePath, line: line, column: column))
    }

    /// Sends `request` and returns the reply line. For clients built on this
    /// one, which pass their own caller's call site.
    public func send(_ request: String, at callSite: CallSite?) async throws -> String {
        let reply = try await exchange(Data(request.utf8), described: request, at: callSite) { String(decoding: $0, as: UTF8.self) }
        return String(decoding: reply, as: UTF8.self)
    }

    /// Sends a binary message and returns the reply, for protocols that aren't
    /// text. Failures are reported at the caller's line.
    public func send(
        data request: Data,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws -> Data {
        try await exchange(
            request,
            described: "\(request.count) bytes",
            at: CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
        ) { "\($0.count) bytes" }
    }

    private func exchange(_ request: Data, described: String, at callSite: CallSite?, describe: (Data) -> String) async throws -> Data {
        try await server.holds.waitWhilePaused()
        let clock = ContinuousClock()
        let started = clock.now
        func elapsed() -> String {
            "(\(Int((clock.now - started) / .milliseconds(1)))ms)"
        }
        do {
            let isCancelled = Locked(false)
            let reply = try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { continuation in
                    queue.async {
                        continuation.resume(with: Result { try self.exchange(request, described: described, isCancelled: { isCancelled.value }) })
                    }
                }
            } onCancel: {
                isCancelled.value = true
            }
            server.transcript.record("\(name) \(described)", "→ \(describe(reply)) \(elapsed())")
            return reply
        } catch var error as ServiceError {
            server.transcript.record("\(name) \(described)", "✗ \(error.kind) \(elapsed())")
            error.callSite = error.callSite ?? callSite
            throw error
        } catch {
            server.transcript.record("\(name) \(described)", "✗ cancelled \(elapsed())")
            throw error
        }
    }

    /// Closes the connection once any request in progress finishes.
    public func close() {
        queue.async { [socket] in socket.close() }
    }

    /// Runs on `queue`. Throws only ``ServiceError``, and `CancellationError`
    /// once `isCancelled`.
    private func exchange(_ message: Data, described request: String, isCancelled: () -> Bool) throws -> Data {
        // Nothing's been sent yet, so the connection can still be used.
        guard !isCancelled() else {
            throw CancellationError()
        }
        guard socket.isOpen else {
            throw ServiceError(.connectionClosed, "Connection \(name) to \(server.name) is closed.")
        }
        guard socket.write(framing.encode(message)) else {
            throw lost(answering: request)
        }
        // Wait in short slices, checking between them whether the server is
        // paused in a debugger (then the slice doesn't count) or has ended.
        let clock = ContinuousClock()
        var waited = Duration.zero
        var announced = false
        while true {
            if let reply = socket.take(framing) {
                return reply
            }
            let sliceStart = clock.now
            switch socket.read() {
            case .received: continue
            case .closed: throw lost(answering: request)
            case .nothingYet: break
            }
            guard !isCancelled() else {
                socket.close()
                throw CancellationError()
            }
            let slice = clock.now - sliceStart
            if server.isPausedInDebugger {
                server.holds.recordHeld(slice)
                if !announced {
                    announced = true
                    Notices.post(
                        "\(server.name) is paused in the debugger. `\(request)` is on hold until it continues.",
                        from: "ServiceDriver"
                    )
                }
                continue
            }
            if let exit = server.exit {
                socket.close()
                throw ServiceError(.serverExited, "\(server.name) \(exit) before answering `\(request)`.\n\(server.logTail())")
            }
            waited += slice
            if waited >= timeout {
                socket.close()
                throw ServiceError(.timedOut, "\(server.name) didn't answer `\(request)` within \(timeout).")
            }
        }
    }

    /// Why the connection broke: the server ended, or it closed the connection.
    private func lost(answering request: String) -> ServiceError {
        socket.close()
        // The kernel closes the socket as the server dies. Give the reaper a
        // moment to say how it ended.
        if let exit = server.waitForExitSynchronously(timeout: .seconds(1)) {
            return ServiceError(.serverExited, "\(server.name) \(exit) while answering `\(request)`.\n\(server.logTail())")
        }
        return ServiceError(.connectionClosed, "\(server.name) closed connection \(name) while answering `\(request)`.")
    }
}

public extension ServerProcess {

    /// Opens a connection. Failures are reported at `callSite`.
    func connect(
        timeout: Duration = ServiceSettings.requestTimeout,
        framing: MessageFraming = .lines,
        at callSite: CallSite? = nil
    ) async throws -> ServiceConnection {
        try await ServiceConnection.open(to: self, timeout: timeout, framing: framing, at: callSite)
    }
}

/// A socket and the bytes read past the last reply. Only touched on its
/// connection's queue (or once nothing else refers to it).
private final class LineSocket: @unchecked Sendable {

    enum ReadResult {

        case received
        /// Nothing arrived for a tenth of a second.
        case nothingYet
        /// The connection closed or failed.
        case closed
    }

    private var descriptor: Int32?
    private var buffer: [UInt8] = []

    var isOpen: Bool {
        descriptor != nil
    }

    init(_ descriptor: Int32) {
        self.descriptor = descriptor
        Sockets.setReadTimeout(descriptor, .milliseconds(100))
        Sockets.setNoDelay(descriptor)
    }

    deinit {
        close()
    }

    func close() {
        if let descriptor {
            Sockets.close(descriptor)
        }
        descriptor = nil
    }

    func write(_ data: Data) -> Bool {
        descriptor.map { Sockets.sendAll($0, data) } ?? false
    }

    /// Reads what's available, waiting briefly for something to be.
    func read() -> ReadResult {
        guard let descriptor else {
            return .closed
        }
        guard let bytes = Sockets.read(descriptor, upTo: 16384) else {
            return errno == EAGAIN || errno == EWOULDBLOCK ? .nothingYet : .closed
        }
        buffer += bytes
        return bytes.isEmpty ? .closed : .received
    }

    func take(_ framing: MessageFraming) -> Data? {
        framing.decode(&buffer)
    }
}
