#if canImport(UIKit)
import CoreGraphics
import XCUIAutomation

/// The kind of an element, as accessibility reports it. The cases are XCUI's
/// element types, so a test can name them without importing XCTest.
///
///     try await app.descendants(matching: .switch).first.tap()
public enum ElementType: String, Sendable, Hashable, CaseIterable, CustomStringConvertible {

    // In XCUI's raw-value order (`XCUIElementTypeAny` = 0 through `StatusItem` = 82).
    case any
    case other
    case application
    case group
    case window
    case sheet
    case drawer
    case alert
    case dialog
    case button
    case radioButton
    case radioGroup
    case checkBox
    case disclosureTriangle
    case popUpButton
    case comboBox
    case menuButton
    case toolbarButton
    case popover
    case keyboard
    case key
    case navigationBar
    case tabBar
    case tabGroup
    case toolbar
    case statusBar
    case table
    case tableRow
    case tableColumn
    case outline
    case outlineRow
    case browser
    case collectionView
    case slider
    case pageIndicator
    case progressIndicator
    case activityIndicator
    case segmentedControl
    case picker
    case pickerWheel
    case `switch`
    case toggle
    case link
    case image
    case icon
    case searchField
    case scrollView
    case scrollBar
    case staticText
    case textField
    case secureTextField
    case datePicker
    case textView
    case menu
    case menuItem
    case menuBar
    case menuBarItem
    case map
    case webView
    case incrementArrow
    case decrementArrow
    case timeline
    case ratingIndicator
    case valueIndicator
    case splitGroup
    case splitter
    case relevanceIndicator
    case colorWell
    case helpTag
    case matte
    case dockItem
    case ruler
    case rulerMarker
    case grid
    case levelIndicator
    case cell
    case layoutArea
    case layoutItem
    case handle
    case stepper
    case tab
    case touchBar
    case statusItem

    /// `StaticText`, `Button`, …, as failure messages name types.
    public var description: String {
        rawValue.prefix(1).uppercased() + rawValue.dropFirst()
    }

    var xcui: XCUIElement.ElementType {
        XCUIElement.ElementType(rawValue: UInt(Self.allCases.firstIndex(of: self)!))!
    }

    init(_ type: XCUIElement.ElementType) {
        let index = Int(type.rawValue)
        self = index < Self.allCases.count ? Self.allCases[index] : .other
    }
}

/// Where the app is in its lifecycle.
public enum AppState: Sendable, Hashable, CustomStringConvertible {

    case unknown
    case notRunning
    case runningBackgroundSuspended
    case runningBackground
    case runningForeground

    public var description: String {
        switch self {
        case .unknown: "in an unknown state"
        case .notRunning: "not running"
        case .runningBackgroundSuspended: "suspended in the background"
        case .runningBackground: "running in the background"
        case .runningForeground: "running in the foreground"
        }
    }

    init(_ state: XCUIApplication.State) {
        switch state {
        case .notRunning: self = .notRunning
        case .runningBackgroundSuspended: self = .runningBackgroundSuspended
        case .runningBackground: self = .runningBackground
        case .runningForeground: self = .runningForeground
        default: self = .unknown
        }
    }
}

/// A key to press with ``AppElement/typeKey(_:modifiers:sourceLocation:)``:
/// a named key (`.delete`, `.return`, `.upArrow`, …) or a character.
///
///     try await field.typeKey("a", modifiers: .command)   // select all
public struct KeyboardKey: Hashable, Sendable, ExpressibleByExtendedGraphemeClusterLiteral, CustomStringConvertible {

    public static var delete: Self {
        Self(.delete, "delete")
    }

    public static var forwardDelete: Self {
        Self(.forwardDelete, "forwardDelete")
    }

    public static var `return`: Self {
        Self(.return, "return")
    }

    public static var enter: Self {
        Self(.enter, "enter")
    }

    public static var tab: Self {
        Self(.tab, "tab")
    }

    public static var space: Self {
        Self(.space, "space")
    }

    public static var escape: Self {
        Self(.escape, "escape")
    }

    public static var upArrow: Self {
        Self(.upArrow, "upArrow")
    }

    public static var downArrow: Self {
        Self(.downArrow, "downArrow")
    }

    public static var leftArrow: Self {
        Self(.leftArrow, "leftArrow")
    }

    public static var rightArrow: Self {
        Self(.rightArrow, "rightArrow")
    }

    public static var home: Self {
        Self(.home, "home")
    }

    public static var end: Self {
        Self(.end, "end")
    }

    public static var pageUp: Self {
        Self(.pageUp, "pageUp")
    }

    public static var pageDown: Self {
        Self(.pageDown, "pageDown")
    }

    public static var clear: Self {
        Self(.clear, "clear")
    }

    public static var help: Self {
        Self(.help, "help")
    }

    public static var capsLock: Self {
        Self(.capsLock, "capsLock")
    }

    public static var shift: Self {
        Self(.shift, "shift")
    }

    public static var control: Self {
        Self(.control, "control")
    }

    public static var option: Self {
        Self(.option, "option")
    }

    public static var command: Self {
        Self(.command, "command")
    }

    public let description: String
    /// What XCUI types for the key: the character itself, or a private-use
    /// character for named keys.
    let rawValue: String

