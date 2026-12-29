#if canImport(UIKit)
import Testing
import XCUIAutomation

/// One problem found by ``LaunchedApp/auditAccessibility(_:ignoring:sourceLocation:)``.
@MainActor
public struct AccessibilityFinding: CustomStringConvertible {

    public let auditType: AccessibilityAuditType
    public let compactDescription: String
    public let detailedDescription: String
    /// The offending element, described from a snapshot, or `nil` if XCUI didn't
    /// name one or it no longer exists.
    public let elementSummary: String?
    /// The offending element, if XCUI named one.
    public let element: AppElement?

    public nonisolated var description: String {
        let subject = elementSummary.map { " (\($0))" } ?? ""
        return "Accessibility audit [\(auditType)]: \(compactDescription)\(subject)\n\(detailedDescription)"
    }

    init(_ issue: XCUIAccessibilityAuditIssue, context: ElementContext) {
        auditType = AccessibilityAuditType(issue.auditType)
        compactDescription = issue.compactDescription
        detailedDescription = issue.detailedDescription
        element = issue.element.map { AppElement($0, context: context.appending(".auditedElement")) }
        elementSummary = (try? issue.element?.snapshot()).map(ElementDescription.summary(of:))
    }
}

public extension LaunchedApp {

    /// Audits the app's current screen and records one Swift Testing issue per
    /// problem found, at the caller's line.
    ///
    /// XCUI's own audit reports problems through XCTest, which a Swift Testing
    /// test doesn't route reliably. This version collects them itself.
    ///
    /// - Parameters:
    ///   - auditTypes: The checks to run.
    ///   - shouldIgnore: Return `true` for findings that aren't problems.
    /// - Returns: The findings that weren't ignored.
    @discardableResult
    func auditAccessibility(
        _ auditTypes: AccessibilityAuditType = .all,
        ignoring shouldIgnore: (AccessibilityFinding) -> Bool = { _ in false },
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> [AccessibilityFinding] {
        var issues: [XCUIAccessibilityAuditIssue] = []
        try xcuiApplication.performAccessibilityAudit(for: auditTypes.xcui) { issue in
            issues.append(issue)
            return true // Handled here, so XCUI records nothing itself.
        }
        let findings = issues.map { AccessibilityFinding($0, context: context) }.filter { !shouldIgnore($0) }
        for finding in findings {
            Issue.record(Comment(rawValue: finding.description), sourceLocation: sourceLocation)
        }
        return findings
    }
}
#endif
