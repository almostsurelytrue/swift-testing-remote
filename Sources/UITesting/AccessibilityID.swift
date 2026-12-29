#if canImport(UIKit)
import Foundation

/// A type-safe accessibility identifier.
///
/// Declare identifiers once, next to the tests (or in a file shared with the app):
///
///     extension AccessibilityID {
///       static let incrementButton: Self = "incrementButton"
///     }
///
///     try await app.buttons[.incrementButton].tap()
///
/// Unlike `XCUIElementQuery`'s string subscript, which matches an element's
/// identifier *or* its label, title, or value, an `AccessibilityID` matches the
/// `identifier` attribute only.
public struct AccessibilityID: RawRepresentable, Hashable, Sendable, ExpressibleByStringLiteral, CustomStringConvertible {

    public var rawValue: String

    public var description: String {
        rawValue
    }

    var predicate: NSPredicate {
        NSPredicate(format: "identifier == %@", rawValue)
    }

    public init(rawValue: String) {
        self.rawValue = rawValue
    }

    public init(_ rawValue: String) {
        self.rawValue = rawValue
    }

    public init(stringLiteral value: String) {
        self.rawValue = value
    }
}
#endif
