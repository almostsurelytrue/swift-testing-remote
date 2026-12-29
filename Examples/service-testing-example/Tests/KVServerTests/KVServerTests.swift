import Foundation
import ServiceTesting
import Testing

/// Every test case gets its own kv-server on its own port with an empty data
/// directory, so cases run in parallel.
@Suite(.enabled(if: ServerExecutable.kvServer.isBuilt, "Run swift build first"), .server(.kvServer))
struct KVServerTests {

    @Test
    func `stores values`() async throws {
        let kv = try await KVClient.connect()
        try await kv.ping()
        #expect(try await kv.get("greeting") == nil)
        try await kv.set("greeting", "hello")
        #expect(try await kv.get("greeting") == "hello")
        #expect(try await kv.delete("greeting"))
        #expect(try await !kv.delete("greeting"))
    }

    @Test
    func `reports error replies`() async throws {
        let kv = try await KVClient.connect()
        try await kv.set("name", "Ann")
        let error = await #expect(throws: ServiceError.self) { try await kv.increment("name") }
        #expect(error?.kind == .serverError)
        #expect(error?.description == "kv-server answered `INCR name` with ERR value is not an integer")
        #expect(try await kv.increment("visits") == 1, "A missing key counts from 0")
    }

    @Test
    func `expires keys`() async throws {
        let server = try TestServer.current
        let kv = try await KVClient.connect()
        try await kv.set("session", "abc", expiringAfter: .milliseconds(300))
        #expect(try await kv.get("session") == "abc")
        // Time the server spends at a breakpoint doesn't count against the wait.
        try await requireEventually("The session expires", timeout: .seconds(3), holds: server.process.holds) {
            try await kv.get("session") == nil
        }
    }

    @Test
    func `counts increments from concurrent clients`() async throws {
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 8 {
                group.addTask {
                    let kv = try await KVClient.connect()
                    for _ in 0 ..< 25 {
                        try await kv.increment("hits")
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(try await KVClient.connect().get("hits") == "200")
    }

    @Test
    func `keeps data across restarts`() async throws {
        let server = try TestServer.current
        try await KVClient.connect().set("color", "blue")
        let first = server.process
        try await server.restart()
        #expect(first.exit == .exited(0), "SIGTERM stops it cleanly")
        #expect(server.process.processIdentifier != first.processIdentifier)
        #expect(try await KVClient.connect().get("color") == "blue")
    }

    @Test
    func `reports A crash`() async throws {
        let server = try TestServer.current
        let kv = try await KVClient.connect()
        let error = await #expect(throws: ServiceError.self) { try await kv.crashServer() }
        #expect(error?.kind == .serverExited)
        #expect(error?.description.contains("was killed by SIGABRT while answering `DEBUG CRASH`") == true)
        #expect(error?.description.contains("crashing, as requested") == true, "The error ends with the server's log")
        #expect(await server.process.state == .notRunning)
    }

    @Test(.server(.kvServer, timeout: .milliseconds(300)))
    func `times out slow requests`() async throws {
        let kv = try await KVClient.connect()
        let error = await #expect(throws: ServiceError.self) { try await kv.stall(for: .seconds(1)) }
        #expect(error?.kind == .timedOut)
        // Its late reply would answer the next request, so that connection is closed.
        await #expect(throws: ServiceError.self) { try await kv.ping() }
        try await KVClient.connect().ping()
    }

    @Test
    func `cancelling A request ends it at once`() async throws {
        let kv = try await KVClient.connect()
        let request = Task { try await kv.stall(for: .seconds(4)) }
        try await Task.sleep(for: .milliseconds(100))
        let cancelled = ContinuousClock.now
        request.cancel()
        await #expect(throws: CancellationError.self) { try await request.value }
        #expect(ContinuousClock.now - cancelled < .seconds(2), "It doesn't wait for the reply")
        // The reply may still come, so the connection can't be used again.
        await #expect(throws: ServiceError.self) { try await kv.ping() }
        try await KVClient.connect().ping()
    }

    /// Six cases and four ports: two cases wait for a lease, and no two
    /// running cases ever share a server.
    @Test(arguments: 1 ... 6)
    func `gives each test case its own server`(case number: Int) async throws {
        let port = try TestServer.current.slot.port
        #expect(portsInUse.withLock { $0.insert(port).inserted }, "Port \(port) is already in use by another case")
        defer { portsInUse.withLock { _ = $0.remove(port) } }

        let kv = try await KVClient.connect()
        #expect(try await kv.get("owner") == nil, "Each lease starts with an empty data directory")
        try await kv.set("owner", "case-\(number)")
        try await kv.stall(for: .milliseconds(200))
        #expect(try await kv.get("owner") == "case-\(number)")
    }
}

private let portsInUse = Locked<Set<UInt16>>([])

/// Fails on purpose, to show how failures are reported: at the test's own
/// line, with the server's log and the request transcript attached.
///
///     SERVICEDRIVER_DEMO_FAILURES=1 swift test --filter FailureDemoTests
@Suite(
    .enabled(if: ServerExecutable.kvServer.isBuilt && ProcessInfo.processInfo.environment["SERVICEDRIVER_DEMO_FAILURES"] == "1"),
    .server(.kvServer)
)
struct FailureDemoTests {

    @Test
    func `error reply`() async throws {
        let kv = try await KVClient.connect()
        try await kv.set("name", "Ann")
        try await kv.increment("name")
    }

    @Test
    func crash() async throws {
        let kv = try await KVClient.connect()
        try await kv.increment("visits")
        try await kv.crashServer()
    }
}

/// Run by `Scripts/debug-demo.sh`. The server launches waiting for a
/// debugger. The script's LLDB attaches and stops it in `Store.increment`
/// for 8 seconds. The request has a 3-second timeout and passes only because
/// the driver holds it while the server is paused.
@Suite(
    .enabled(if: ServerExecutable.kvServer.isBuilt && ProcessInfo.processInfo.environment["SERVICEDRIVER_DEBUGGER_DEMO"] == "1"),
    .server(.kvServer, timeout: .seconds(3), waitForDebugger: true)
)
struct DebuggerTests {

    @Test
    func `waits out A breakpoint in the server`() async throws {
        let server = try TestServer.current
        #expect(await server.process.state == .runningUnderDebugger)
        let kv = try await KVClient.connect()

        let clock = ContinuousClock()
        let start = clock.now
        #expect(try await kv.increment("hits") == 1)
        #expect(clock.now - start > .seconds(6), "The request should have spanned the 8-second breakpoint")

        // The debugger cleared its breakpoint, so this runs straight through.
        #expect(try await kv.increment("hits") == 2)
    }
}
