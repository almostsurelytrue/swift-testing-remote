import BridgeCore

/// A failure talking to a server. With a call site, `TestingBridge` reports it
/// at that line of the test rather than as an error thrown out of the test.
public struct ServiceError: CallSiteError, Sendable {

    public enum Kind: Sendable {

        case launchFailed
        case connectionFailed
        /// No reply within the request timeout. The connection is closed, since
        /// the late reply would answer the next request.
        case timedOut
        /// The server exited (or crashed) before replying.
        case serverExited
        /// The server closed the connection but is still running.
        case connectionClosed
        /// The server replied with an error.
        case serverError
        /// The reply wasn't what the request calls for.
        case unexpectedReply
    }

    public var kind: Kind
    public var message: String
    public var callSite: CallSite?

    public var description: String {
        message
    }

    public init(_ kind: Kind, _ message: String, callSite: CallSite? = nil) {
        self.kind = kind
        self.message = message
        self.callSite = callSite
    }
}
