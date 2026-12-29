@testable import BridgeCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing

/// Drives a ``JDWPDebugProxy`` with a fake VM on one side and a fake debugger
/// on the other, speaking real JDWP packets.
struct JDWPDebugProxyTests {

    // MARK: Helpers

    let main: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 1]
    let worker: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 2]

    @Test
    func `tracks attach suspend and resume`() async throws {
        let vm = try FakeSocketServer()
        let proxy = try JDWPDebugProxy(upstreamPort: vm.port)
        defer { proxy.stop() }
        #expect(await proxy.currentState() == .running)

        // Closed by hand below. Closing it again in a `defer` could close another
        // test's socket that reused the descriptor, since tests run in parallel.
        let debugger = try #require(Sockets.connect(toPort: proxy.port))
        let vmSide = try vm.accept()
        defer { close(vmSide) }

        // Handshake, passed through unchanged in both directions.
        try send(Array("JDWP-Handshake".utf8), to: debugger)
        #expect(try receive(14, from: vmSide) == Array("JDWP-Handshake".utf8))
        try send(Array("JDWP-Handshake".utf8), to: vmSide)
        #expect(try receive(14, from: debugger) == Array("JDWP-Handshake".utf8))
        #expect(try await settles(proxy, to: .runningUnderDebugger))

        // The VM reports a breakpoint that suspends all threads.
        let breakpoint = packet(id: 1, commandSet: 64, command: 100, data: [2, 0, 0, 0, 1, 2])
        try send(breakpoint, to: vmSide)
        #expect(try receive(breakpoint.count, from: debugger) == breakpoint)
        #expect(try await settles(proxy, to: .pausedInDebugger))

        // A reply from the VM doesn't change anything.
        try send(reply(id: 7), to: vmSide)
        _ = try receive(11, from: debugger)
        #expect(await proxy.currentState() == .pausedInDebugger)

        // The debugger resumes the VM.
        let resume = packet(id: 2, commandSet: 1, command: 9, data: [])
        try send(resume, to: debugger)
        #expect(try receive(resume.count, from: vmSide) == resume)
        #expect(try await settles(proxy, to: .runningUnderDebugger))

        // The debugger goes away.
        close(debugger)
        #expect(try await settles(proxy, to: .running))
    }

    @Test
    func `one debugger leaving doesn't clear another's suspensions`() async throws {
        let vm = try FakeSocketServer()
        let proxy = try JDWPDebugProxy(upstreamPort: vm.port)
        defer { proxy.stop() }
        func attach() throws -> (debugger: Int32, vm: Int32) {
            let debugger = try #require(Sockets.connect(toPort: proxy.port))
            let vmSide = try vm.accept()
            try send(Array("JDWP-Handshake".utf8), to: debugger)
            _ = try receive(14, from: vmSide)
            try send(Array("JDWP-Handshake".utf8), to: vmSide)
            _ = try receive(14, from: debugger)
            return (debugger, vmSide)
        }
        let first = try attach()
        let second = try attach()
        defer { [first.vm, second.debugger, second.vm].forEach { close($0) } }

        // The second debugger's breakpoint stops the VM.
        let stop = packet(id: 1, commandSet: 64, command: 100, data: [2, 0, 0, 0, 1, 2])
        try send(stop, to: second.vm)
        _ = try receive(stop.count, from: second.debugger)
        #expect(try await settles(proxy, to: .pausedInDebugger))

        // The first debugger detaching leaves the second's stop in place.
        close(first.debugger)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await proxy.currentState() == .pausedInDebugger)

        let resume = packet(id: 2, commandSet: 1, command: 9, data: [])
        try send(resume, to: second.debugger)
        _ = try receive(resume.count, from: second.vm)
        #expect(try await settles(proxy, to: .runningUnderDebugger))
    }

    @Test(arguments: [true, false])
    func `a proxy that's stopped or let go of closes its sockets`(byStopping: Bool) async throws {
        let vm = try FakeSocketServer()
        var proxy: JDWPDebugProxy? = try JDWPDebugProxy(upstreamPort: vm.port)
        let port = try #require(proxy?.port)
        let debugger = try #require(Sockets.connect(toPort: port))
        defer { close(debugger) }
        let vmSide = try vm.accept()
        defer { close(vmSide) }
        if byStopping {
            proxy?.stop()
            proxy?.stop()
        }
        proxy = nil
        var byte: UInt8 = 0
        #expect(systemRead(debugger, &byte, 1) == 0, "the debugger is hung up on")
        #expect(systemRead(vmSide, &byte, 1) == 0, "and so is the VM")
        let refused = try await Polling.until(.seconds(2), every: .milliseconds(10)) { () -> Bool? in
            guard let connection = Sockets.connect(toPort: port) else { return true }
            close(connection)
            return nil
        }
        #expect(refused == true, "nothing listens any more")
    }

    @Test
    func `splits many packets however they arrive`() {
        let stream = Array("JDWP-Handshake".utf8) + (1 ... 300).flatMap { packet(id: $0, commandSet: 1, command: 9, data: Array(repeating: 7, count: Int($0 % 5))) }
        for chunk in [1, 7, 64, stream.count] {
            var seen: [(UInt32, Int)] = []
            let reader = PacketReader { seen.append(($0.id, $0.data.count)) }
            for start in Swift.stride(from: 0, to: stream.count, by: chunk) {
                reader.feed(stream[start ..< min(start + chunk, stream.count)])
            }
            #expect(seen.map(\.0) == Array(1 ... 300), "in chunks of \(chunk)")
            #expect(seen.allSatisfy { $0.1 == Int($0.0 % 5) })
        }
    }

    @Test
    func `a stream that isn't JDWP is ignored from then on`() {
        var seen: [JDWPPacket] = []
        let reader = PacketReader { seen.append($0) }
        reader.feed(Array("JDWP-Handshake".utf8)[...])
        reader.feed([0, 0, 0, 3, 9, 9, 9, 9, 9, 9, 9][...])
        // A well-formed packet afterwards isn't trusted: alignment is lost.
        reader.feed(packet(id: 1, commandSet: 1, command: 8, data: [])[...])
        #expect(seen.isEmpty)
    }

    @Test
    func `resuming one of two stopped threads leaves it paused`() async throws {
        let vm = try FakeSocketServer()
        let proxy = try JDWPDebugProxy(upstreamPort: vm.port)
        defer { proxy.stop() }
        let debugger = try #require(Sockets.connect(toPort: proxy.port))
        defer { close(debugger) }
        let vmSide = try vm.accept()
        defer { close(vmSide) }
        try send(Array("JDWP-Handshake".utf8), to: debugger)
        _ = try receive(14, from: vmSide)
        try send(Array("JDWP-Handshake".utf8), to: vmSide)
        _ = try receive(14, from: debugger)

        // Breakpoints that suspend only their own thread, on two threads.
        for (id, thread) in [(UInt32(1), main), (2, worker)] {
            let event = breakpoint(id: id, policy: 1, thread: thread)
            try send(event, to: vmSide)
            _ = try receive(event.count, from: debugger)
        }
        #expect(try await settles(proxy, to: .pausedInDebugger))

        let resumeMain = packet(id: 3, commandSet: 11, command: 3, data: main)
        try send(resumeMain, to: debugger)
        _ = try receive(resumeMain.count, from: vmSide)
        try await Task.sleep(for: .milliseconds(100))
        #expect(await proxy.currentState() == .pausedInDebugger, "The worker is still stopped")

        let resumeWorker = packet(id: 4, commandSet: 11, command: 3, data: worker)
        try send(resumeWorker, to: debugger)
        _ = try receive(resumeWorker.count, from: vmSide)
        #expect(try await settles(proxy, to: .runningUnderDebugger))
    }

    @Test
    func `counts VM wide suspensions`() {
        var suspensions = JDWPSuspensions()
        suspensions.debuggerSent(command(1, 8)) // VirtualMachine.Suspend, twice
        suspensions.debuggerSent(command(1, 8))
        suspensions.debuggerSent(command(1, 9)) // Resume once
        #expect(suspensions.isSuspended && suspensions.all == 1)
        suspensions.debuggerSent(command(1, 9))
        #expect(!suspensions.isSuspended)
        suspensions.debuggerSent(command(1, 9))
        #expect(suspensions.all == 0, "Counts never go below zero")

        // A breakpoint with the "all" policy is a VM-wide suspension.
        suspensions.vmSent(composite(policy: 2, kind: 2, thread: main))
        #expect(suspensions.count(of: worker) == 1)
        suspensions.debuggerSent(command(1, 9))
        #expect(!suspensions.isSuspended)
    }

    @Test
    func `a method invocation runs the VM until its reply`() {
        var suspensions = JDWPSuspensions()
        suspensions.vmSent(composite(policy: 2, kind: 2, thread: main)) // a breakpoint stops everything
        #expect(suspensions.isSuspended)
        // ClassType.InvokeMethod: class, thread, method, no arguments, options 0.
        let invoke = Array(repeating: UInt8(1), count: 8) + main + Array(repeating: UInt8(2), count: 8) + bigEndian(0) + bigEndian(0)
        suspensions.debuggerSent(command(3, 3, id: 20, data: invoke))
        #expect(!suspensions.isSuspended && suspensions.isInvoking, "every thread runs the method")
        suspensions.vmSent(JDWPPacket(id: 20, isReply: true, commandSet: 0, command: 0, errorCode: 0, data: []))
        #expect(suspensions.isSuspended && !suspensions.isInvoking, "stopped again once it returns")

        // INVOKE_SINGLE_THREADED leaves the other threads stopped.
        let singleThreaded = Array(invoke.dropLast(4)) + bigEndian(1)
        suspensions.debuggerSent(command(9, 6, id: 21, data: singleThreaded))
        #expect(suspensions.isSuspended && !suspensions.isInvoking)
    }

    @Test
    func `counts each threads suspensions`() {
        var suspensions = JDWPSuspensions()
        suspensions.debuggerSent(command(11, 2, data: worker)) // ThreadReference.Suspend
        suspensions.debuggerSent(command(1, 8)) // VirtualMachine.Suspend
        #expect(suspensions.count(of: worker) == 2 && suspensions.count(of: main) == 1)
        suspensions.debuggerSent(command(1, 9)) // VirtualMachine.Resume: one off every thread
        #expect(suspensions.count(of: worker) == 1 && suspensions.count(of: main) == 0)
        #expect(suspensions.isSuspended, "The worker was suspended on its own")
        suspensions.debuggerSent(command(11, 3, data: worker))
        #expect(!suspensions.isSuspended)
    }

    @Test
    func `a thread resumed alone while the VM is suspended stays at zero`() {
        var suspensions = JDWPSuspensions()
        suspensions.debuggerSent(command(1, 8))
        suspensions.debuggerSent(command(11, 3, data: main)) // resume just main
        #expect(suspensions.count(of: main) == 0 && suspensions.count(of: worker) == 1)
        suspensions.debuggerSent(command(11, 3, data: main))
        #expect(suspensions.count(of: main) == 0, "Already running")
        suspensions.debuggerSent(command(1, 8))
        #expect(suspensions.count(of: main) == 1 && suspensions.count(of: worker) == 2)
        suspensions.debuggerSent(command(1, 9))
        suspensions.debuggerSent(command(1, 9))
        #expect(!suspensions.isSuspended)
        #expect(suspensions == JDWPSuspensions())
    }

    @Test
    func `reads thread I ds at the V ms object ID size`() {
        var suspensions = JDWPSuspensions()
        // The debugger asks for ID sizes. The VM's objectIDs are 4 bytes.
        suspensions.debuggerSent(command(1, 7, id: 9))
        suspensions.vmSent(JDWPPacket(
            id: 9,
            isReply: true,
            commandSet: 0,
            command: 0,
            errorCode: 0,
            data: (bigEndian(8) + bigEndian(8) + bigEndian(4) + bigEndian(8) + bigEndian(8))[...]
        ))
        #expect(suspensions.objectIDSize == 4)
        let thread: [UInt8] = [0, 0, 0, 42]
        suspensions.vmSent(composite(policy: 1, kind: 2, thread: thread))
        #expect(suspensions.count(of: thread) == 1)
        suspensions.debuggerSent(command(11, 3, data: thread))
        #expect(!suspensions.isSuspended)
    }

    @Test
    func `dispose and threadless events`() {
        var suspensions = JDWPSuspensions()
        suspensions.vmSent(composite(policy: 1, kind: 2, thread: main))
        suspensions.vmSent(composite(policy: 0, kind: 2, thread: worker))
        #expect(suspensions.count(of: main) == 1 && suspensions.count(of: worker) == 0)
        // A thread-less event that suspends "its thread" still counts as a stop.
        suspensions.vmSent(composite(policy: 1, kind: 99, thread: []))
        suspensions.debuggerSent(command(11, 3, data: main))
        #expect(suspensions.isSuspended)
        suspensions.debuggerSent(command(1, 6)) // VirtualMachine.Dispose
        #expect(!suspensions.isSuspended)
    }

    @Test
    func `packets split across reads are still parsed`() {
        var seen: [(UInt8, UInt8)] = []
        let reader = PacketReader { seen.append(($0.commandSet, $0.command)) }
        let bytes = Array("JDWP-Handshake".utf8) + packet(id: 1, commandSet: 1, command: 9, data: [1, 2, 3]) + packet(
            id: 2,
            commandSet: 64,
            command: 100,
            data: [2]
        )
        for byte in bytes {
            reader.feed([byte][...])
        }
        #expect(seen.map(\.0) == [1, 64])
        #expect(seen.map(\.1) == [9, 100])
    }

    func command(_ commandSet: UInt8, _ command: UInt8, id: UInt32 = 1, data: [UInt8] = []) -> JDWPPacket {
        JDWPPacket(id: id, isReply: false, commandSet: commandSet, command: command, errorCode: 0, data: data[...])
    }

    /// An Event.Composite with one event of `kind` (2: breakpoint) on `thread`.
    func composite(policy: UInt8, kind: UInt8, thread: [UInt8]) -> JDWPPacket {
        JDWPPacket(
            id: 1,
            isReply: false,
            commandSet: 64,
            command: 100,
            errorCode: 0,
            data: ([policy] + bigEndian(1) + [kind] + bigEndian(7) + thread)[...]
        )
    }

    func breakpoint(id: UInt32, policy: UInt8, thread: [UInt8]) -> [UInt8] {
        // A location follows the thread: typeTag(1) classID(8) methodID(8) index(8).
        packet(
            id: id,
            commandSet: 64,
            command: 100,
            data: [policy] + bigEndian(1) + [2] + bigEndian(7) + thread + [1] + Array(repeating: 0, count: 24)
        )
    }

    func settles(_ proxy: JDWPDebugProxy, to state: TargetState) async throws -> Bool {
        try await Polling.until(.seconds(2), every: .milliseconds(10)) { await proxy.currentState() == state ? true : nil } ?? false
    }

    func packet(id: UInt32, commandSet: UInt8, command: UInt8, data: [UInt8]) -> [UInt8] {
        let length = UInt32(11 + data.count)
        return bigEndian(length) + bigEndian(id) + [0, commandSet, command] + data
    }

    func reply(id: UInt32) -> [UInt8] {
        bigEndian(11) + bigEndian(id) + [0x80, 0, 0]
    }

    func bigEndian(_ value: UInt32) -> [UInt8] {
        [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)]
    }

    func send(_ bytes: [UInt8], to socket: Int32) throws {
        let written = bytes.withUnsafeBytes { write(socket, $0.baseAddress, bytes.count) }
        try #require(written == bytes.count)
    }

    func receive(_ count: Int, from socket: Int32) throws -> [UInt8] {
        var result: [UInt8] = []
        var buffer = [UInt8](repeating: 0, count: count)
        while result.count < count {
            let read = systemRead(socket, &buffer, count - result.count)
            try #require(read > 0, "Connection closed early")
            result += buffer[0 ..< read]
        }
        return result
    }
}

