#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import CBridgeProcess
import Foundation

/// What happens to the resources a process leased when it exits normally.
public enum CleanupPolicy: String, Sendable, CaseIterable {

    /// Leave them as they are (booted, running), so the next run starts fast.
    case keep
    /// Stop them, but keep them for next time.
    case shutdown
    /// Remove them, if the provider created them.
    case delete
}

/// A resource a pool can lease, as its provider reports it.
public struct ResourceCandidate: Sendable, Hashable {

    /// Globally unique and stable. Also the lock name.
    public var id: String
    /// For people: "UIDriver-iOS-2", "UIDriver-Android-1".
    public var name: String
    /// Ready without preparation (booted, running). Warm candidates are tried first.
    public var isWarm: Bool

    public init(id: String, name: String, isWarm: Bool) {
        self.id = id
        self.name = name
        self.isWarm = isWarm
    }
}

/// Supplies the resources a ``ResourcePool`` leases: devices, servers,
/// accounts, anything a test needs exclusively.
public protocol ResourceProvider: Sendable {

    associatedtype Resource: Sendable

    /// The resources that may be leased, in preference order. `maxAge` says how
    /// stale a cached list may be.
    func candidates(maxAge: Duration) async throws -> [ResourceCandidate]

    /// Creates another resource, or returns `nil` if no more may exist. Called
    /// with the pool's creation lock held, so creation is serialized across
    /// every process sharing the lock directory.
    func create(owner: String) async throws -> ResourceCandidate?

    /// Makes a leased candidate ready (boots it, say) and returns the handle.
    /// Called with the candidate's lock held.
    func prepare(_ candidate: ResourceCandidate) async throws -> Resource

    /// Applies `policy` to a resource this process leased, at exit. Runs
    /// synchronously with the resource's lock held. Returns what it did, for the
    /// exit notice, or `nil` if nothing.
    func cleanUp(_ candidate: ResourceCandidate, policy: CleanupPolicy) -> String?

    /// One line saying what the pool hands out, printed at the first lease.
    func summary(capacity: Int) async throws -> String

    /// Says why a lease is waiting when every resource is busy elsewhere.
    var exhaustedDescription: String { get }
}

