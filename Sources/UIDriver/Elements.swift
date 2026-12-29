#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// The kind of an element, normalized across platforms. Backends map their
/// own roles onto it (`AXButton`, `android.widget.Button` → `.button`) and
/// keep the original in ``ElementSnapshot/platformRole``.
public enum ElementType: String, Sendable, Hashable, CaseIterable {

    case application
    case window
    case group
    case button
    case staticText
    case textField
    case secureTextField
    case searchField
    case textView
    case image
    case link
    case `switch`
    case checkBox
    case radioButton
    case slider
    case stepper
    case picker
    case datePicker
    case segmentedControl
    case progressIndicator
    case cell
    case table
    case collectionView
    case scrollView
    case tabBar
    case navigationBar
    case toolbar
    case menu
    case menuItem
    case alert
    case webView
    case keyboard
    case heading
    case other

    /// Types a user acts on directly.
    public var isInteractive: Bool {
        switch self {
        case .button, .textField, .secureTextField, .searchField, .textView, .link, .switch, .checkBox, .radioButton,
             .slider, .stepper, .picker, .datePicker, .segmentedControl, .menuItem: true
        default: false
        }
    }

    /// Types whose content scrolls.
    public var isScrollable: Bool {
        self == .scrollView || self == .table || self == .collectionView || self == .webView
    }
}

/// One element of the app's UI, captured at a point in time, in the same
/// shape on every platform.
///
/// - `identifier`: the test identifier (iOS `accessibilityIdentifier`,
///   Android resource ID name).
/// - `label`: what the element says. On iOS, its accessibility label. On Android,
///   its content description, or text for elements that aren't editable.
/// - `value`: an input's current value. An empty text field reports its
///   placeholder here on both iOS and Android.
/// - `frame`: in the backend's own coordinate space (points on iOS, pixels on
///   Android), the same space its input methods use.
public struct ElementSnapshot: Sendable, Hashable, CustomStringConvertible {

    public var elementType: ElementType
    public var identifier: String?
    public var label: String?
    public var value: String?
    public var title: String?
    public var placeholder: String?
    public var frame: CGRect
    public var isEnabled: Bool
    public var isSelected: Bool
    public var hasFocus: Bool
    /// On the root: the app's process, if the backend knows it.
    public var processIdentifier: Int32?
    /// On the root: the app's bundle ID or package name, if the backend knows it.
    public var appIdentifier: String?
    /// The platform's own role or class name.
    public var platformRole: String
    /// Anything else the backend reported, by its own names.
    public var platformAttributes: [String: String]
    public var children: [ElementSnapshot]

    public var center: CGPoint {
        CGPoint(x: frame.midX, y: frame.midY)
    }

    /// For switches, check boxes, and radio buttons: whether it's on (`value`
    /// "1" or "0" on every backend), or `nil` if the value says neither.
    public var isOn: Bool? {
        switch value?.lowercased() {
        case "1", "true", "on": true
        case "0", "false", "off": false
        default: nil
        }
    }

    /// For sliders and progress indicators: the value as a fraction of its
    /// range (iOS reports "50%", and Android a 0–100 or 0–1 number), or
    /// `nil` if it isn't one.
    public var normalizedValue: Double? {
        guard let value else {
            return nil
        }
        let text = value.trimmingCharacters(in: .whitespaces)
        if text.hasSuffix("%"), let percent = Double(text.dropLast()) {
            return min(max(percent / 100, 0), 1)
        }
        guard let number = Double(text) else {
            return nil
        }
        if let range = platformAttributes["range"].flatMap(Self.parseRange), range.upperBound > range.lowerBound {
            return min(max((number - range.lowerBound) / (range.upperBound - range.lowerBound), 0), 1)
        }
        return number <= 1 ? max(number, 0) : min(number / 100, 1)
    }

    /// Whether the element can scroll: a scrolling type, or marked scrollable
    /// by the backend (Android's `scrollable` attribute).
    public var isScrollable: Bool {
        elementType.isScrollable || platformAttributes["scrollable"] == "true"
    }

    /// Whether the element has a visible area at all.
    public var isVisible: Bool {
        frame.width > 0 && frame.height > 0
    }

