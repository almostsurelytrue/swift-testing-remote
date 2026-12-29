#if canImport(UIKit)
import XCUIAutomation

/// Something to wait for on an ``AppElement``.
///
///     try await app.staticTexts[.countLabel].wait(until: .label("Count: 1"))
///
/// Conditions other than ``exists``, ``doesNotExist``, and ``isHittable`` read
/// the element's attributes from a snapshot, so evaluating them against a
/// missing element is simply `false` instead of an XCUI failure.
@MainActor
public struct ElementCondition: CustomStringConvertible {

    public static var exists: Self {
        Self(description: "exist") { $0.exists }
    }

    public static var doesNotExist: Self {
        Self(description: "stop existing") { !$0.exists }
    }

    public static var isHittable: Self {
        Self(description: "become hittable") { $0.exists && $0.isHittable }
    }

    public static var isEnabled: Self {
        snapshot("become enabled") { $0.isEnabled }
    }

    public static var isDisabled: Self {
        snapshot("become disabled") { !$0.isEnabled }
    }

    public static var isSelected: Self {
        snapshot("become selected") { $0.isSelected }
    }

    public static var isNotSelected: Self {
        snapshot("become deselected") { !$0.isSelected }
    }

    /// Keyboard focus as XCUI reports it. iOS doesn't report it for text input.
    /// It's meaningful on macOS and tvOS.
    public static var hasFocus: Self {
        snapshot("gain keyboard focus") { $0.hasFocus }
    }

    public let description: String
    let isSatisfied: @MainActor (XCUIElement) -> Bool

    /// A condition on the element's snapshot, which is `nil` while the element
    /// doesn't exist.
    ///
    ///     .init("have a long label") { ($0?.label.count ?? 0) > 20 }
    public init(_ description: String, _ isSatisfied: @escaping @MainActor (ElementSnapshot?) -> Bool) {
        self.init(description: description) { element in
            isSatisfied((try? element.snapshot()).map(ElementSnapshot.init))
        }
    }

    init(description: String, evaluating isSatisfied: @escaping @MainActor (XCUIElement) -> Bool) {
        self.description = description
        self.isSatisfied = isSatisfied
    }

    /// A condition on the element's attributes. `false` while the element doesn't exist.
    public static func snapshot(_ description: String, _ isSatisfied: @escaping @MainActor (ElementSnapshot) -> Bool) -> Self {
        Self(description) { $0.map(isSatisfied) ?? false }
    }

    public static func label(_ expected: String) -> Self {
        snapshot("have label \"\(expected)\"") { $0.label == expected }
    }

    public static func label(containing substring: String) -> Self {
        snapshot("have a label containing \"\(substring)\"") { $0.label.contains(substring) }
    }

    public static func value(_ expected: String) -> Self {
        snapshot("have value \"\(expected)\"") { $0.value == expected }
    }

    public static func attribute<Value: Equatable>(_ keyPath: KeyPath<ElementSnapshot, Value>, equals expected: Value) -> Self {
        snapshot("have \(keyPath) == \(expected)") { $0[keyPath: keyPath] == expected }
    }
}

/// Something to wait for on an ``AppQuery``.
///
///     try await app.cells.wait(until: .count(3))
@MainActor
public struct QueryCondition: CustomStringConvertible {

    public static var isEmpty: Self {
        Self("match no elements") { $0.count == 0 }
    }

    public static var isNotEmpty: Self {
        count(atLeast: 1)
    }

    public let description: String
    let isSatisfied: @MainActor (AppQuery) -> Bool

    /// A condition on the query, evaluated afresh on each poll.
    ///
    ///     .init("include a selected cell") { $0.matching(label: "Inbox").count == 1 }
    public init(_ description: String, _ isSatisfied: @escaping @MainActor (AppQuery) -> Bool) {
        self.description = description
        self.isSatisfied = isSatisfied
    }

    public static func count(_ expected: Int) -> Self {
        Self("match exactly \(expected) element(s)") { $0.count == expected }
    }

    public static func count(atLeast minimum: Int) -> Self {
        Self("match at least \(minimum) element(s)") { $0.count >= minimum }
    }
}
#endif
