import Foundation
@_exported import ServiceDriver
import Testing
@_exported import TestingBridge

/// Gives each test case a fresh server: leases a port and an empty data
/// directory, launches the server there, and stops it when the test case
/// ends. If the test failed, the server's log and the transcript of every
/// request are attached.
///
/// Apply it to a suite or a test. The innermost one applies, so a test can
/// override its suite's. Test cases run in parallel, each with its own server.
public struct ServerTrait: TestTrait, SuiteTrait, TestScoping {

    public var executable: ServerExecutable
    /// Request timeout. `nil` follows `SERVICEDRIVER_TIMEOUT` (5 seconds).
    public var timeout: Duration?
    /// Launch suspended and wait for a debugger. `nil` follows `SERVICEDRIVER_DEBUG_SERVER`.
    public var waitForDebugger: Bool?
    /// When to attach the server's output, `server.log`.
    public var log: CapturePolicy
    /// When to attach `transcript.txt`.
    public var transcript: CapturePolicy
    private let id = UUID()

    public var isRecursive: Bool {
        true
    }

    public func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        // Only test cases get a scope, and only from the innermost trait: inherited
        // suite traits come before a test's own.
        guard testCase != nil, let innermost = test.innermostTrait(ofType: Self.self) else {
            return nil
        }
        return innermost.id == id ? self : nil
    }

    public func provideScope(
        for test: Test,
        testCase: Test.Case?,
        performing function: @Sendable () async throws -> Void
    ) async throws {
        guard let testCase else {
            return try await function()
        }
        let server = TestServer(
            executable: executable,
            timeout: timeout ?? ServiceSettings.requestTimeout,
            waitForDebugger: waitForDebugger ?? ServiceSettings.waitsForDebugger
        )
        try await SessionScope.run(test: test, testCase: testCase) {
            try await server.start(owner: "\(test.id)")
            try await TestServer.$scoped.withValue(server) {
                try await function()
            }
        } finish: { testFailed in
            await server.finish(testFailed: testFailed, log: log, transcript: transcript)
        }
    }
}

public extension Trait where Self == ServerTrait {

    /// Runs each test case against its own `executable`, available as
    /// ``TestServer/current``.
    static func server(
        _ executable: ServerExecutable,
        timeout: Duration? = nil,
        waitForDebugger: Bool? = nil,
        log: CapturePolicy = .onFailure,
        transcript: CapturePolicy = .onFailure
    ) -> Self {
        ServerTrait(executable: executable, timeout: timeout, waitForDebugger: waitForDebugger, log: log, transcript: transcript)
    }
}

/// The server the `.server` trait launched for the current test case.
public final class TestServer: Sendable {

    @TaskLocal
    static var scoped: TestServer?

    /// The current test case's server. Throws outside a `.server` trait.
    public static var current: TestServer {
        get throws {
            guard let scoped else {
                throw ServiceError(.launchFailed, "No server is running for this test. Add .server(…) to the test or its suite.")
            }
            return scoped
        }
    }

    public let executable: ServerExecutable
    public let timeout: Duration
    public let waitForDebugger: Bool
    /// Every launch, connection, and request, across restarts.
    public let transcript = Transcript()
    private let state = Locked<(lease: Lease<ServerSlot>?, launches: [ServerProcess])>((nil, []))

    /// The running server, or the new one after ``restart(sourceLocation:)``.
    public var process: ServerProcess {
        state.value.launches.last!
    }

    public var slot: ServerSlot {
        state.value.lease!.resource
    }

    init(executable: ServerExecutable, timeout: Duration, waitForDebugger: Bool) {
        self.executable = executable
        self.timeout = timeout
        self.waitForDebugger = waitForDebugger
    }

    /// Opens a connection to the server. Failures are reported at the caller.
    public func connect(framing: MessageFraming = .lines, sourceLocation: SourceLocation = #_sourceLocation) async throws -> ServiceConnection {
        try await process.connect(timeout: timeout, framing: framing, at: CallSite(sourceLocation))
    }

    /// Stops the server and launches it again in the same slot, keeping its
    /// data directory.
    public func restart(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        await process.stop()
        do {
            try await launch()
        } catch var error as ServiceError {
            error.callSite = CallSite(sourceLocation)
            throw error
        }
    }

    func start(owner: String) async throws {
        let lease = try await ServerPool.shared.lease(owner: owner)
        state.withLock { $0.lease = lease }
        transcript.record("leased", "port \(lease.resource.port)")
        try await launch()
    }

    func finish(testFailed: Bool, log: CapturePolicy, transcript capture: CapturePolicy) async {
        let (lease, launches) = state.value
        for process in launches {
            await process.stop()
            if log.shouldCapture(testFailed: testFailed) {
                Attachment.record(process.logText, named: process.log.lastPathComponent)
            }
        }
        if capture.shouldCapture(testFailed: testFailed) {
            Attachment.record(transcript.text, named: "transcript.txt")
        }
        await lease?.release()
    }

    private func launch() async throws {
        let launches = state.value.launches.count
        let log = slot.logDirectory.appendingPathComponent(launches == 0 ? "server.log" : "server-\(launches + 1).log")
        let process = try await ServerProcess.launch(
            executable,
            in: slot,
            log: log,
            waitForDebugger: waitForDebugger,
            transcript: transcript
        )
        state.withLock { $0.launches.append(process) }
    }
}

public extension CallSite {

    /// For clients built on ``ServiceConnection`` that take a Swift Testing
    /// `sourceLocation: SourceLocation = #_sourceLocation`.
    init(_ location: SourceLocation) {
        self.init(fileID: location.fileID, filePath: location.filePath, line: location.line, column: location.column)
    }
}