    /// "0.0,100.0" → 0...100.
    static func parseRange(_ text: String) -> ClosedRange<Double>? {
        let parts = text.split(separator: ",").compactMap { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2, parts[0] <= parts[1] else {
            return nil
        }
        return parts[0] ... parts[1]
    }

    /// This element and everything under it, depth first.
    public var allElements: [ElementSnapshot] {
        var result: [ElementSnapshot] = []
        func visit(_ element: ElementSnapshot) {
            result.append(element)
            element.children.forEach(visit)
        }
        visit(self)
        return result
    }

    /// Whether anything under this element satisfies `predicate`. Stops at the
    /// first that does.
    public func containsDescendant(where predicate: (ElementSnapshot) -> Bool) -> Bool {
        children.contains { predicate($0) || $0.containsDescendant(where: predicate) }
    }

    /// What a request returns when the app didn't answer in time (it's stopped,
    /// hung, or gone): an application with nothing in it.
    public var isUnanswered: Bool {
        elementType == .application && children.isEmpty && frame == .zero
    }

    /// One line: type, identifier, label, value, and frame.
    public var summary: String {
        var text = "\(elementType)"
        if elementType == .other || elementType == .group {
            text += "(\(platformRole))"
        }
        if let identifier {
            text += " id=\"\(identifier)\""
        }
        if let label {
            text += " label=\"\(label)\""
        }
        if let value {
            text += " value=\"\(value)\""
        }
        if !isEnabled {
            text += " disabled"
        }
        if isSelected {
            text += " selected"
        }
        if hasFocus {
            text += " focused"
        }
        let f = frame.integral
        text += " {\(Int(f.minX)),\(Int(f.minY)) \(Int(f.width))x\(Int(f.height))}"
        return text
    }

    /// The whole tree, one indented ``summary`` per element.
    public var treeDescription: String {
        var lines: [String] = []
        func visit(_ element: ElementSnapshot, depth: Int) {
            lines.append(String(repeating: "  ", count: depth) + element.summary)
            element.children.forEach { visit($0, depth: depth + 1) }
        }
        visit(self, depth: 0)
        return lines.joined(separator: "\n")
    }

    public var description: String {
        summary
    }

    public init(
        elementType: ElementType,
        identifier: String? = nil,
        label: String? = nil,
        value: String? = nil,
        title: String? = nil,
        placeholder: String? = nil,
        frame: CGRect = .zero,
        isEnabled: Bool = true,
        isSelected: Bool = false,
        hasFocus: Bool = false,
        processIdentifier: Int32? = nil,
        appIdentifier: String? = nil,
        platformRole: String = "",
        platformAttributes: [String: String] = [:],
        children: [ElementSnapshot] = []
    ) {
        self.elementType = elementType
        self.identifier = identifier.nonEmpty
        self.label = label.nonEmpty
        self.value = value.nonEmpty
        self.title = title.nonEmpty
        self.placeholder = placeholder.nonEmpty
        self.frame = frame
        self.isEnabled = isEnabled
        self.isSelected = isSelected
        self.hasFocus = hasFocus
        self.processIdentifier = processIdentifier
        self.appIdentifier = appIdentifier
        self.platformRole = platformRole
        self.platformAttributes = platformAttributes
        self.children = children
    }

    /// The deepest element whose frame contains `point`, preferring later
    /// siblings (drawn on top). For backends without a native hit test.
    public func hitTest(_ point: CGPoint) -> ElementSnapshot? {
        guard frame.contains(point) || elementType == .application else {
            return nil
        }
        for child in children.reversed() {
            if let hit = child.hitTest(point) {
                return hit
            }
        }
        return frame.contains(point) ? self : nil
    }

    /// Whether two snapshots, taken separately, describe the same element.
    public func isSameElement(as other: ElementSnapshot) -> Bool {
        elementType == other.elementType
            && identifier == other.identifier
            && label == other.label
            && abs(frame.minX - other.frame.minX) < 0.5 && abs(frame.minY - other.frame.minY) < 0.5
            && abs(frame.width - other.frame.width) < 0.5 && abs(frame.height - other.frame.height) < 0.5
    }
}

fileprivate extension String? {

    var nonEmpty: String? {
        flatMap { $0.isEmpty ? nil : $0 }
    }
}

/// Which elements to find. Queries are evaluated against a fresh snapshot each
/// time they're used.
public struct ElementQuery: Sendable, CustomStringConvertible {

