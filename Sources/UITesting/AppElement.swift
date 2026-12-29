#if canImport(UIKit)
import Testing
import UIKit
import XCUIAutomation

public enum SwipeDirection: Sendable {

    case up
    case down
    case left
    case right
}

/// An element in the app under test.
///
/// Actions are `async throws`. Each one first waits (up to the session timeout)
/// for the element to exist and be hittable. If it never does, the action
/// records an issue at the caller's line, listing what *is* on screen, and
/// throws, so the test stops there instead of piling up follow-on failures.
///
/// Attributes (`element.label`, `element.exists`) are read immediately, with no
/// waiting, from a snapshot: a missing element reads as empty instead of
/// failing. Use ``wait(until:timeout:sourceLocation:)`` or
/// ``read(_:sourceLocation:)`` for values that settle asynchronously.
@MainActor
public struct AppElement: ElementQueryProviding, CustomStringConvertible {

    /// The underlying element. Using its members takes `import XCUIAutomation`.
    /// Nothing in UITesting needs it.
    public let xcuiElement: XCUIElement
    let context: ElementContext

    public nonisolated var description: String {
        context.path
    }

    // MARK: Attributes

    public var exists: Bool {
        xcuiElement.exists
    }

    /// Whether a tap at the element's center would reach it.
    public var isHittable: Bool {
        xcuiElement.exists && xcuiElement.isHittable
    }

    /// `""` if the element doesn't exist.
    public var identifier: String {
        snapshot()?.identifier ?? ""
    }

    /// `""` if the element doesn't exist.
    public var label: String {
        snapshot()?.label ?? ""
    }

    /// `""` if the element doesn't exist.
    public var title: String {
        snapshot()?.title ?? ""
    }

    /// The value as text. An empty text field reports its placeholder.
    public var value: String? {
        snapshot()?.value
    }

    public var placeholderValue: String? {
        snapshot()?.placeholderValue
    }

    public var elementType: ElementType? {
        snapshot()?.elementType
    }

    /// In screen points, or `.zero` if the element doesn't exist.
    public var frame: CGRect {
        snapshot()?.frame ?? .zero
    }

    public var isEnabled: Bool {
        snapshot()?.isEnabled ?? false
    }

    public var isSelected: Bool {
        snapshot()?.isSelected ?? false
    }

    /// Keyboard focus as XCUI reports it. iOS doesn't report it for text input.
    public var hasFocus: Bool {
        snapshot()?.hasFocus ?? false
    }

    /// Same as ``value``.
    public var stringValue: String? {
        value
    }

    /// The element and its descendants as XCUI describes them.
    public var debugDescription: String {
        xcuiElement.debugDescription
    }

    init(_ element: XCUIElement, context: ElementContext) {
        self.xcuiElement = element
        self.context = context
    }

    public func _descendants(matching type: ElementType, named name: String) -> AppQuery {
        AppQuery(xcuiElement.descendants(matching: type.xcui), context: context.appending(".\(name)", elementType: type))
    }

    /// The descendant of any type whose `identifier` is `id`.
    public subscript(_ id: AccessibilityID) -> AppElement {
        AppElement(
            xcuiElement.descendants(matching: .any).matching(id.predicate).element,
            context: context.appending("[.\(id)]", elementType: nil)
        )
    }

    /// The element's attributes right now, or `nil` if it doesn't exist (or the
    /// query matches more than one element). Doesn't wait.
    public func snapshot() -> ElementSnapshot? {
        (try? xcuiElement.snapshot()).map(ElementSnapshot.init)
    }

    /// A copy of this element whose actions and waits use `timeout` instead of the
    /// session's default.
    public func timeout(_ timeout: Duration) -> AppElement {
        var context = context
        context.timeout = timeout
        return AppElement(xcuiElement, context: context)
    }

    // MARK: Waiting

    /// Waits until `condition` holds. On timeout, records an issue at the caller
    /// (including the element's last observed state) and throws, like `#require`.
    public func wait(
        until condition: ElementCondition,
        timeout: Duration? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let timeout = timeout ?? context.resolvedTimeout
        Transcript.current?.record("wait until \(context.path) \(condition)")
        let conditionMet = try await poll(for: timeout) { condition.isSatisfied(xcuiElement) }
        let message = conditionMet ? "" : "\(context.path) did not \(condition) within \(timeout). \(ElementDescription.observedState(of: xcuiElement))"
        if !conditionMet {
            Transcript.current?.recordFailure(message)
        }
        try #require(conditionMet, Comment(rawValue: message), sourceLocation: sourceLocation)
    }

    /// Whether the element exists within `timeout`. Unlike ``wait(until:timeout:sourceLocation:)``,
    /// a timeout isn't a failure.
    public func waitForExistence(timeout: Duration? = nil) async -> Bool {
        await (try? poll(for: timeout ?? context.resolvedTimeout) { xcuiElement.exists }) ?? false
    }

