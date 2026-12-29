import Foundation
import Testing
@_exported import TestingBridge

// A test integration for one command-line program, built only on
// TestingBridge: a trait that gives each test case its own running
// `calc` in its own leased scratch directory, and reports failures (with the
// transcript and standard error attached) at the test's line.

// MARK: Workspaces

/// Scratch directories, each leased by one test case at a time, across every
/// test process on this machine (like simulators or ports). Made on demand, up to
/// `limit`, and emptied at the start of each lease.
public struct WorkspaceProvider: ResourceProvider {

    public let root: URL
    public let limit: Int

    public var exhaustedDescription: String {
        "All \(limit) calc workspaces are leased."
    }

    public init(root: URL, limit: Int) {
        self.root = root
        self.limit = limit
    }

    public func candidates(maxAge: Duration) async throws -> [ResourceCandidate] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path)) ?? []
        return names.filter { $0.hasPrefix("workspace-") }.sorted().map { ResourceCandidate(id: "calc-\($0)", name: $0, isWarm: true) }
    }

    public func create(owner: String) async throws -> ResourceCandidate? {
        let existing = try await candidates(maxAge: .zero)
        guard existing.count < limit else {
            return nil
        }
        let used = Set(existing.map(\.name))
        let name = (1...).lazy.map { "workspace-\($0)" }.first { !used.contains($0) }!
        try FileManager.default.createDirectory(at: root.appendingPathComponent(name), withIntermediateDirectories: true)
        return ResourceCandidate(id: "calc-\(name)", name: name, isWarm: true)
    }

    /// Empties the directory, so every lease starts clean.
    public func prepare(_ candidate: ResourceCandidate) async throws -> URL {
        let directory = root.appendingPathComponent(candidate.name, isDirectory: true)
        for item in (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? [] {
            try FileManager.default.removeItem(at: item)
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    public func cleanUp(_ candidate: ResourceCandidate, policy: CleanupPolicy) -> String? {
        guard policy == .delete else {
            return nil
        }
        try? FileManager.default.removeItem(at: root.appendingPathComponent(candidate.name))
        return "deleted \(candidate.name)"
    }

    public func summary(capacity: Int) async throws -> String {
        "calc: up to \(capacity) at a time, each in its own workspace in \(root.path)."
    }
}

/// `CALC_*` settings (each also `TEST_RUNNER_CALC_*`).
public enum CalcSettings {

    static var settings: EnvironmentSettings {
        EnvironmentSettings(prefix: "CALC")
    }

    /// `CALC_DEBUG=1`: start `calc` suspended and wait for a debugger.
    public static var waitsForDebugger: Bool {
        settings.flag("DEBUG")
    }

    /// `CALC_TIMEOUT`, seconds a reply may take. Defaults to 5.
    public static var timeout: Duration {
        var settings = settings
        return settings.seconds("TIMEOUT") ?? .seconds(5)
    }

    static let pool = ResourcePool(
        provider: WorkspaceProvider(
            root: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("CalcTesting", isDirectory: true),
            limit: 8
        ),
        configuration: .init(
            capacity: 4,
            lockDirectory: FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("CalcTesting/locks", isDirectory: true),
            namespace: "calc",
            noticeSource: "CalcTesting"
        )
    )
}

// MARK: Session

/// The `calc` the `.calc` trait started for the current test case.
public final class CalcSession: Sendable {

    @TaskLocal
    static var scoped: CalcSession?

    /// The running program: send it input, expect output.
    public let process: InteractiveProcess
    /// This test case's own directory, empty when it started.
    public let workspace: URL
    public let timeout: Duration

    public var historyFile: URL {
        workspace.appendingPathComponent("history.txt")
    }

    /// The current test case's session. Fails if the test has no `.calc` trait.
    public static var current: CalcSession {
        get throws {
            guard let scoped else {
                throw InteractiveProcessError(message: "No calc is running for this test. Add the .calc(…) trait.", callSite: nil)
            }
            return scoped
        }
    }

    init(process: InteractiveProcess, workspace: URL, timeout: Duration) {
        self.process = process
        self.workspace = workspace
        self.timeout = timeout
    }

    /// Sends `input` and returns what `calc` printed before the next prompt
    /// (without the prompt or the final newline). Failures point at the caller.
    @discardableResult
    public func evaluate(
        _ input: String,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws -> String {
        try process.send(input + "\n", fileID: fileID, filePath: filePath, line: line, column: column)
        let output = try await process.expect("> ", timeout: timeout, fileID: fileID, filePath: filePath, line: line, column: column)
        return String(output.dropLast(2)).trimmingCharacters(in: .newlines)
    }
}

// MARK: Trait

/// Runs each test case against its own `calc`: leases a workspace, starts the
/// program there with `--history`, waits for its first prompt, and ends it
/// when the test case ends. A failing test gets `transcript.txt` and
/// `stderr.txt` attached.
public struct CalcTrait: TestTrait, SuiteTrait, TestScoping {

    public var executable: URL
    public var arguments: [String]
    private let id = UUID()

    public var isRecursive: Bool {
        true
    }

    public func scopeProvider(for test: Test, testCase: Test.Case?) -> Self? {
        guard testCase != nil else {
            return nil
        }
        return test.innermostTrait(ofType: Self.self)?.id == id ? self : nil
    }

    public func provideScope(for test: Test, testCase: Test.Case?, performing function: @Sendable () async throws -> Void) async throws {
        guard let testCase else {
            return try await function()
        }
        let lease = try await CalcSettings.pool.lease(owner: "\(test.id)")
        let debug = CalcSettings.waitsForDebugger
        let process: InteractiveProcess
        do {
            process = try InteractiveProcess.launch(
                executable,
                arguments: ["--history", lease.resource.appendingPathComponent("history.txt").path] + arguments,
                workingDirectory: lease.resource,
                startSuspended: debug,
                noticeSource: "CalcTesting"
            )
        } catch {
            // Nothing runs `finish` yet, so give the workspace back here.
            await lease.release()
            throw error
        }
        let session = CalcSession(process: process, workspace: lease.resource, timeout: CalcSettings.timeout)
        try await SessionScope.run(test: test, testCase: testCase) {
            if debug {
                try await process.waitForDebugger(timeout: .seconds(600))
            }
            try await process.expect("> ", timeout: session.timeout)
            try await CalcSession.$scoped.withValue(session) {
                try await function()
            }
        } finish: { testFailed in
            if testFailed {
                Attachment.record(process.transcript.text, named: "transcript.txt")
                Attachment.record(process.errorOutput, named: "stderr.txt")
            }
            await process.terminate()
            await lease.release()
        }
    }
}

public extension Trait where Self == CalcTrait {

    /// Each test case gets its own `calc` at `executable`, started with `arguments`.
    static func calc(_ executable: URL, arguments: [String] = []) -> Self {
        CalcTrait(executable: executable, arguments: arguments)
    }
}
