#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

/// Sits between a debugger and a JVM's JDWP endpoint, and tracks whether the
/// debugger has the VM stopped.
///
/// A JVM debugged over JDWP (an Android app through adb, any Java process)
/// has no kernel-visible "stopped" state, but the protocol says it all: the
/// VM reports events with a suspend policy (a breakpoint that suspends
/// threads), and the debugger sends `VirtualMachine.Resume` or
/// `ThreadReference.Resume` to continue. The proxy forwards every byte
/// unchanged in both directions and reads those packets as they pass.
/// Debuggers attach to ``port`` instead of the VM.
///
/// It keeps JDWP's suspend counts (``JDWPSuspensions``): per thread, and for
/// the whole VM. The target is paused while any thread is suspended, so
/// resuming one of two stopped threads leaves it paused.
public final class JDWPDebugProxy: TargetStateProvider {

    /// One debugger connection. Each has its own suspend counts: JDWP counts
    /// are per debugger, and a VM forgets a debugger's suspensions when it
    /// disconnects.
    struct Connection {

        var attached = false
        var suspensions = JDWPSuspensions()
    }

    struct Session {

        var connections: [Int: Connection] = [:]
        var nextConnection = 0
        var stopped = false
        /// Both ends of every connection in progress. Whoever takes a socket out
        /// of here closes it.
        var sockets: [Int: [Int32]] = [:]

        var attached: Bool {
            connections.values.contains { $0.attached }
        }

        var isSuspended: Bool {
            connections.values.contains { $0.attached && $0.suspensions.isSuspended }
        }
    }

    /// Where a debugger connects: `jdb -attach localhost:<port>`, or a "Remote
    /// JVM Debug" configuration in an IDE.
    public let port: UInt16
    private let isAlive: @Sendable () async -> Bool
    private let session = Locked(Session())

    public var isDebuggerAttached: Bool {
        session.value.attached
    }

    /// - Parameters:
    ///   - upstreamPort: A local port connected to the VM's JDWP endpoint
    ///     (for Android, from `adb forward tcp:0 jdwp:<pid>`).
    ///   - isAlive: Whether the target process still exists.
    public init(upstreamPort: UInt16, isAlive: @escaping @Sendable () async -> Bool = { true }) throws {
        self.isAlive = isAlive
        let listener: Int32
        (listener, port) = try Self.listen()
        // The threads share the session, not the proxy, so letting go of the
        // proxy ends them.
        Thread.detachNewThread { [session] in Self.acceptLoop(on: listener, upstreamPort: upstreamPort, session: session) }
    }

    deinit {
        stop()
    }

    // MARK: Sockets

    private static func listen() throws -> (Int32, UInt16) {
        let socket = Sockets.makeTCP()
        guard socket >= 0 else {
            throw HoldError("Couldn't create a socket: \(String(cString: strerror(errno)))")
        }
        var yes: Int32 = 1
        setsockopt(socket, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = Sockets.loopback(port: 0)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(socket, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, Sockets.listen(socket, backlog: 4) == 0 else {
            let error = errno
            close(socket)
            throw HoldError("Couldn't listen on localhost: \(String(cString: strerror(error)))")
        }
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(socket, $0, &length) }
        }
        return (socket, UInt16(bigEndian: address.sin_port))
    }

    public func currentState() async -> TargetState {
        guard await isAlive() else {
            return .notRunning
        }
        let session = session.value
        return session.attached ? (session.isSuspended ? .pausedInDebugger : .runningUnderDebugger) : .running
    }

    /// Stops listening and drops any debugger connection.
    public func stop() {
        let stopped = session.withLock { session -> Bool in
            guard !session.stopped else {
                return false
            }
            session.stopped = true
            // Ends the pumps, which close the sockets. (Closing them here too could
            // close a file someone else has since opened under the same number.)
            session.sockets.values.joined().forEach(Sockets.shutdown)
            return true
        }
        // Closing a socket doesn't wake a thread waiting to accept on it, but a
        // connection does. The loop then sees that it's over, and closes it.
        if stopped, let connection = Sockets.connect(toPort: port) {
            close(connection)
        }
    }

    private static func acceptLoop(on listener: Int32, upstreamPort: UInt16, session: Locked<Session>) {
        defer { close(listener) }
        while true {
            let debugger = accept(listener, nil, nil)
            let error = errno
            guard !session.withLock({ $0.stopped }) else {
                if debugger >= 0 {
                    close(debugger)
                }
                return
            }
            guard debugger >= 0 else {
                // ECONNABORTED: the debugger gave up before we got to it.
                if error == EINTR || error == ECONNABORTED {
                    continue
                }
                return
            }
            guard let vm = Sockets.connect(toPort: upstreamPort) else {
                close(debugger)
                continue
            }
            Sockets.configure(debugger)
            let id = session.withLock { session -> Int? in
                guard !session.stopped else {
                    return nil
                }
                session.nextConnection += 1
                session.sockets[session.nextConnection] = [debugger, vm]
                session.connections[session.nextConnection] = Connection()
                return session.nextConnection
            }
            guard let id else {
                close(debugger)
                close(vm)
                return
            }
            serve(id, debugger: debugger, vm: vm, session: session)
        }
    }