    struct Filter: Sendable {

        var description: String
        var matches: @Sendable (ElementSnapshot) -> Bool
        /// Set for identifier filters, so actions can find related elements
        /// by identifier (SwiftUI's "<id>-Increment" stepper buttons, say).
        var identifier: String?
    }

    /// The identifier this query matches, if it matches by one.
    public var identifierValue: String? {
        filters.lazy.compactMap(\.identifier).first
    }

    public static var any: Self {
        Self(filters: [])
    }

    var filters: [Filter]

    public var description: String {
        filters.isEmpty ? "any" : filters.map(\.description).joined(separator: " && ")
    }

    public static func type(_ type: ElementType) -> Self {
        .matching("type == .\(type)") { $0.elementType == type }
    }

    /// Matches the test identifier only.
    public static func identifier(_ identifier: String) -> Self {
        Self(filters: [Filter(description: "id == \"\(identifier)\"", matches: { $0.identifier == identifier }, identifier: identifier)])
    }

    public static func label(_ label: String) -> Self {
        .matching("label == \"\(label)\"") { $0.label == label }
    }

    public static func labelContaining(_ text: String) -> Self {
        .matching("label contains \"\(text)\"") { $0.label?.contains(text) == true }
    }

    public static func value(_ value: String) -> Self {
        .matching("value == \"\(value)\"") { $0.value == value }
    }

    public static func valueContaining(_ text: String) -> Self {
        .matching("value contains \"\(text)\"") { $0.value?.contains(text) == true }
    }

    public static func placeholder(_ placeholder: String) -> Self {
        .matching("placeholder == \"\(placeholder)\"") { $0.placeholder == placeholder }
    }

    public static func identifierPrefix(_ prefix: String) -> Self {
        .matching("id hasPrefix \"\(prefix)\"") { $0.identifier?.hasPrefix(prefix) == true }
    }

    public static var enabled: Self {
        .matching("enabled") { $0.isEnabled }
    }

    public static var selected: Self {
        .matching("selected") { $0.isSelected }
    }

    /// Elements that can scroll (see ``ElementSnapshot/isScrollable``).
    public static var scrollable: Self {
        .matching("scrollable") { $0.isScrollable }
    }

    /// Elements with a descendant matching `query`.
    public static func containing(_ query: ElementQuery) -> Self {
        .matching("containing(\(query))") { $0.containsDescendant(where: query.matches) }
    }

    /// Matches the identifier, label, or title.
    public static func key(_ key: String) -> Self {
        .matching("\"\(key)\"") { $0.identifier == key || $0.label == key || $0.title == key }
    }

    public static func matching(_ description: String, _ predicate: @escaping @Sendable (ElementSnapshot) -> Bool) -> Self {
        Self(filters: [Filter(description: description, matches: predicate)])
    }

    public func and(_ other: Self) -> Self {
        Self(filters: filters + other.filters)
    }

    public func matches(_ element: ElementSnapshot) -> Bool {
        filters.allSatisfy { $0.matches(element) }
    }

    /// Matching elements under `root` (not `root` itself), depth first.
    public func matches(in root: ElementSnapshot) -> [ElementSnapshot] {
        var result: [ElementSnapshot] = []
        func visit(_ element: ElementSnapshot) {
            for child in element.children {
                if matches(child) {
                    result.append(child)
                }
                visit(child)
            }
        }
        visit(root)
        return result
    }
}

/// A state of an element to wait for.
public struct ElementCondition: Sendable, CustomStringConvertible {

    public static let exists = Self("exist") { $0 != nil }
    public static let doesNotExist = Self("stop existing") { $0 == nil }
    public static let isEnabled = Self("become enabled") { $0?.isEnabled == true }
    public static let isDisabled = Self("become disabled") { $0?.isEnabled == false }
    public static let isSelected = Self("become selected") { $0?.isSelected == true }
    public static let isNotSelected = Self("become unselected") { $0?.isSelected == false }
    public static let hasFocus = Self("gain focus") { $0?.hasFocus == true }
    /// Switches, check boxes, and radio buttons (see ``ElementSnapshot/isOn``).
    public static let isOn = Self("turn on") { $0?.isOn == true }
    public static let isOff = Self("turn off") { $0?.isOn == false }
    /// Exists with a visible area.
    public static let isVisible = Self("become visible") { $0?.isVisible == true }
    /// Exists, is enabled, and a touch at its center would land on it: it's on
    /// screen, and nothing covers it.
    public static let isHittable = Self("become hittable", requiresHitTest: true) { element, hittable in
        element?.isEnabled == true && element?.isVisible == true && hittable
    }

