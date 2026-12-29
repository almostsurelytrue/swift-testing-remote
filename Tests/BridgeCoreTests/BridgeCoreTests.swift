@testable import BridgeCore
#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#endif
import Foundation
import Testing

func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appendingPathComponent("bridge-tests-\(UUID().uuidString)", isDirectory: true)
}

struct FileLockTests {

    let directory = temporaryDirectory()

    @Test
    func `is exclusive within A process`() throws {
        let first = try #require(try FileLock.tryAcquire("device", in: directory, owner: "first"))
        #expect(try FileLock.tryAcquire("device", in: directory, owner: "second") == nil)
        #expect(FileLock.lastOwner(of: "device", in: directory)?.hasSuffix("first") == true)
        #expect(first.release())
        #expect(!first.release())
        #expect(try FileLock.tryAcquire("device", in: directory, owner: "second") != nil)
    }

    @Test
    func `is exclusive across processes`() async throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        // lockf(1) holds an flock-compatible lock on the file while `sleep` runs.
        let holder = Process()
        holder.executableURL = URL(fileURLWithPath: "/usr/bin/lockf")
        holder.arguments = ["-k", directory.appendingPathComponent("shared.lock").path, "/bin/sleep", "2"]
        try holder.run()
        defer { holder.terminate() }
        let heldElsewhere = try await Polling.until(.seconds(2)) {
            try FileLock.tryAcquire("shared", in: directory, owner: "test").map { $0.release() } == nil ? true : nil
        }
        #expect(heldElsewhere == true)
        holder.terminate()
        holder.waitUntilExit()
        #expect(try await FileLock.acquire("shared", in: directory, owner: "test").isHeld)
    }
}

/// A provider of imaginary resources, to exercise the pool without devices.
final class FakeProvider: ResourceProvider {

    let limit: Int
    let prefix: String
    let prepared = Locked<[String]>([])
    let cleaned = Locked<[String]>([])
    let creationAttempts = Locked(0)
    private let made = Locked<[ResourceCandidate]>([])

    var exhaustedDescription: String {
        "All fake resources are leased."
    }

    init(limit: Int, warm: Int = 0, prefix: String = "fake") {
        self.limit = limit
        self.prefix = prefix
        made.value = (0 ..< warm).map { ResourceCandidate(id: "\(prefix)-\($0)", name: "\(prefix)-\($0)", isWarm: true) }
    }

    func candidates(maxAge: Duration) async throws -> [ResourceCandidate] {
        made.value
    }

    func create(owner: String) async throws -> ResourceCandidate? {
        creationAttempts.withLock { $0 += 1 }
        return made.withLock { made in
            guard made.count < limit else { return nil }
            let candidate = ResourceCandidate(id: "\(prefix)-\(made.count)", name: "\(prefix)-\(made.count)", isWarm: false)
            made.append(candidate)
            return candidate
        }
    }

    func prepare(_ candidate: ResourceCandidate) async throws -> String {
        prepared.withLock { $0.append(candidate.id) }
        return candidate.id
    }

    func cleanUp(_ candidate: ResourceCandidate, policy: CleanupPolicy) -> String? {
        cleaned.withLock { $0.append(candidate.id) }
        return "cleaned \(candidate.name)"
    }

    func summary(capacity: Int) async throws -> String {
        "fake pool of \(limit), \(capacity) at a time"
    }
}

/// Records which resources are in use and fails if one is used twice at once.
actor Occupancy {

    private(set) var peak = 0
    private var holders: Set<String> = []

    func enter(_ id: String) throws {
        try #require(!holders.contains(id), "\(id) was leased twice at once")
        holders.insert(id)
        peak = max(peak, holders.count)
    }

    func leave(_ id: String) {
        holders.remove(id)
    }
}

struct ResourcePoolTests {

    let directory = temporaryDirectory()

    func pool(_ provider: FakeProvider, capacity: Int, log: URL? = nil) -> ResourcePool<FakeProvider> {
        ResourcePool(
            provider: provider,
            configuration: .init(capacity: capacity, lockDirectory: directory, namespace: "fake", leaseLog: log)
        )
    }

