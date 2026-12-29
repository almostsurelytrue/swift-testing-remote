import Foundation
import Testing
@testable import UIDriverApp

/// The beacon over a real socket, answered from the main thread, as UIDriver asks it.
@Suite(.serialized)
struct UIDriverIdleTests {

    static let path = "/tmp/uidriver-idle-test-\(getpid()).sock"

    private func ask() throws -> String {
        let descriptor = socket(AF_UNIX, SOCK_STREAM, 0)
        defer { close(descriptor) }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: Self.path.utf8 + [0]) }
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(connected == 0, "connects to the beacon")
        let request = Array("status\n".utf8)
        _ = request.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        var reply: [UInt8] = []
        var byte: UInt8 = 0
        while read(descriptor, &byte, 1) == 1, byte != UInt8(ascii: "\n") {
            reply.append(byte)
        }
        return String(decoding: reply, as: UTF8.self)
    }

    @Test
    func `does nothing unless asked`() {
        #expect(!UIDriverIdle.startIfRequested(environment: [:]))
    }

    @Test
    func `reports busy work until it ends`() async throws {
        #expect(UIDriverIdle.startIfRequested(environment: [UIDriverIdle.environmentKey: Self.path]))
        #expect(try ask() == "idle")
        let loading = UIDriverIdle.begin("loading tasks")
        let saving = UIDriverIdle.begin("saving")
        #expect(try ask() == "busy\tloading tasks\tsaving")
        loading.end()
        loading.end()
        #expect(try ask() == "busy\tsaving")
        saving.end()
        #expect(try ask() == "idle")
        let value = await UIDriverIdle.track("tracked") { () async -> Int in
            #expect((try? ask()) == "busy\ttracked")
            return 42
        }
        #expect(value == 42)
        #expect(try ask() == "idle")
    }
}