    /// Forwards both directions of one connection, each on its own thread.
    private static func serve(_ id: Int, debugger: Int32, vm: Int32, session: Locked<Session>) {
        let remaining = Locked(2)
        let end: @Sendable () -> Void = {
            // When either direction ends, stop the other too. The last one closes both.
            Sockets.shutdown(debugger)
            Sockets.shutdown(vm)
            let isLast = remaining.withLock { remaining in
                remaining -= 1
                return remaining == 0
            }
            if isLast {
                session.withLock { session in
                    session.connections[id] = nil
                    session.sockets[id] = nil
                    close(debugger)
                    close(vm)
                }
            }
        }
        Thread.detachNewThread {
            let parser = PacketReader { packet in session.withLock { $0.connections[id]?.suspensions.debuggerSent(packet) } }
            pump(from: debugger, to: vm, parser: parser)
            end()
        }
        Thread.detachNewThread {
            let parser = PacketReader(onHandshake: { session.withLock { $0.connections[id]?.attached = true } }) { packet in
                session.withLock { $0.connections[id]?.suspensions.vmSent(packet) }
            }
            pump(from: vm, to: debugger, parser: parser)
            end()
        }
    }

    private static func pump(from source: Int32, to destination: Int32, parser: PacketReader) {
        var buffer = [UInt8](repeating: 0, count: 64 * 1024)
        while true {
            let count = read(source, &buffer, buffer.count)
            if count < 0, errno == EINTR {
                continue
            }
            guard count > 0, Sockets.sendAll(destination, buffer[..<count]) else {
                return
            }
            parser.feed(buffer[..<count])
        }
    }
}

/// One JDWP packet: a command, or a reply to one.
struct JDWPPacket {

    var id: UInt32
    var isReply: Bool
    /// For commands.
    var commandSet: UInt8
    var command: UInt8
    /// For replies.
    var errorCode: UInt16
    var data: ArraySlice<UInt8>
}

/// JDWP's suspend counts, kept from the packets a debugger and a VM exchange.
///
/// Every thread has a count. `VirtualMachine.Suspend` and events with the
/// "all" suspend policy add one to every thread's. `VirtualMachine.Resume`
/// takes one from every thread's that isn't zero. `ThreadReference.Suspend`
/// and `Resume`, and events with the "event thread" policy, change one
/// thread's. `VirtualMachine.Dispose` (the debugger detaching) clears them.
/// The VM is suspended while any thread's count is above zero, except while
/// the debugger has a method invocation running (evaluating an expression:
/// `ClassType.InvokeMethod` and the like), which resumes every thread until
/// the VM replies, unless it asks for `INVOKE_SINGLE_THREADED`.
///
/// Threads the debugger hasn't named aren't known, so a thread's count is
/// kept as ``all`` (the VM-wide suspensions every thread shares) plus an
/// offset of its own, negative for a thread resumed on its own while the VM
/// was suspended.
public struct JDWPSuspensions: Sendable, Equatable {

    /// Suspensions every thread shares.
    public private(set) var all = 0
    /// The size of an object ID (a thread ID is one), from the VM's reply to
    /// `VirtualMachine.IDSizes`. 8 until then, as on ART and HotSpot.
    public private(set) var objectIDSize = 8
    /// Each named thread's count, minus ``all``. Never leaves a count below zero.
    private var offsets: [[UInt8]: Int] = [:]
    private var idSizesRequests: Set<UInt32> = []
    /// Invocations in flight that run every thread, by request ID.
    private var invocations: Set<UInt32> = []

    public var isSuspended: Bool {
        invocations.isEmpty && (all > 0 || offsets.values.contains { $0 > 0 })
    }

    /// Whether the debugger has a method running in the VM (all threads go
    /// while it runs).
    public var isInvoking: Bool {
        !invocations.isEmpty
    }

    public init() {}

    private init(keeping objectIDSize: Int) {
        self.objectIDSize = objectIDSize
    }

    /// The suspend count of the thread with this ID.
    public func count(of thread: [UInt8]) -> Int {
        all + offsets[thread, default: 0]
    }

    // MARK: Packets

    mutating func debuggerSent(_ packet: JDWPPacket) {
        guard !packet.isReply else {
            return
        }
        switch (packet.commandSet, packet.command) {
        case (1, 7): idSizesRequests.insert(packet.id) // VirtualMachine.IDSizes
        case (1, 8): suspendAll() // VirtualMachine.Suspend
        case (1, 9): resumeAll() // VirtualMachine.Resume
        case (1, 6): self = Self(keeping: objectIDSize) // VirtualMachine.Dispose
        case (11, 2): thread(in: packet.data, at: 0).map { suspend($0) } // ThreadReference.Suspend
        case (11, 3): thread(in: packet.data, at: 0).map { resume($0) } // ThreadReference.Resume
        // ClassType.InvokeMethod and NewInstance, InterfaceType.InvokeMethod,
        // ObjectReference.InvokeMethod: each ends with its options, and every
        // thread runs until the reply unless INVOKE_SINGLE_THREADED (0x01) is set.
        case (3, 3), (3, 4), (5, 1), (9, 6):
            if let options = int(in: packet.data, at: packet.data.count - 4), options & 0x01 == 0 {
                invocations.insert(packet.id)
            }
        default: break
        }
    }