    /// Whether the element stops existing within `timeout`. A timeout isn't a failure.
    public func waitForNonExistence(timeout: Duration? = nil) async -> Bool {
        await (try? poll(for: timeout ?? context.resolvedTimeout) { !xcuiElement.exists }) ?? false
    }

    /// Waits for the element to exist, then reads an attribute from a snapshot.
    ///
    /// It doesn't wait for the attribute to change. To check what an action
    /// did, use `wait(until:)`.
    ///
    ///     let title = try await app.navigationBars.first.read(\.identifier)
    public func read<Value>(
        _ keyPath: KeyPath<ElementSnapshot, Value>,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Value {
        try await waitUntilReady(for: "read \(keyPath) from", hittable: false, sourceLocation: sourceLocation)
        let snapshot = snapshot()
        let elementExists = snapshot != nil
        try #require(
            elementExists,
            Comment(rawValue: "\(context.path) disappeared before \(keyPath) could be read."),
            sourceLocation: sourceLocation
        )
        return snapshot![keyPath: keyPath]
    }

    // MARK: Touch

    public func tap(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntilReady(for: "tap", sourceLocation: sourceLocation)
        xcuiElement.tap()
    }

    /// Taps a point inside the element, from `(0, 0)` (top left) to `(1, 1)`
    /// (bottom right).
    public func tap(atNormalizedPoint point: CGPoint, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntilReady(for: "tap", sourceLocation: sourceLocation)
        xcuiElement.coordinate(withNormalizedOffset: CGVector(dx: point.x, dy: point.y)).tap()
    }

    public func doubleTap(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntilReady(for: "double-tap", sourceLocation: sourceLocation)
        xcuiElement.doubleTap()
    }

    public func press(for duration: Duration, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntilReady(for: "press", sourceLocation: sourceLocation)
        xcuiElement.press(forDuration: duration.timeInterval)
    }

    /// Presses, drags to `target`, and optionally holds before lifting.
    public func press(
        for duration: Duration,
        thenDragTo target: AppElement,
        velocity: GestureVelocity = .default,
        thenHoldFor hold: Duration = .zero,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try await waitUntilReady(for: "drag", sourceLocation: sourceLocation)
        try await target.waitUntilReady(for: "drag onto", hittable: false, sourceLocation: sourceLocation)
        xcuiElement.press(
            forDuration: duration.timeInterval,
            thenDragTo: target.xcuiElement,
            withVelocity: velocity.xcui,
            thenHoldForDuration: hold.timeInterval
        )
    }