    public let description: String
    /// Whether evaluating it needs a hit test at the element's center.
    let requiresHitTest: Bool
    private let evaluate: @Sendable (ElementSnapshot?, Bool) -> Bool

    public init(_ description: String, _ isSatisfied: @escaping @Sendable (ElementSnapshot?) -> Bool) {
        self.description = description
        self.requiresHitTest = false
        self.evaluate = { element, _ in isSatisfied(element) }
    }

    init(_ description: String, requiresHitTest: Bool, _ evaluate: @escaping @Sendable (ElementSnapshot?, Bool) -> Bool) {
        self.description = description
        self.requiresHitTest = requiresHitTest
        self.evaluate = evaluate
    }

    /// Whether the condition holds for `element` (and, for conditions that need
    /// one, the outcome of a hit test at its center).
    public func isSatisfied(by element: ElementSnapshot?, hittable: Bool = false) -> Bool {
        evaluate(element, hittable)
    }

    func isSatisfied(_ element: ElementSnapshot?) -> Bool {
        evaluate(element, false)
    }

    /// Holds when `snapshot` (an existing element) satisfies the predicate.
    public static func snapshot(_ description: String, _ predicate: @escaping @Sendable (ElementSnapshot) -> Bool) -> Self {
        Self(description) { $0.map(predicate) ?? false }
    }

    /// Holds when the element exists and its attribute equals `expected`.
    public static func attribute<Value: Equatable & Sendable>(
        _ keyPath: KeyPath<ElementSnapshot, Value> & Sendable,
        equals expected: Value
    ) -> Self {
        Self("have \(keyPath) == \(expected)") { $0.map { $0[keyPath: keyPath] == expected } ?? false }
    }

    public static func valueContaining(_ text: String) -> Self {
        Self("have a value containing \"\(text)\"") { $0?.value?.contains(text) == true }
    }

    public static prefix func ! (condition: Self) -> Self {
        Self("not \(condition.description)", requiresHitTest: condition.requiresHitTest) { !condition.evaluate($0, $1) }
    }

    public static func && (lhs: Self, rhs: Self) -> Self {
        Self("\(lhs.description) and \(rhs.description)", requiresHitTest: lhs.requiresHitTest || rhs.requiresHitTest) {
            lhs.evaluate($0, $1) && rhs.evaluate($0, $1)
        }
    }

    public static func || (lhs: Self, rhs: Self) -> Self {
        Self("\(lhs.description) or \(rhs.description)", requiresHitTest: lhs.requiresHitTest || rhs.requiresHitTest) {
            lhs.evaluate($0, $1) || rhs.evaluate($0, $1)
        }
    }

    public static func label(_ label: String) -> Self {
        Self("have label \"\(label)\"") { $0?.label == label }
    }

    public static func labelContaining(_ text: String) -> Self {
        Self("have a label containing \"\(text)\"") { $0?.label?.contains(text) == true }
    }

    public static func value(_ value: String) -> Self {
        Self("have value \"\(value)\"") { $0?.value == value }
    }
}

/// A state of a collection of elements to wait for.
public struct QueryCondition: Sendable, CustomStringConvertible {

    public static let isEmpty = Self("be empty") { $0.isEmpty }
    public static let isNotEmpty = Self("have at least one element") { !$0.isEmpty }

    public let description: String
    let isSatisfied: @Sendable ([ElementSnapshot]) -> Bool

    public init(_ description: String, _ isSatisfied: @escaping @Sendable ([ElementSnapshot]) -> Bool) {
        self.description = description
        self.isSatisfied = isSatisfied
    }

    public static func count(_ expected: Int) -> Self {
        Self("have \(expected) element\(expected == 1 ? "" : "s")") { $0.count == expected }
    }

    public static func count(atLeast minimum: Int) -> Self {
        Self("have at least \(minimum) element\(minimum == 1 ? "" : "s")") { $0.count >= minimum }
    }
}
