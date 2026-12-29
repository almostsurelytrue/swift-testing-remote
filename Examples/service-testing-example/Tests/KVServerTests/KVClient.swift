import Foundation
import ServiceTesting
import Testing

extension ServerExecutable {

    /// The `kv-server` that `swift build` puts next to this test bundle.
    static let kvServer = ServerExecutable(
        name: "kv-server",
        path: Bundle(for: BundleMarker.self).bundleURL.deletingLastPathComponent().appendingPathComponent("kv-server")
    ) { slot in
        ["--port", "\(slot.port)", "--data-dir", slot.dataDirectory.path]
    }
}

private final class BundleMarker {}

/// kv-server's protocol, typed, over the driver's line connection. Every
/// method takes its caller's source location, so an error reply, a timeout,
/// or a crash is reported at the test's own line.
struct KVClient {

    enum Reply: Equatable {

        case ok(String)
        case error(String)
        case integer(Int)
        case value(String)
        case null
    }

    let connection: ServiceConnection

    /// Connects to the current test case's server.
    static func connect(sourceLocation: SourceLocation = #_sourceLocation) async throws -> KVClient {
        try await KVClient(connection: TestServer.current.connect(sourceLocation: sourceLocation))
    }

    func ping(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await send("PING", expecting: .ok("PONG"), sourceLocation)
    }

    func set(
        _ key: String,
        _ value: String,
        expiringAfter lifetime: Duration? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let expiry = lifetime.map { " PX \(Int($0 / .milliseconds(1)))" } ?? ""
        try await send("SET \(key) \(value)\(expiry)", expecting: .ok("OK"), sourceLocation)
    }

    func get(_ key: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> String? {
        switch try await send("GET \(key)", sourceLocation) {
        case let .value(value): return value
        case .null: return nil
        case let reply: throw unexpected(reply, to: "GET \(key)", sourceLocation)
        }
    }

    /// Whether the key existed.
    @discardableResult
    func delete(_ key: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Bool {
        try await integer("DEL \(key)", sourceLocation) == 1
    }

    /// The new count.
    @discardableResult
    func increment(_ key: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Int {
        try await integer("INCR \(key)", sourceLocation)
    }

    /// Makes the server take `duration` to answer.
    func stall(for duration: Duration, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await send("DEBUG SLEEP \(Int(duration / .milliseconds(1)))", expecting: .ok("OK"), sourceLocation)
    }

    /// Makes the server abort.
    func crashServer(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        _ = try await send("DEBUG CRASH", sourceLocation)
    }

    private func integer(_ request: String, _ sourceLocation: SourceLocation) async throws -> Int {
        let reply = try await send(request, sourceLocation)
        guard case let .integer(number) = reply else {
            throw unexpected(reply, to: request, sourceLocation)
        }
        return number
    }

    /// Sends a request and parses the reply. Error replies throw.
    private func send(_ request: String, _ sourceLocation: SourceLocation) async throws -> Reply {
        let line = try await connection.send(request, at: CallSite(sourceLocation))
        let reply: Reply = switch (line.first, line.dropFirst()) {
        case let ("+", text): .ok(String(text))
        case let ("-", text): .error(String(text))
        case let (":", number) where Int(number) != nil: .integer(Int(number)!)
        case let ("$", value): .value(String(value))
        case ("_", ""): .null
        default: throw ServiceError(
                .unexpectedReply,
                "Couldn't parse \(line.debugDescription), the reply to `\(request)`.",
                callSite: CallSite(sourceLocation)
            )
        }
        if case let .error(message) = reply {
            throw ServiceError(.serverError, "kv-server answered `\(request)` with \(message)", callSite: CallSite(sourceLocation))
        }
        return reply
    }

    private func send(_ request: String, expecting expected: Reply, _ sourceLocation: SourceLocation) async throws {
        let reply = try await send(request, sourceLocation)
        guard reply == expected else {
            throw unexpected(reply, to: request, sourceLocation)
        }
    }

    private func unexpected(_ reply: Reply, to request: String, _ sourceLocation: SourceLocation) -> ServiceError {
        ServiceError(.unexpectedReply, "Unexpected reply \(reply) to `\(request)`.", callSite: CallSite(sourceLocation))
    }
}