    /// Touch-drags between normalized points in two elements' bounds. Each
    /// component must be finite and between zero and one, inclusive. This is
    /// useful for resize handles and precise movement inside a larger surface.
    public func press(
        for duration: Duration,
        fromNormalizedPoint startPoint: CGPoint,
        thenDragTo target: AppElement,
        toNormalizedPoint endPoint: CGPoint,
        velocity: GestureVelocity = .default,
        thenHoldFor hold: Duration = .zero,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let validPoints = [startPoint.x, startPoint.y, endPoint.x, endPoint.y]
            .allSatisfy { $0.isFinite && (0...1).contains($0) }
        try #require(
            validPoints,
            "Drag coordinates must be finite normalized points between zero and one.",
            sourceLocation: sourceLocation
        )
        try await waitUntilReady(for: "drag", sourceLocation: sourceLocation)
        try await target.waitUntilReady(for: "drag onto", hittable: false, sourceLocation: sourceLocation)
        let start = xcuiElement.coordinate(withNormalizedOffset: CGVector(dx: startPoint.x, dy: startPoint.y))
        let end = target.xcuiElement.coordinate(withNormalizedOffset: CGVector(dx: endPoint.x, dy: endPoint.y))
        start.press(
            forDuration: duration.timeInterval,
            thenDragTo: end,
            withVelocity: velocity.xcui,
            thenHoldForDuration: hold.timeInterval
        )
    }

    public func swipe(
        _ direction: SwipeDirection,
        velocity: GestureVelocity = .default,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try await waitUntilReady(for: "swipe", sourceLocation: sourceLocation)
        performSwipe(direction, velocity: velocity)
    }

    #if os(iOS) || os(watchOS)
    public func twoFingerTap(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntilReady(for: "two-finger tap", sourceLocation: sourceLocation)
        xcuiElement.twoFingerTap()
    }

    public func tap(taps: Int, touches: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntilReady(for: "tap", sourceLocation: sourceLocation)
        xcuiElement.tap(withNumberOfTaps: taps, numberOfTouches: touches)
    }

    public func pinch(scale: CGFloat, velocity: CGFloat, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntilReady(for: "pinch", sourceLocation: sourceLocation)
        xcuiElement.pinch(withScale: scale, velocity: velocity)
    }

    public func rotate(_ rotation: CGFloat, velocity: CGFloat, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntilReady(for: "rotate", sourceLocation: sourceLocation)
        xcuiElement.rotate(rotation, withVelocity: velocity)
    }
    #endif

    /// Swipes this element (a scroll view, table, or similar) until `target` is
    /// hittable, up to `maxSwipes` times.
    public func scroll(
        toReveal target: AppElement,
        direction: SwipeDirection = .up,
        maxSwipes: Int = 10,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try await waitUntilReady(for: "scroll", hittable: false, sourceLocation: sourceLocation)
        var swipes = 0
        while !(target.xcuiElement.exists && target.xcuiElement.isHittable), swipes < maxSwipes {
            try Task.checkCancellation()
            performSwipe(direction, velocity: .default)
            swipes += 1
        }
        let targetIsHittable = target.xcuiElement.exists && target.xcuiElement.isHittable
        try #require(
            targetIsHittable,
            Comment(rawValue: "\(target.context.path) was not revealed after \(maxSwipes) swipe(s) \(direction) on \(context.path)."),
            sourceLocation: sourceLocation
        )
    }

    // MARK: Text

    /// Gives the element keyboard focus, with the cursor after any existing text,
    /// then types `text`.
    public func typeText(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await focus(detail: "\(text.count) characters", sourceLocation: sourceLocation)
        xcuiElement.typeText(text)
    }

    /// Deletes the element's current text.
    public func clearText(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await focus(detail: "to clear it", sourceLocation: sourceLocation)
        guard let snapshot = try? xcuiElement.snapshot() else { return }
        let text = snapshot.value as? String ?? ""
        // An empty text field reports its placeholder as its value.
        let length = text == snapshot.placeholderValue ? 0 : text.count
        if length > 0 {
            #if os(iOS)
            // A trailing tap can still land in the middle of horizontally
            // scrolled text. Select the complete value before deleting it.
            xcuiElement.typeKey("a", modifierFlags: .command)
            xcuiElement.typeText(KeyboardKey.delete.rawValue)
            #else
            xcuiElement.typeText(String(repeating: KeyboardKey.delete.rawValue, count: length))
            #endif
        }
    }

    /// Replaces the element's text with `text`.
    public func replaceText(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await clearText(sourceLocation: sourceLocation)
        xcuiElement.typeText(text)
    }

    /// Gives the element keyboard focus and presses `key` with `modifiers` held.
    ///
    ///     try await field.typeKey(.delete)
    ///     try await field.typeKey("a", modifiers: .command)
    public func typeKey(
        _ key: KeyboardKey,
        modifiers: KeyModifiers = [],
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try await focus(detail: "key \(key)\(modifiers.isEmpty ? "" : " with \(modifiers)")", sourceLocation: sourceLocation)
        if modifiers.isEmpty {
            // XCUI's `typeKey` sends a hardware-keyboard event, which iOS's
            // software keyboard ignores. Typed as text, the key goes through.
            xcuiElement.typeText(key.rawValue)
        } else {
            xcuiElement.typeKey(key.rawValue, modifierFlags: modifiers.xcui)
        }
    }

    // MARK: Controls

    /// Turns a switch on or off, if it isn't already, and waits for its value
    /// to change. A SwiftUI toggle's element spans its whole row, with the
    /// control nested inside. That's what gets tapped.
    public func setOn(_ isOn: Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntilReady(for: "switch", sourceLocation: sourceLocation)
        let target = isOn ? "1" : "0"
        guard value != target else { return }
        let control = xcuiElement.switches.firstMatch
        if control.exists && control.isHittable {
            control.tap()
        } else {
            xcuiElement.tap()
        }
        try await wait(until: .value(target), sourceLocation: sourceLocation)
    }

    /// Taps a stepper's increment button `count` times, or its decrement button
    /// for a negative `count`, waiting for the button to be enabled each time.
    public func step(by count: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntilReady(for: "step", hittable: false, sourceLocation: sourceLocation)
        let name = count >= 0 ? "Increment" : "Decrement"
        // UIKit labels them "Increment". SwiftUI prefixes the stepper's label.
        let button = AppElement(
            xcuiElement.buttons.matching(NSPredicate(format: "label == %@ OR label ENDSWITH %@", name, ", \(name)")).firstMatch,
            context: context.appending(".buttons[\"\(name)\"]")
        )
        for _ in 0 ..< abs(count) {
            try await button.wait(until: .isEnabled, sourceLocation: sourceLocation)
            try await button.tap(sourceLocation: sourceLocation)
        }
    }

    public func adjust(toNormalizedPosition position: CGFloat, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntilReady(for: "adjust", sourceLocation: sourceLocation)
        xcuiElement.adjust(toNormalizedSliderPosition: position)
    }

    public func adjust(toPickerWheelValue value: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntilReady(for: "adjust", sourceLocation: sourceLocation)
        xcuiElement.adjust(toPickerWheelValue: value)
    }

    // MARK: Diagnostics

    /// Waits for the element to exist, then attaches a screenshot of just this element.
    public func attachScreenshot(
        named name: String = "element",
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try await waitUntilReady(for: "screenshot", hittable: false, sourceLocation: sourceLocation)
        Attachment.record(xcuiElement.screenshot().image, named: name, sourceLocation: sourceLocation)
    }

    // MARK: Implementation

    /// Waits for the element to exist (and, for touch actions, to be hittable),
    /// within one timeout for both. On timeout, records an issue at `sourceLocation` and throws.
    func waitUntilReady(
        for action: String,
        hittable: Bool = true,
        detail: String? = nil,
        sourceLocation: SourceLocation
    ) async throws {
        let timeout = context.resolvedTimeout
        let transcript = Transcript.current
        transcript?.record("\(action) \(context.path)\(detail.map { " (\($0))" } ?? "")")
        let isReady = try await poll(for: timeout) { xcuiElement.exists && (!hittable || xcuiElement.isHittable) }
        guard !isReady else { return }
        let elementExists = xcuiElement.exists
        if !elementExists {
            transcript?.recordFailure("couldn't \(action) \(context.path): it did not appear within \(timeout)")
            let candidates = ElementDescription.candidates(in: context).map { "\n" + $0 } ?? ""
            try #require(
                elementExists,
                Comment(rawValue: "Couldn't \(action) \(context.path): it did not appear within \(timeout).\(candidates)"),
                sourceLocation: sourceLocation
            )
        }
        // It appeared at the last moment, which is all this action needs.
        guard hittable else { return }
        transcript?.recordFailure("couldn't \(action) \(context.path): it was not hittable within \(timeout)")
        try #require(
            isReady,
            Comment(
                rawValue: "Couldn't \(action) \(context.path): it exists but was not hittable within \(timeout). \(ElementDescription.observedState(of: xcuiElement))"
            ),
            sourceLocation: sourceLocation
        )
    }

    private func focus(detail: String? = nil, sourceLocation: SourceLocation) async throws {
        try await waitUntilReady(for: "type into", detail: detail, sourceLocation: sourceLocation)
        #if os(iOS)
        // iOS doesn't reliably report `hasFocus` for text input. Tap near the end
        // of the text area, excluding trailing accessory buttons: a search field's
        // dictation or clear button can occupy its outer edge. Keep the cursor
        // beyond existing text without activating those controls.
        let frame = xcuiElement.frame
        var textEnd = frame.minX + frame.width * 0.95
        for button in xcuiElement.descendants(matching: .button).allElementsBoundByIndex {
            let glyph = button.frame
            // Search accessories can expose only their glyph bounds while their
            // touch target extends farther into the field. Reserve a 44-point
            // target plus spacing before choosing the trailing text position.
            let target = glyph.insetBy(
                dx: -max(0, (44 - glyph.width) / 2),
                dy: -max(0, (44 - glyph.height) / 2)
            )
            let bounds = target.intersection(frame)
            if !bounds.isNull, glyph.minX >= frame.midX,
               bounds.minY <= frame.midY, bounds.maxY >= frame.midY {
                textEnd = min(textEnd, bounds.minX - 8)
            }
        }
        let x = frame.width > 0 ? max(0.05, min(0.95, (textEnd - frame.minX) / frame.width)) : 0.5
        xcuiElement.coordinate(withNormalizedOffset: CGVector(dx: x, dy: 0.5)).tap()
        // With a hardware keyboard none appears. XCUI's own focus check still
        // applies when typing.
        if let root = context.root {
            _ = try await poll(for: min(context.resolvedTimeout, .seconds(1))) { !(root.keyboards.count == 0) }
        }
        // Command-Down moves to the end of the document, including wrapped or
        // multiline text. The tap alone cannot guarantee an append position.
        xcuiElement.typeKey(KeyboardKey.downArrow.rawValue, modifierFlags: .command)
        #else
        if (try? xcuiElement.snapshot())?.hasFocus != true {
            xcuiElement.tap()
        }
        try await wait(until: .hasFocus, sourceLocation: sourceLocation)
        #endif
    }

    private func performSwipe(_ direction: SwipeDirection, velocity: GestureVelocity) {
        switch direction {
        case .up: xcuiElement.swipeUp(velocity: velocity.xcui)
        case .down: xcuiElement.swipeDown(velocity: velocity.xcui)
        case .left: xcuiElement.swipeLeft(velocity: velocity.xcui)
        case .right: xcuiElement.swipeRight(velocity: velocity.xcui)
        }
    }
}
#endif