    @Test
    func `capacity bounds concurrent leases`() async throws {
        let provider = FakeProvider(limit: 10)
        let pool = pool(provider, capacity: 3)
        let occupancy = Occupancy()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 12 {
                group.addTask {
                    try await pool.withLease { id in
                        try await occupancy.enter(id)
                        try await Task.sleep(for: .milliseconds(30))
                        await occupancy.leave(id)
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(await occupancy.peak == 3)
        #expect(try await provider.candidates(maxAge: .zero).count == 3, "Released resources are reused before new ones are made")
    }

    @Test
    func `pools sharing A lock directory never share A resource`() async throws {
        // Two pools over the same resources stand in for two runner processes.
        let log = directory.appendingPathComponent("leases.tsv")
        let provider = FakeProvider(limit: 3)
        let runners = [pool(provider, capacity: 2, log: log), pool(provider, capacity: 2, log: log)]
        let occupancy = Occupancy()
        try await withThrowingTaskGroup(of: Void.self) { group in
            for index in 0 ..< 16 {
                group.addTask {
                    try await runners[index % 2].withLease { id in
                        try await occupancy.enter(id)
                        try await Task.sleep(for: .milliseconds(20))
                        await occupancy.leave(id)
                    }
                }
            }
            try await group.waitForAll()
        }
        #expect(await occupancy.peak <= 3)
        let lines = try String(contentsOf: log, encoding: .utf8).split(separator: "\n")
        #expect(lines.count == 16)
    }

    @Test
    func `prefers warm resources`() async throws {
        let provider = FakeProvider(limit: 3, warm: 1)
        let lease = try await pool(provider, capacity: 1).lease()
        #expect(lease.resource == "fake-0")
        await lease.release()
    }

    @Test(.timeLimit(.minutes(1)))
    func `cancelling a wait for capacity ends it and keeps the slot count right`() async throws {
        let pool = pool(FakeProvider(limit: 2), capacity: 1)
        let held = try await pool.lease()
        let waiting = Task { try await pool.lease() }
        _ = try await Polling.until(.seconds(5), every: .milliseconds(5)) { await pool.hasWaitingLeases ? true : nil }
        waiting.cancel()
        await #expect(throws: CancellationError.self) { try await waiting.value }
        #expect(await !pool.hasWaitingLeases)
        await held.release()
        let next = try await pool.lease()
        #expect(await pool.isAtCapacity)
        await next.release()
        #expect(await !pool.isAtCapacity)
    }

    @Test(.timeLimit(.minutes(1)))
    func `a lease nobody released comes back when it's dropped`() async throws {
        let pool = pool(FakeProvider(limit: 1), capacity: 1)
        do {
            let dropped = try await pool.lease()
            #expect(dropped.resource == "fake-0")
        }
        let next = try await pool.lease()
        #expect(next.resource == "fake-0")
        await next.release()
    }

    @Test
    func `waiting at the limit doesn't keep asking for more resources`() async throws {
        let provider = FakeProvider(limit: 1)
        let (first, second) = (pool(provider, capacity: 1), pool(provider, capacity: 1))
        let held = try await first.lease()
        let waiting = Task { try await second.lease() }
        try await Task.sleep(for: .seconds(1))
        #expect(provider.creationAttempts.value == 2, "once to make it, once to hear there are no more")
        await held.release()
        await (try waiting.value).release()
    }

    @Test
    func `exit cleanup covers resources still leased here, but not elsewhere`() async throws {
        let cleanup = ExitCleanup()
        let mine = try #require(try FileLock.tryAcquire("mine", in: directory, owner: "this run"))
        let theirs = try #require(try FileLock.tryAcquire("theirs", in: directory, owner: "another run"))
        let cleaned = Locked<[String]>([])
        for (name, lock) in [("mine", mine), ("theirs", nil), ("idle", nil)] as [(String, FileLock?)] {
            cleanup.register(ResourceCandidate(id: name, name: name, isWarm: true), lockDirectory: directory, heldBy: lock, noticeSource: "BridgeTests") {
                cleaned.withLock { $0.append(name) }
                return nil
            }
        }
        cleanup.run()
        #expect(cleaned.value.sorted() == ["idle", "mine"])
        #expect(!mine.isHeld, "taken over, so nobody could lease it while it stopped")
        theirs.release()
    }
}

/// A target state that tests can change.
final class FakeTarget: TargetStateProvider {

    let state = Locked(TargetState.running)
    func currentState() async -> TargetState {
        state.value
    }
}

struct HoldGateTests {

    @Test
    func `waits while paused and extends deadlines`() async throws {
        let target = FakeTarget()
        let gate = HoldGate(name: "fake", state: target)
        target.state.value = .pausedInDebugger
        let resume = Task {
            try await Task.sleep(for: .milliseconds(400))
            target.state.value = .runningUnderDebugger
        }
        var attempts = 0
        // A 200ms wait that only succeeds on its second attempt, after a 400ms pause.
        let result = try await Polling.until(.milliseconds(200), every: .milliseconds(20), holds: gate) { () -> Bool? in
            try await gate.waitWhilePaused()
            attempts += 1
            return attempts >= 2 ? true : nil
        }
        try await resume.value
        #expect(result == true)
        #expect(gate.heldTime >= .milliseconds(300))
    }

    @Test
    func `waits held together count a pause once`() async throws {
        let target = FakeTarget()
        let gate = HoldGate(name: "fake", state: target)
        let clock = ContinuousClock()
        let start = clock.now
        target.state.value = .pausedInDebugger
        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 8 {
                group.addTask { try await gate.waitWhilePaused() }
            }
            try await Task.sleep(for: .milliseconds(300))
            gate.recordHeld(.milliseconds(200))
            target.state.value = .running
            try await group.waitForAll()
        }
        #expect(gate.heldTime >= .milliseconds(250))
        #expect(gate.heldTime <= clock.now - start)
        #expect(gate.heldTime(since: clock.now) == .zero)
    }

    @Test
    func `polling starts quick and slows down`() async throws {
        var attempts = 0
        _ = try await Polling.until(.milliseconds(300), every: .milliseconds(100), startingEvery: .milliseconds(1)) { () -> Bool? in
            attempts += 1
            return nil
        }
        #expect((6 ... 11).contains(attempts), "1, 2, 4, … 64, 100 ms apart: \(attempts)")
    }

    @Test
    func `without the gate the same wait times out`() async throws {
        var attempts = 0
        let result = try await Polling.until(.milliseconds(200), every: .milliseconds(20)) { () -> Bool? in
            if attempts == 0 {
                try await Task.sleep(for: .milliseconds(400))
            }
            attempts += 1
            return attempts >= 2 ? true : nil
        }
        #expect(result == nil)
    }

    @Test
    func `waits for A debugger to attach`() async throws {
        let target = FakeTarget()
        target.state.value = .suspended
        _ = Task {
            try await Task.sleep(for: .milliseconds(200))
            target.state.value = .pausedInDebugger
        }
        try await HoldGate(name: "fake", state: target).waitForDebugger(timeout: .seconds(2), instructions: "attach")
    }
}

struct LocalProcessStateTests {

    @Test
    func `tracks A stopped and exited process`() async throws {
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/bin/sleep")
        child.arguments = ["30"]
        try child.run()
        defer { child.terminate() }
        let pid = child.processIdentifier
        func settles(to state: TargetState) async throws -> Bool {
            try await Polling
                .until(.seconds(2), every: .milliseconds(20)) { LocalProcessState.state(of: pid) == state ? true : nil } ?? false
        }
        #expect(try await settles(to: .running))
        kill(pid, SIGSTOP)
        #expect(try await settles(to: .suspended))
        kill(pid, SIGCONT)
        #expect(try await settles(to: .running))
        child.terminate()
        child.waitUntilExit()
        #expect(LocalProcessState.state(of: pid) == .notRunning)
    }
}

struct EnvironmentSettingsTests {

    @Test
    func `scoped names win and test runner prefix works`() {
        var settings = EnvironmentSettings(prefix: "UIDRIVER", scope: "IOS", environment: [
            "UIDRIVER_POOL_SIZE": "2",
            "TEST_RUNNER_UIDRIVER_IOS_POOL_SIZE": "4",
            "UIDRIVER_CLEANUP": "Shutdown",
            "UIDRIVER_TARGETS": "ios, android ,",
        ])
        #expect(settings.positiveInt("POOL_SIZE") == 4)
        #expect(settings.choice("CLEANUP", as: CleanupPolicy.self) == .shutdown)
        #expect(settings.list("TARGETS") == ["ios", "android"])
        #expect(settings.name("POOL_SIZE") == "UIDRIVER_IOS_POOL_SIZE")
        #expect(settings.warnings.isEmpty)
    }

    @Test(arguments: ["inf", "nan", "-1", "1e300", "soon"])
    func `unusable durations are reported, not trapped on`(value: String) {
        var settings = EnvironmentSettings(prefix: "UIDRIVER", environment: ["UIDRIVER_TIMEOUT": value])
        #expect(settings.seconds("TIMEOUT") == nil)
        #expect(settings.warnings.count == 1)
    }

    @Test
    func `reports unusable values`() {
        var settings = EnvironmentSettings(prefix: "UIDRIVER", environment: ["UIDRIVER_POOL_SIZE": "lots", "UIDRIVER_CLEANUP": "wipe"])
        #expect(settings.positiveInt("POOL_SIZE") == nil)
        #expect(settings.choice("CLEANUP", as: CleanupPolicy.self) == nil)
        #expect(settings.warnings.count == 2)
    }
}

struct TranscriptTests {

    struct Failure: Error {}

    @Test
    func `records actions with timing and errors`() async throws {
        let transcript = Transcript(limit: 3)
        transcript.record("launch", "dev.example.App")
        try await transcript.measure("snapshot") { try await Task.sleep(for: .milliseconds(10)) }
        await #expect(throws: Failure.self) { try await transcript.measure("tap", "button") { throw Failure() } }
        transcript.record("terminate")
        #expect(transcript.allEntries.map(\.action) == ["snapshot", "tap", "terminate"], "Only the last 3 are kept")
        #expect(try #require(transcript.allEntries[0].duration) >= .milliseconds(10))
        #expect(transcript.text.contains("tap  button"))
        #expect(transcript.text.contains("✗"))
    }

    @Test
    func `combines repeats where asked to`() async {
        let transcript = Transcript()
        transcript.record("launch")
        for _ in 0 ..< 1000 {
            await transcript.measure("snapshot", combiningRepeats: true) {}
        }
        await transcript.measure("tap") {}
        await transcript.measure("tap") {}
        await transcript.measure("snapshot", combiningRepeats: true) {}
        #expect(transcript.allEntries.map(\.action) == ["launch", "snapshot", "tap", "tap", "snapshot"])
        #expect(transcript.allEntries.map(\.count) == [1, 1000, 1, 1, 1])
        #expect(transcript.text.contains("snapshot ×1000 ("))
    }
}