    mutating func vmSent(_ packet: JDWPPacket) {
        if packet.isReply {
            invocations.remove(packet.id)
            // IDSizes reply: fieldID, methodID, objectID, referenceTypeID, frameID sizes.
            if idSizesRequests.remove(packet.id) != nil, packet.errorCode == 0, let size = int(in: packet.data, at: 8),
               (1 ... 8).contains(size)
            {
                objectIDSize = size
            }
            return
        }
        // Event.Composite: suspendPolicy(1) events(4), then each event's
        // kind(1) requestID(4) and, for most kinds, the thread it happened on.
        guard packet.commandSet == 64, packet.command == 100, let policy = packet.data.first else {
            return
        }
        switch policy {
        case 2:
            suspendAll()
        case 1:
            let kind = packet.data.dropFirst(5).first
            // ClassUnload and VMDeath have no thread. Count those against no thread in particular.
            let hasThread = kind.map { ![9, 99].contains($0) } ?? false
            suspend((hasThread ? thread(in: packet.data, at: 10) : nil) ?? [])
        default:
            break
        }
    }

    // MARK: Counts

    mutating func suspendAll() {
        all += 1
    }

    mutating func resumeAll() {
        if all > 0 {
            all -= 1
            // Threads already at zero stay there.
            for (thread, offset) in offsets where all + offset < 0 {
                offsets[thread] = -all
            }
        } else {
            for (thread, offset) in offsets where offset > 0 {
                offsets[thread] = offset - 1
            }
        }
        offsets = offsets.filter { $0.value != 0 }
    }

    mutating func suspend(_ thread: [UInt8]) {
        offsets[thread, default: 0] += 1
    }

    mutating func resume(_ thread: [UInt8]) {
        guard count(of: thread) > 0 else {
            return
        }
        offsets[thread, default: 0] -= 1
        if offsets[thread] == 0 {
            offsets[thread] = nil
        }
    }

    // MARK: Fields

    private func thread(in data: ArraySlice<UInt8>, at offset: Int) -> [UInt8]? {
        let start = data.startIndex + offset
        guard start + objectIDSize <= data.endIndex else {
            return nil
        }
        return Array(data[start ..< start + objectIDSize])
    }

    private func int(in data: ArraySlice<UInt8>, at offset: Int) -> Int? {
        let start = data.startIndex + offset
        guard start + 4 <= data.endIndex else {
            return nil
        }
        return data[start ..< start + 4].reduce(0) { $0 << 8 | Int($1) }
    }
}

/// Splits one direction of a JDWP stream into packets: a 14-byte handshake,
/// then packets of `length(4) id(4) flags(1)` followed by either
/// `commandSet(1) command(1) data` or, for replies (`flags & 0x80`),
/// `errorCode(2) data`.
final class PacketReader: @unchecked Sendable {

    private static let handshakeLength = 14
    private var buffer: [UInt8] = []
    private var handshakeRemaining = PacketReader.handshakeLength
    /// Set once the stream turned out not to be JDWP. Later bytes are ignored
    /// rather than read out of alignment.
    private var isBroken = false
    private let onHandshake: () -> Void
    private let handle: (JDWPPacket) -> Void

    init(onHandshake: @escaping () -> Void = {}, handle: @escaping (JDWPPacket) -> Void) {
        self.onHandshake = onHandshake
        self.handle = handle
    }

    func feed(_ bytes: ArraySlice<UInt8>) {
        guard !isBroken else {
            return
        }
        var bytes = bytes
        if handshakeRemaining > 0 {
            let skipped = min(handshakeRemaining, bytes.count)
            handshakeRemaining -= skipped
            bytes = bytes.dropFirst(skipped)
            if handshakeRemaining == 0 {
                onHandshake()
            }
        }
        buffer += bytes
        // Where the next packet starts. Everything before it goes in one move at the end.
        var start = 0
        defer { buffer.removeFirst(start) }
        while buffer.count - start >= 11 {
            func byte(_ offset: Int) -> UInt32 {
                UInt32(buffer[start + offset])
            }
            let length = Int(byte(0) << 24 | byte(1) << 16 | byte(2) << 8 | byte(3))
            guard length >= 11 else {
                // Not JDWP after all. Stop interpreting this stream.
                start = buffer.count
                isBroken = true
                return
            }
            guard buffer.count - start >= length else {
                return
            }
            let isReply = buffer[start + 8] & 0x80 != 0
            handle(JDWPPacket(
                id: byte(4) << 24 | byte(5) << 16 | byte(6) << 8 | byte(7),
                isReply: isReply,
                commandSet: isReply ? 0 : buffer[start + 9],
                command: isReply ? 0 : buffer[start + 10],
                errorCode: isReply ? UInt16(byte(9) << 8 | byte(10)) : 0,
                data: buffer[start + 11 ..< start + length]
            ))
            start += length
        }
    }
}