/// Hands out resources for exclusive use.
///
/// Every lease holds a ``FileLock`` named after the resource, so leases are
/// exclusive across tasks *and* across processes sharing the lock directory:
/// several test runners (CI shards, a developer's terminal) can draw from the
/// same resources without ever using one at the same time. `capacity` bounds
/// how many leases this process holds at once.
public actor ResourcePool<Provider: ResourceProvider> {

    public struct Configuration: Sendable {

        public var capacity: Int
        public var lockDirectory: URL
        /// Names the creation lock, so pools of different kinds don't serialize
        /// each other.
        public var namespace: String
        public var cleanup: CleanupPolicy
        /// If set, every released lease appends a line here: resource ID, start,
        /// end, pid, owner, tab-separated. Several processes can share one log.
        public var leaseLog: URL?
        /// Printed before the summary at the first lease.
        public var warnings: [String]
        /// Labels the pool's notices.
        public var noticeSource: String

        public init(
            capacity: Int,
            lockDirectory: URL,
            namespace: String,
            cleanup: CleanupPolicy = .keep,
            leaseLog: URL? = nil,
            warnings: [String] = [],
            noticeSource: String = "UIDriver"
        ) {
            self.capacity = max(1, capacity)
            self.lockDirectory = lockDirectory
            self.namespace = namespace
            self.cleanup = cleanup
            self.leaseLog = leaseLog
            self.warnings = warnings
            self.noticeSource = noticeSource
        }
    }

    public nonisolated let provider: Provider
    public nonisolated let configuration: Configuration
    private var freeSlots: Int
    private var slotWaiters: [(id: Int, continuation: CheckedContinuation<Void, any Error>)] = []
    private var nextWaiter = 0
    private var hasAnnounced = false
    private var hasAnnouncedWaiting = false

    public init(provider: Provider, configuration: Configuration) {
        self.provider = provider
        self.configuration = configuration
        self.freeSlots = configuration.capacity
    }

    /// Waits for a free slot, claims an idle resource (creating one if all are
    /// busy and the provider allows it), and prepares it.
    ///
    /// - Parameter owner: Recorded in the lock file, to show who has it.
    public func lease(owner: String = "") async throws -> Lease<Provider.Resource> {
        try await announce()
        try await acquireSlot()
        do {
            let (candidate, lock) = try await claim(owner: owner)
            let resource: Provider.Resource
            do {
                resource = try await provider.prepare(candidate)
            } catch {
                lock.release()
                throw error
            }
            if configuration.cleanup != .keep {
                let provider = provider
                let policy = configuration.cleanup
                ExitCleanup.shared.register(
                    candidate,
                    lockDirectory: configuration.lockDirectory,
                    heldBy: lock,
                    noticeSource: configuration.noticeSource
                ) {
                    provider.cleanUp(candidate, policy: policy)
                }
            }
            let acquired = Date()
            return Lease(resource: resource, candidate: candidate, owner: owner, acquired: acquired, lock: lock) { [weak self] in
                await self?.release(candidate, lock: lock, owner: owner, acquired: acquired)
            }
        } catch {
            releaseSlot()
            throw error
        }
    }

    /// Runs `body` with an exclusively leased resource and releases it afterwards.
    public nonisolated func withLease<Result: Sendable>(
        owner: String = "",
        _ body: (Provider.Resource) async throws -> Result
    ) async throws -> Result {
        let lease = try await lease(owner: owner)
        do {
            let result = try await body(lease.resource)
            await lease.release()
            return result
        } catch {
            await lease.release()
            throw error
        }
    }

    public func summary() async throws -> String {
        try await provider.summary(capacity: configuration.capacity)
    }

    /// Whether this process holds as many leases as its capacity allows, so
    /// a new lease would wait for one to be released.
    public var isAtCapacity: Bool {
        freeSlots == 0
    }

    /// Whether a lease in this process is waiting for capacity.
    public var hasWaitingLeases: Bool {
        !slotWaiters.isEmpty
    }

    private func release(_ candidate: ResourceCandidate, lock: FileLock, owner: String, acquired: Date) {
        let released = Date()
        guard lock.release() else {
            return
        }
        releaseSlot()
        if let log = configuration.leaseLog {
            let times = [acquired, released].map { String(format: "%.3f", $0.timeIntervalSince1970) }
            let line = ([candidate.id] + times + ["\(getpid())", owner]).joined(separator: "\t") + "\n"
            // One write per line, with O_APPEND, so lines from several processes don't interleave.
            let descriptor = open(log.path, O_WRONLY | O_APPEND | O_CREAT | O_CLOEXEC, 0o644)
            if descriptor >= 0 {
                _ = line.withCString { write(descriptor, $0, strlen($0)) }
                close(descriptor)
            }
        }
    }

    private func announce() async throws {
        guard !hasAnnounced else {
            return
        }
        hasAnnounced = true
        for warning in configuration.warnings {
            Notices.post(warning, from: configuration.noticeSource)
        }
        try await Notices.post(summary(), from: configuration.noticeSource)
    }

    private func acquireSlot() async throws {
        try Task.checkCancellation()
        if freeSlots > 0 {
            freeSlots -= 1
            return
        }
        nextWaiter += 1
        let id = nextWaiter
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                // Cancelled before it got in line, so the handler found nothing.
                if Task.isCancelled {
                    continuation.resume(throwing: CancellationError())
                } else {
                    slotWaiters.append((id, continuation))
                }
            }
        } onCancel: {
            Task { await self.cancelWait(id) }
        }
    }

    private func cancelWait(_ id: Int) {
        // Gone if it was handed a slot in the meantime. Its lease then proceeds.
        if let index = slotWaiters.firstIndex(where: { $0.id == id }) {
            slotWaiters.remove(at: index).continuation.resume(throwing: CancellationError())
        }
    }

    private func releaseSlot() {
        if slotWaiters.isEmpty {
            freeSlots += 1
        } else {
            // The slot passes straight to the next waiter.
            slotWaiters.removeFirst().continuation.resume()
        }
    }

    private func claim(owner: String) async throws -> (ResourceCandidate, FileLock) {
        let clock = ContinuousClock()
        let started = clock.now
        var maxAge = Duration.seconds(10)
        var nextCreation = started
        while true {
            try Task.checkCancellation()
            if let claim = try await claimIdle(provider.candidates(maxAge: maxAge), owner: owner) {
                return claim
            }
            // Finding out that no more may be created can be slow (it lists every
            // resource afresh), and rarely changes, so ask only now and then.
            if clock.now >= nextCreation {
                switch try await create(owner: owner) {
                case let .claimed(candidate, lock): return (candidate, lock)
                case .takenByAnother: break
                case .limitReached: nextCreation = clock.now + .seconds(3)
                }
            }
            // Everything is leased, by this process or others, and no more may be
            // created. Locks are released by whoever holds them, so poll them.
            if !hasAnnouncedWaiting, clock.now - started > .seconds(3) {
                hasAnnouncedWaiting = true
                Notices.post("\(provider.exhaustedDescription) Waiting for one to free up.", from: configuration.noticeSource)
            }
            maxAge = .seconds(5)
            try await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Warm candidates first, so leases skip preparation when they can.
    private func claimIdle(_ candidates: [ResourceCandidate], owner: String) throws -> (ResourceCandidate, FileLock)? {
        for candidate in candidates.filter(\.isWarm) + candidates.filter({ !$0.isWarm }) {
            if let lock = try FileLock.tryAcquire(candidate.id, in: configuration.lockDirectory, owner: owner) {
                return (candidate, lock)
            }
        }
        return nil
    }

    private enum Creation {

        case claimed(ResourceCandidate, FileLock)
        case takenByAnother
        case limitReached
    }

    private func create(owner: String) async throws -> Creation {
        // One creator at a time across processes, so names and limits hold.
        let creation = try await FileLock.acquire("create-\(configuration.namespace)", in: configuration.lockDirectory, owner: owner)
        defer { creation.release() }
        // Another runner may have released or created one while we waited.
        if let (candidate, lock) = try await claimIdle(provider.candidates(maxAge: .zero), owner: owner) {
            return .claimed(candidate, lock)
        }
        guard let created = try await provider.create(owner: owner) else {
            return .limitReached
        }
        // A runner that isn't creating (it holds no creation lock) can see the new
        // resource in its candidates and claim it first. That's fine: it's in use
        // either way, so go around again.
        guard let lock = try FileLock.tryAcquire(created.id, in: configuration.lockDirectory, owner: owner) else {
            return .takenByAnother
        }
        return .claimed(created, lock)
    }
}

/// Exclusive use of one resource until ``release()``, or until nothing refers to
/// the lease any more.
public final class Lease<Resource: Sendable>: Sendable {

    public let resource: Resource
    public let candidate: ResourceCandidate
    public let owner: String
    public let acquired: Date
    private let lock: FileLock
    private let onRelease: @Sendable () async -> Void

    init(
        resource: Resource,
        candidate: ResourceCandidate,
        owner: String,
        acquired: Date,
        lock: FileLock,
        onRelease: @escaping @Sendable () async -> Void
    ) {
        self.resource = resource
        self.candidate = candidate
        self.owner = owner
        self.acquired = acquired
        self.lock = lock
        self.onRelease = onRelease
    }

    deinit {
        // Dropped without a release: give the resource and the slot back anyway.
        if lock.isHeld {
            Task { [onRelease] in await onRelease() }
        }
    }

    /// Returns the resource to its pool. Safe to call more than once.
    public func release() async {
        await onRelease()
    }
}

/// Runs each leased resource's cleanup when the process exits.
///
/// It runs from `atexit`, so it works the same under `swift test`,
/// xcodebuild, and custom runners. It also runs when the process is
/// interrupted (SIGINT, as from Ctrl-C), terminated (SIGTERM), or hung up on
/// (SIGHUP), unless something else already handles that signal. The signal
/// then takes its default effect. A second signal while cleanup runs ends the
/// process at once. Nothing runs for SIGKILL. Resources this process still
/// leases (a test was interrupted) are cleaned up too. Ones another runner
/// holds at the time are left alone.
public final class ExitCleanup: Sendable {

    private struct Entry: Sendable {

        var candidate: ResourceCandidate
        var lockDirectory: URL
        /// The latest lease's claim. While it's held, this process has the resource.
        var lock: FileLock?
        var noticeSource: String
        var action: @Sendable () -> String?
    }

    public static let shared = ExitCleanup()

    private let entries = Locked<[String: Entry]>([:])
    private let isRegistered = Locked(false)
    private let hasRun = Locked(false)
    private let signalSources = Locked<[any DispatchSourceSignal]>([])

    /// - Parameter lock: This process's claim on the resource, if it has one.
    public func register(
        _ candidate: ResourceCandidate,
        lockDirectory: URL,
        heldBy lock: FileLock? = nil,
        noticeSource: String = "UIDriver",
        action: @escaping @Sendable () -> String?
    ) {
        let entry = Entry(candidate: candidate, lockDirectory: lockDirectory, lock: lock, noticeSource: noticeSource, action: action)
        entries.withLock { $0[candidate.id] = entry }
        let needsRegistering = isRegistered.withLock { registered in
            defer { registered = true }
            return !registered
        }
        if needsRegistering {
            atexit { ExitCleanup.shared.run() }
            installSignalHandlers()
        }
    }

    /// Handles SIGINT, SIGTERM, and SIGHUP where nothing else does: runs
    /// cleanup, then restores the default action and raises the signal again.
    private func installSignalHandlers() {
        var sources: [any DispatchSourceSignal] = []
        for signalNumber in [SIGINT, SIGTERM, SIGHUP] {
            guard cbp_signal_is_default(signalNumber) else {
                continue
            }
            signal(signalNumber, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: signalNumber, queue: .global())
            source.setEventHandler {
                // A second signal ends the process without waiting for cleanup.
                signal(signalNumber, SIG_DFL)
                ExitCleanup.shared.post("Interrupted (signal \(signalNumber)). Cleaning up leased resources.")
                ExitCleanup.shared.run()
                kill(getpid(), signalNumber)
            }
            source.resume()
            sources.append(source)
        }
        signalSources.value = sources
    }

    func run() {
        let alreadyRan = hasRun.withLock { ran in
            defer { ran = true }
            return ran
        }
        guard !alreadyRan else {
            return
        }
        var claimed: [(Entry, FileLock)] = []
        for entry in entries.value.values.sorted(by: { $0.candidate.name < $1.candidate.name }) {
            // A lease still held is taken over, so nobody else gets the resource
            // while it's being stopped.
            if let lock = entry.lock?.takeOver() ?? (try? FileLock.tryAcquire(entry.candidate.id, in: entry.lockDirectory, owner: "exit cleanup")) {
                claimed.append((entry, lock))
            }
        }
        // Stopping devices takes a second or two each, so do them together.
        let actions = claimed.map(\.0.action)
        let results = Locked([String?](repeating: nil, count: actions.count))
        DispatchQueue.concurrentPerform(iterations: actions.count) { index in
            let outcome = actions[index]()
            results.withLock { $0[index] = outcome }
        }
        claimed.forEach { $0.1.release() }
        let outcomes = zip(claimed.map(\.0.noticeSource), results.value)
        for source in Set(claimed.map(\.0.noticeSource)).sorted() {
            let done = outcomes.filter { $0.0 == source }.compactMap(\.1)
            if !done.isEmpty {
                Notices.post(done.joined(separator: ", ") + " (cleanup at exit).", from: source)
            }
        }
    }

    /// Posts `message` once for each layer that has resources here.
    private func post(_ message: String) {
        for source in Set(entries.value.values.map(\.noticeSource)).sorted() {
            Notices.post(message, from: source)
        }
    }
}