/// A listening socket on localhost, standing in for a JVM's JDWP endpoint.
final class FakeSocketServer {

    let socket: Int32
    let port: UInt16

    init() throws {
        let listener = Sockets.makeTCP()
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: in_addr_t(INADDR_LOOPBACK).bigEndian)
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        try #require(bound == 0 && listen(listener, 1) == 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        _ = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(listener, $0, &length) }
        }
        socket = listener
        port = UInt16(bigEndian: address.sin_port)
    }

    deinit {
        close(socket)
    }

    func accept() throws -> Int32 {
        let client = systemAccept(socket, nil, nil)
        try #require(client >= 0)
        return client
    }
}

// The system calls, under either C library. The test types have methods of these names.
private func systemRead(_ descriptor: Int32, _ buffer: UnsafeMutableRawPointer?, _ count: Int) -> Int {
    #if canImport(Darwin)
    Darwin.read(descriptor, buffer, count)
    #else
    Glibc.read(descriptor, buffer, count)
    #endif
}

private func systemAccept(_ descriptor: Int32, _ address: UnsafeMutablePointer<sockaddr>?, _ length: UnsafeMutablePointer<socklen_t>?) -> Int32 {
    #if canImport(Darwin)
    Darwin.accept(descriptor, address, length)
    #else
    Glibc.accept(descriptor, address, length)
    #endif
}
