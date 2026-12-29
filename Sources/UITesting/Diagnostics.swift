#if canImport(UIKit)
import Foundation
import Testing
import XCUIAutomation

/// Where an element or query came from, carried along so failures can describe
/// it the way the test wrote it (`app.buttons[.save]`) and list what *is* on screen.
struct ElementContext: Sendable {

    var root: XCUIApplication?
    var path: String
    /// The element type the query was narrowed to, if known. Used to pick candidates.
    var elementType: ElementType?
    /// Overrides the session's timeout for this element or query.
    var timeout: Duration?

    var resolvedTimeout: Duration {
        timeout ?? AppSession.current?.configuration.resolvedTimeout ?? AppLaunchConfiguration.defaultTimeout
    }

    func appending(_ component: String, elementType: ElementType? = nil) -> Self {
        var context = self
        context.path += component
        if let elementType {
            context.elementType = elementType
        }
        return context
    }
}

/// Evaluates `isSatisfied` until it returns `true` or `timeout` elapses, giving up
/// the main actor between attempts. Always evaluates at least once. While the
/// app under test is paused in a debugger, it holds without asking XCUI, and
/// the deadline moves out by the time held (see ``DebuggerHolds``).
@MainActor
func poll(
    for timeout: Duration,
    every interval: Duration = .milliseconds(100),
    until isSatisfied: () -> Bool
) async throws -> Bool {
    let clock = ContinuousClock()
    var deadline = clock.now + timeout
    while true {
        deadline += try await DebuggerHolds.waitWhilePaused()
        if isSatisfied() {
            return true
        }
        let remaining = deadline - clock.now
        if remaining <= .zero {
            return false
        }
        try await Task.sleep(for: min(interval, remaining))
    }
}

/// Waits until `isSatisfied` returns `true`, for checks that span more than
/// one element (the order of a list's rows, say). On timeout, records an issue
/// at the caller, with `observed()` describing what was there instead, and
/// throws, like `#require`.
///
///     try await waitUntil("the list shows A, then B", observed: { "It shows \(titles)." }) {
///       titles == ["A", "B"]
///     }
@MainActor
public func waitUntil(
    _ description: String,
    timeout: Duration? = nil,
    observed: @MainActor () -> String = { "" },
    sourceLocation: SourceLocation = #_sourceLocation,
    _ isSatisfied: @MainActor () -> Bool
) async throws {
    let timeout = timeout ?? AppSession.current?.configuration.resolvedTimeout ?? AppLaunchConfiguration.defaultTimeout
    let met = try await poll(for: timeout, until: isSatisfied)
    if !met {
        let observation = observed()
        try #require(
            met,
            Comment(rawValue: "Waited \(timeout) for \(description).\(observation.isEmpty ? "" : " \(observation)")"),
            sourceLocation: sourceLocation
        )
    }
}

extension Duration {

    var timeInterval: TimeInterval {
        let (seconds, attoseconds) = components
        return Double(seconds) + Double(attoseconds) / 1e18
    }
}

/// Human-readable descriptions of elements, built from snapshots so they never
/// trigger XCUI's own "element not found" failure.
@MainActor
enum ElementDescription {

    /// The element's current attributes, or a note that it doesn't exist.
    static func observedState(of element: XCUIElement) -> String {
        guard let snapshot = try? element.snapshot() else {
            return "The element does not exist."
        }
        var parts = ["Observed: \(summary(of: snapshot))"]
        if !snapshot.isEnabled {
            parts.append("disabled")
        }
        if snapshot.isSelected {
            parts.append("selected")
        }
        if snapshot.hasFocus {
            parts.append("focused")
        }
        return parts.joined(separator: ", ")
    }

    static func summary(of snapshot: any XCUIElementSnapshot) -> String {
        var text = ElementType(snapshot.elementType).description
        if !snapshot.identifier.isEmpty {
            text += " id=\"\(snapshot.identifier)\""
        }
        if !snapshot.label.isEmpty {
            text += " label=\"\(snapshot.label)\""
        }
        if let value = snapshot.value.map(String.init(describing:)), !value.isEmpty {
            text += " value=\"\(value)\""
        }
        return text
    }

    /// Elements of the type being looked for that are on screen right now,
    /// from a single snapshot of the app.
    static func candidates(in context: ElementContext, limit: Int = 15) -> String? {
        guard let root = context.root, let snapshot = try? root.snapshot() else {
            return nil
        }
        var matches: [String] = []
        func visit(_ node: any XCUIElementSnapshot) {
            guard matches.count < limit else { return }
            let isCandidate = if let type = context.elementType {
                ElementType(node.elementType) == type
            } else {
                node.elementType != .application && !node.identifier.isEmpty
            }
            if isCandidate {
                matches.append("  " + summary(of: node))
            }
            node.children.forEach(visit)
        }
        visit(snapshot)
        let kind = context.elementType.map { "\($0) elements" } ?? "Elements with identifiers"
        guard !matches.isEmpty else {
            return "No \(kind.lowercased()) are on screen."
        }
        return "\(kind) on screen:\n" + matches.joined(separator: "\n")
    }
}
#endif