    public init(_ character: Character) {
        rawValue = String(character)
        description = "\"\(character)\""
    }

    public init(extendedGraphemeClusterLiteral value: Character) {
        self.init(value)
    }

    public init(unicodeScalarLiteral value: Character) {
        self.init(value)
    }

    init(_ key: XCUIKeyboardKey, _ name: String) {
        rawValue = key.rawValue
        description = name
    }

    /// F1 through F12.
    public static func function(_ number: Int) -> Self {
        let keys: [XCUIKeyboardKey] = [.F1, .F2, .F3, .F4, .F5, .F6, .F7, .F8, .F9, .F10, .F11, .F12]
        precondition((1 ... keys.count).contains(number), "KeyboardKey.function(_:) takes 1 through \(keys.count)")
        return Self(keys[number - 1], "F\(number)")
    }
}

/// Modifier keys held while pressing a ``KeyboardKey``.
public struct KeyModifiers: OptionSet, Hashable, Sendable {

    // XCUI's `KeyModifierFlags` bits.
    public static let capsLock = Self(rawValue: 1 << 0)
    public static let shift = Self(rawValue: 1 << 1)
    public static let control = Self(rawValue: 1 << 2)
    public static let option = Self(rawValue: 1 << 3)
    public static let command = Self(rawValue: 1 << 4)
    public static let function = Self(rawValue: 1 << 5)

    public let rawValue: UInt

    var xcui: XCUIElement.KeyModifierFlags {
        XCUIElement.KeyModifierFlags(rawValue: rawValue)
    }

    public init(rawValue: UInt) {
        self.rawValue = rawValue
    }
}

/// How fast a swipe or drag moves, in points per second.
public struct GestureVelocity: Hashable, Sendable, ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral {

    public static var `default`: Self {
        Self(pointsPerSecond: XCUIGestureVelocity.default.rawValue)
    }

    public static var slow: Self {
        Self(pointsPerSecond: XCUIGestureVelocity.slow.rawValue)
    }

    public static var fast: Self {
        Self(pointsPerSecond: XCUIGestureVelocity.fast.rawValue)
    }

    public var pointsPerSecond: CGFloat

    var xcui: XCUIGestureVelocity {
        XCUIGestureVelocity(rawValue: pointsPerSecond)
    }

    public init(pointsPerSecond: CGFloat) {
        self.pointsPerSecond = pointsPerSecond
    }

    public init(floatLiteral value: Double) {
        self.init(pointsPerSecond: CGFloat(value))
    }

    public init(integerLiteral value: Int) {
        self.init(pointsPerSecond: CGFloat(value))
    }
}

/// The checks ``LaunchedApp/auditAccessibility(_:ignoring:sourceLocation:)`` runs.
public struct AccessibilityAuditType: OptionSet, Hashable, Sendable, CustomStringConvertible {

    // XCUI's `XCUIAccessibilityAuditType` bits.
    public static let contrast = Self(rawValue: 1 << 0)
    public static let elementDetection = Self(rawValue: 1 << 1)
    public static let hitRegion = Self(rawValue: 1 << 2)
    public static let sufficientElementDescription = Self(rawValue: 1 << 3)
    public static let dynamicType = Self(rawValue: 1 << 16)
    public static let textClipped = Self(rawValue: 1 << 17)
    public static let trait = Self(rawValue: 1 << 18)
    public static let all = Self(rawValue: ~0)

    public let rawValue: UInt64

    public var description: String {
        let names: [(Self, String)] = [
            (.contrast, "contrast"),
            (.elementDetection, "element detection"),
            (.hitRegion, "hit region"),
            (.sufficientElementDescription, "element description"),
            (.dynamicType, "Dynamic Type"),
            (.textClipped, "clipped text"),
            (.trait, "trait"),
        ]
        let matched = names.filter { contains($0.0) }.map(\.1)
        return matched.isEmpty ? "type \(rawValue)" : matched.joined(separator: ", ")
    }

    var xcui: XCUIAccessibilityAuditType {
        XCUIAccessibilityAuditType(rawValue: rawValue)
    }

    public init(rawValue: UInt64) {
        self.rawValue = rawValue
    }

    init(_ type: XCUIAccessibilityAuditType) {
        self.init(rawValue: type.rawValue)
    }
}

/// Data and hardware an app asks permission to use. A launch can reset the
/// app's permission for some first, so the system asks again:
///
///     @Test(.launchesApp(resettingAuthorization: [.microphone]))
public enum ProtectedResource: Sendable, Hashable, CaseIterable {

    case contacts
    case calendar
    case reminders
    case photos
    case microphone
    case camera
    case mediaLibrary
    case homeKit
    case bluetooth
    case keyboardNetwork
    case location
    case health
    case userTracking

    var xcui: XCUIProtectedResource {
        switch self {
        case .contacts: .contacts
        case .calendar: .calendar
        case .reminders: .reminders
        case .photos: .photos
        case .microphone: .microphone
        case .camera: .camera
        case .mediaLibrary: .mediaLibrary
        case .homeKit: .homeKit
        case .bluetooth: .bluetooth
        case .keyboardNetwork: .keyboardNetwork
        case .location: .location
        case .health: .health
        case .userTracking: .userTracking
        }
    }
}
#endif
