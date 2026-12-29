#if canImport(UIKit)
import Foundation
import Testing
import XCUIAutomation

/// A query for elements in the app under test.
///
/// It's lazy: nothing is resolved until you read from it or act on one of its
/// elements. The raw `XCUIElementQuery` is ``xcuiQuery``.
@MainActor
public struct AppQuery: ElementQueryProviding, CustomStringConvertible {

    /// The underlying query. Using its members takes `import XCUIAutomation`.
    /// Nothing in UITesting needs it.
    public let xcuiQuery: XCUIElementQuery
    let context: ElementContext

    public nonisolated var description: String {
        context.path
    }

    /// The only element matching this query.
    public var element: AppElement {
        AppElement(xcuiQuery.element, context: context.appending(".element"))
    }

    /// The first element matching this query. Faster than ``element`` because it
    /// stops at the first match, but it doesn't catch ambiguous queries.
    public var first: AppElement {
        AppElement(xcuiQuery.firstMatch, context: context.appending(".first"))
    }

    /// The number of elements currently matching. Resolves the query.
    public var count: Int {
        xcuiQuery.count
    }

    /// Every element currently matching, bound by index. Resolves the query.
    public var elements: [AppElement] {
        xcuiQuery.allElementsBoundByIndex.enumerated().map { index, element in
            AppElement(element, context: context.appending("[\(index)]"))
        }
    }

    /// Snapshots of every element currently matching. Resolves the query once.
    public var snapshots: [ElementSnapshot] {
        xcuiQuery.allElementsBoundByIndex.compactMap { try? $0.snapshot() }.map(ElementSnapshot.init)
    }

    /// The query as XCUI describes it, with the elements it currently matches.
    public var debugDescription: String {
        xcuiQuery.debugDescription
    }

    init(_ query: XCUIElementQuery, context: ElementContext) {
        self.xcuiQuery = query
        self.context = context
    }

    public func _descendants(matching type: ElementType, named name: String) -> AppQuery {
        AppQuery(xcuiQuery.descendants(matching: type.xcui), context: context.appending(".\(name)", elementType: type))
    }

    // MARK: Elements

    /// The single element whose `identifier` is `id`. Acting on it fails if no
    /// element, or more than one element, matches.
    public subscript(_ id: AccessibilityID) -> AppElement {
        AppElement(xcuiQuery.matching(id.predicate).element, context: context.appending("[.\(id)]"))
    }

    /// The element matching `key` by XCUI's rules: identifier, label, title, or value.
    public subscript(_ key: String) -> AppElement {
        AppElement(xcuiQuery[key], context: context.appending("[\"\(key)\"]"))
    }

    /// The element at `index`, in the order XCUI reports matches.
    public subscript(_ index: Int) -> AppElement {
        AppElement(xcuiQuery.element(boundBy: index), context: context.appending("[\(index)]"))
    }

    // MARK: Refining

    public func matching(_ predicate: NSPredicate) -> AppQuery {
        AppQuery(xcuiQuery.matching(predicate), context: context.appending(".matching(\(predicate.predicateFormat))"))
    }

    public func matching(_ id: AccessibilityID) -> AppQuery {
        AppQuery(xcuiQuery.matching(id.predicate), context: context.appending(".matching(.\(id))"))
    }

    /// Matching elements of `type`, optionally with identifier `id`.
    public func matching(_ type: ElementType, _ id: AccessibilityID? = nil) -> AppQuery {
        let idText = id.map { ", .\($0)" } ?? ""
        return AppQuery(
            xcuiQuery.matching(type.xcui, identifier: id?.rawValue),
            context: context.appending(".matching(.\(type.rawValue)\(idText))", elementType: type)
        )
    }

    public func matching(label: String) -> AppQuery {
        AppQuery(
            xcuiQuery.matching(NSPredicate(format: "label == %@", label)),
            context: context.appending(".matching(label: \"\(label)\")")
        )
    }

    public func matching(labelContaining substring: String) -> AppQuery {
        AppQuery(
            xcuiQuery.matching(NSPredicate(format: "label CONTAINS %@", substring)),
            context: context.appending(".matching(labelContaining: \"\(substring)\")")
        )
    }

    public func matching(value: String) -> AppQuery {
        AppQuery(
            xcuiQuery.matching(NSPredicate(format: "value == %@", value)),
            context: context.appending(".matching(value: \"\(value)\")")
        )
    }

    /// Elements that have a descendant matching `predicate`.
    public func containing(_ predicate: NSPredicate) -> AppQuery {
        AppQuery(xcuiQuery.containing(predicate), context: context.appending(".containing(\(predicate.predicateFormat))"))
    }

    /// Elements that have a descendant of `type`, optionally with identifier `id`.
    public func containing(_ type: ElementType, _ id: AccessibilityID? = nil) -> AppQuery {
        let idText = id.map { ", .\($0)" } ?? ""
        return AppQuery(
            xcuiQuery.containing(type.xcui, identifier: id?.rawValue),
            context: context.appending(".containing(.\(type.rawValue)\(idText))")
        )
    }

    /// Direct children of the matched elements, of the given type.
    public func children(matching type: ElementType) -> AppQuery {
        AppQuery(
            xcuiQuery.children(matching: type.xcui),
            context: context.appending(".children(matching: .\(type.rawValue))", elementType: type)
        )
    }

    // MARK: Waiting

    /// A copy of this query whose waits use `timeout` instead of the session's default.
    public func timeout(_ timeout: Duration) -> AppQuery {
        var context = context
        context.timeout = timeout
        return AppQuery(xcuiQuery, context: context)
    }

    /// Waits until `condition` holds. On timeout, records an issue at the caller
    /// and throws, like `#require`.
    public func wait(
        until condition: QueryCondition,
        timeout: Duration? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let timeout = timeout ?? context.resolvedTimeout
        Transcript.current?.record("wait until \(context.path) \(condition)")
        let conditionMet = try await poll(for: timeout) { condition.isSatisfied(self) }
        let message = conditionMet ? "" : "\(context.path) did not \(condition) within \(timeout). It matches \(xcuiQuery.count)."
        if !conditionMet {
            Transcript.current?.recordFailure(message)
        }
        try #require(conditionMet, Comment(rawValue: message), sourceLocation: sourceLocation)
    }
}
#endif
