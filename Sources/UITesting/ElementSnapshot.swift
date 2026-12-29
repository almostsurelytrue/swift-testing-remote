#if canImport(UIKit)
import CoreGraphics
import XCUIAutomation

/// An element's attributes at one moment, with its descendants: what
/// ``AppElement/read(_:sourceLocation:)``, ``AppElement/snapshot()``, and
/// custom ``ElementCondition``s see.
///
///     let label = try await app.staticTexts[.countLabel].read(\.label)
public struct ElementSnapshot: Sendable, Equatable, CustomStringConvertible {

    public var elementType: ElementType
    public var identifier: String
    public var label: String
    public var title: String
    /// The value as text (a text field's contents, a switch's `"1"` or `"0"`).
    /// An empty text field reports its placeholder here.
    public var value: String?
    public var placeholderValue: String?
    /// In screen points.
    public var frame: CGRect
    public var isEnabled: Bool
    public var isSelected: Bool
    /// Keyboard focus as XCUI reports it. iOS doesn't report it for text input.
    public var hasFocus: Bool
    public var children: [ElementSnapshot]

    /// This element and everything under it, depth first.
    public var allElements: [ElementSnapshot] {
        [self] + children.flatMap(\.allElements)
    }

    /// One line: type, identifier, label, and value.
    public var description: String {
        var text = elementType.description
        if !identifier.isEmpty {
            text += " id=\"\(identifier)\""
        }
        if !label.isEmpty {
            text += " label=\"\(label)\""
        }
        if let value, !value.isEmpty {
            text += " value=\"\(value)\""
        }
        return text
    }

    public init(
        elementType: ElementType,
        identifier: String = "",
        label: String = "",
        title: String = "",
        value: String? = nil,
        placeholderValue: String? = nil,
        frame: CGRect = .zero,
        isEnabled: Bool = true,
        isSelected: Bool = false,
        hasFocus: Bool = false,
        children: [ElementSnapshot] = []
    ) {
        self.elementType = elementType
        self.identifier = identifier
        self.label = label
        self.title = title
        self.value = value
        self.placeholderValue = placeholderValue
        self.frame = frame
        self.isEnabled = isEnabled
        self.isSelected = isSelected
        self.hasFocus = hasFocus
        self.children = children
    }

    @MainActor
    init(_ snapshot: any XCUIElementSnapshot) {
        self.init(
            elementType: ElementType(snapshot.elementType),
            identifier: snapshot.identifier,
            label: snapshot.label,
            title: snapshot.title,
            value: snapshot.value.map { String(describing: $0) },
            placeholderValue: snapshot.placeholderValue,
            frame: snapshot.frame,
            isEnabled: snapshot.isEnabled,
            isSelected: snapshot.isSelected,
            hasFocus: snapshot.hasFocus,
            children: snapshot.children.map(ElementSnapshot.init)
        )
    }
}
#endif
