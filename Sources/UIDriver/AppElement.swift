import BridgeCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// A lazy reference to an element of a running app, resolved against a fresh
/// snapshot every time it's used.
///
/// Actions wait (up to the app's timeout) until the element is actionable: it
/// exists, is enabled, has stopped moving (on devices whose snapshots can
/// catch animations), is on screen, and a hit test at its center lands on it
/// rather than on something covering it. If it never is, they throw a
/// ``UIDriverError`` that says why, describes what's on screen, and carries
/// the caller's ``CallSite``. If the app's process ends, actions and waits
/// fail at once instead of waiting for something that can't happen.
public struct AppElement: Sendable, CustomStringConvertible {

    public let app: RunningApp
    public let query: ElementQuery
    let index: Int
    let path: String
    private var timeoutOverride: Duration?
    private let scope: (@Sendable (ElementSnapshot) -> (element: ElementSnapshot, ancestors: [ElementSnapshot])?)?
    /// Match only the scope's direct children, not every descendant.
    private let childrenOnly: Bool

    public var description: String {
        path
    }

    public var exists: Bool {
        get async throws { try await snapshot() != nil }
    }

    var timeout: Duration {
        timeoutOverride ?? app.timeout
    }

    private var device: any Device {
        app.device
    }

    private var pollInterval: Duration {
        device.capabilities.pollInterval
    }

    init(app: RunningApp, query: ElementQuery, index: Int = 0, path: String, scope: AppElement? = nil, childrenOnly: Bool = false) {
        self.app = app
        self.query = query
        self.index = index
        self.path = path
        self.childrenOnly = childrenOnly && scope != nil
        if let scope {
            self.scope = { root in scope.locate(in: root) }
        } else {
            self.scope = nil
        }
    }

    /// Descendants of this element, resolved within its current scope on every
    /// snapshot. The parent itself is excluded, even if its type also matches.
    public func descendants(matching type: ElementType) -> ElementCollection {
        ElementCollection(app: app, query: .type(type), path: "\(path).descendants(matching: .\(type))", scope: self)
    }

    /// Descendants of this element matching `query`, at any depth.
    public func descendants(_ query: ElementQuery) -> ElementCollection {
        ElementCollection(app: app, query: query, path: "\(path).descendants(\(query))", scope: self)
    }

    /// This element's direct children of `type`.
    public func children(matching type: ElementType) -> ElementCollection {
        ElementCollection(app: app, query: .type(type), path: "\(path).children(matching: .\(type))", scope: self, childrenOnly: true)
    }

    /// This element's direct children matching `query`.
    public func children(_ query: ElementQuery) -> ElementCollection {
        ElementCollection(app: app, query: query, path: "\(path).children(\(query))", scope: self, childrenOnly: true)
    }

    /// A copy whose actions and waits use `timeout` instead of the app's.
    public func timeout(_ timeout: Duration) -> AppElement {
        var copy = self
        copy.timeoutOverride = timeout
        return copy
    }

    // MARK: Reading

    /// The element as it is right now, or `nil` if it isn't on screen. Doesn't wait.
    public func snapshot() async throws -> ElementSnapshot? {
        try await locate(in: app.snapshot())?.element
    }

    /// Whether the element appears within `timeout`. A timeout isn't an error.
    public func waitForExistence(timeout: Duration? = nil) async -> Bool {
        await (try? Polling.until(timeout ?? self.timeout, every: pollInterval, holds: app.holds) {
            try await locate(in: observe())
        }) != nil
    }

    /// Whether the element is gone within `timeout`. A timeout isn't an error.
    /// Nor is a crash, but it doesn't count as "gone" either: `false`.
    public func waitForNonExistence(timeout: Duration? = nil) async -> Bool {
        await (try? Polling.until(timeout ?? self.timeout, every: pollInterval, holds: app.holds) { () -> Bool? in
            let root = try await observe()
            return !root.isUnanswered && locate(in: root) == nil ? true : nil
        }) != nil
    }

    /// Whether the element exists, is enabled, and a touch at its center would
    /// land on it right now. Doesn't wait.
    public var isHittable: Bool {
        get async throws {
            let root = try await app.snapshot()
            guard let (element, ancestors) = locate(in: root), element.isEnabled, element.isVisible else {
                return false
            }
            return try await obstacle(to: element, at: element.center, ancestors: ancestors, root: root) == nil
        }
    }

    /// Waits until `condition` holds and returns the element's last snapshot
    /// (`nil` for ``ElementCondition/doesNotExist``). If the app's process ends
    /// first, no condition holds: it throws ``UIDriverError/Kind/appExited``.
    @discardableResult
    public func wait(
        until condition: ElementCondition,
        timeout: Duration? = nil,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws -> ElementSnapshot? {
        let callSite = CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
        let timeout = timeout ?? self.timeout
        var lastRoot: ElementSnapshot?
        var lastElement: ElementSnapshot?
        let met = try await Polling.until(timeout, every: pollInterval, holds: app.holds) { () -> Bool? in
            let root = try await observe(callSite)
            lastRoot = root
            let located = locate(in: root)
            lastElement = located?.element
            // No answer isn't an empty screen.
            guard !root.isUnanswered else {
                return nil
            }
            var hittable = false
            if condition.requiresHitTest, let (element, ancestors) = located {
                hittable = try await obstacle(to: element, at: element.center, ancestors: ancestors, root: root) == nil
            }
            return condition.isSatisfied(by: lastElement, hittable: hittable) ? true : nil
        }
        guard met != nil else {
            let observed = lastElement.map { " Observed: \($0.summary)." }
                ?? (lastRoot?.isUnanswered == true ? "" : " The element doesn't exist.")
            throw await failure(
                .conditionTimedOut,
                "did not \(condition) within \(timeout).\(observed)",
                root: lastElement == nil ? lastRoot : nil,
                callSite: callSite
            )
        }
        return lastElement
    }

    /// Waits for the element to exist, then reads one of its attributes.
    ///
    /// It doesn't wait for the attribute to change. To check what an action
    /// did, use `wait(until:)`.
    public func read<Value>(
        _ attribute: KeyPath<ElementSnapshot, Value>,
        timeout: Duration? = nil,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws -> Value {
        let callSite = CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
        // A read reflects the app once it has settled.
        try await app.waitForIdle(timeout: timeout ?? self.timeout, callSite: callSite)
        let element = try await wait(until: .exists, timeout: timeout, fileID: fileID, filePath: filePath, line: line, column: column)
        return element![keyPath: attribute]
    }

    /// Taps the element's center.
    public func tap(fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column) async throws {
        try await act("tap", CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) { element in
            try await device.tap(at: element.center, holdFor: .milliseconds(50))
        }
    }

    public func doubleTap(fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column) async throws {
        try await act("double tap", CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) { element in
            try await device.doubleTap(at: element.center)
        }
    }

    public func press(
        for duration: Duration,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        try await act("press", CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) { element in
            try await device.tap(at: element.center, holdFor: duration)
        }
    }

    /// Swipes within the element's frame. Like a finger: swiping up scrolls content down.
    ///
    /// - Parameters:
    ///   - distance: How far the finger travels, as a fraction of the frame (centered).
    ///   - speed: How fast: `.fast` flings, `.slow` barely does.
    public func swipe(
        _ direction: SwipeDirection,
        distance: Double = 0.6,
        speed: SwipeSpeed = .default,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        try await act("swipe \(direction)", CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) { element in
            let (start, end) = Self.swipePoints(direction, in: element.frame, distance: distance)
            try await device.drag(from: start, to: end, duration: speed.duration)
        }
    }

    /// Taps at a point inside the element: (0, 0) is its top-left corner and
    /// (1, 1) its bottom-right. That point, not the center, has to be on screen
    /// and uncovered.
    public func tap(
        atNormalizedPoint point: CGPoint,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        let callSite = CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
        try Self.checkNormalized(point, "point", callSite: callSite, path: path)
        try await act("tap at (\(point.x), \(point.y))", at: point, callSite) { element in
            try await device.tap(at: Self.point(point, in: element.frame), holdFor: .milliseconds(50))
        }
    }

    /// Presses the element for `duration`, drags to `target` without lifting,
    /// holds there for `hold`, then lifts: drag and drop, or reordering.
    /// `from` and `to` are normalized points within each element (centers by default).
    public func press(
        for duration: Duration,
        thenDragTo target: AppElement,
        from start: CGPoint = CGPoint(x: 0.5, y: 0.5),
        to end: CGPoint = CGPoint(x: 0.5, y: 0.5),
        dragDuration: Duration = .milliseconds(500),
        holdFor hold: Duration = .milliseconds(100),
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        let callSite = CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
        try Self.checkNormalized(start, "from", callSite: callSite, path: path)
        try Self.checkNormalized(end, "to", callSite: callSite, path: path)
        let destination = try await target.waitUntilActionable(callSite, requireHittable: false)
        try await act("press and drag to \(target.path)", callSite) { element in
            let from = Self.point(start, in: element.frame)
            let to = Self.point(end, in: destination.frame)
            let hold = TouchGesture.drag(from: from, to: from, duration: duration)
            let move = TouchGesture.drag(from: from, to: to, duration: dragDuration, hold: hold.duration)
            // Press, travel, and hold as one touch.
            try await device.perform(TouchGesture(fingers: [hold.fingers[0] + move.fingers[0]], duration: duration + move.duration))
        }
    }

    /// Two fingers pinching: `scale` above 1 zooms in, below 1 zooms out.
    public func pinch(
        scale: CGFloat,
        duration: Duration = .milliseconds(500),
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        try await act("pinch \(scale)x", CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) { element in
            // Fingers move along the longer side, starting far enough apart to
            // register and ending inside the element.
            let frame = element.frame
            let span = max(frame.width, frame.height) / 2
            let radius = scale > 1 ? min(span * 0.9 / scale, span * 0.4) : span * 0.8
            let gesture = TouchGesture.pinch(center: element.center, radius: radius, scale: scale, duration: duration)
            try await device.perform(frame.width >= frame.height ? gesture : gesture.rotated())
        }
    }

    /// Two fingers turning by `angle` radians (positive is clockwise).
    public func rotate(
        by angle: CGFloat,
        duration: Duration = .milliseconds(500),
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        try await act("rotate \(angle)", CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) { element in
            let radius = min(element.frame.width, element.frame.height) * 0.4
            try await device.perform(.rotate(center: element.center, radius: radius, angle: angle, duration: duration))
        }
    }

    public func twoFingerTap(fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column) async throws {
        try await act("two-finger tap", CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) { element in
            try await device.perform(.twoFingerTap(center: element.center, spacing: min(element.frame.width, element.frame.height) * 0.4))
        }
    }

    // MARK: Scrolling

    /// Scrolls this element (a list, table, or scroll view) until `target` is
    /// on screen inside it, swiping at most `maxSwipes` times.
    ///
    /// With no `direction`, it scrolls toward `target` when it's already in the
    /// hierarchy, and otherwise scrolls down (swiping up) to the end, then back
    /// up. It stops early at the end of the content.
    public func scroll(
        toReveal target: AppElement,
        direction: SwipeDirection? = nil,
        maxSwipes: Int = 20,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        let callSite = CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
        _ = try await waitUntilActionable(callSite, requireHittable: false)
        try await reveal(target, in: self, direction: direction, maxSwipes: maxSwipes, callSite: callSite)
    }

    /// Scrolls the nearest scrolling container until this element is on
    /// screen. When the element isn't in the hierarchy yet (Android only
    /// reports what's on screen), the largest scrolling element on screen is
    /// scrolled.
    public func scrollIntoView(
        direction: SwipeDirection? = nil,
        maxSwipes: Int = 20,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        let callSite = CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
        let root = try await app.snapshot()
        let located = locate(in: root)
        let container = located.flatMap { $0.ancestors.last(where: \.isScrollable) }
            ?? (app.process.owns(root) ? Self.likelyScroller(in: root) : nil)
        guard let container else {
            throw await failure(.elementNotFound, "has no scrolling container on screen to scroll.", root: root, callSite: callSite)
        }
        let scroller = AppElement(
            app: app,
            query: .matching("scroll container") { $0.isSameElement(as: container) },
            path: "\(path)'s scroll container"
        )
        try await reveal(self, in: scroller, direction: direction, maxSwipes: maxSwipes, callSite: callSite)
    }

    // MARK: Controls

    /// Turns a switch, check box, or toggle on or off, tapping it only if it
    /// isn't already, then waits for its value to change. A toggle whose
    /// element spans a whole row (SwiftUI) is tapped near its trailing edge.
    public func setOn(
        _ isOn: Bool,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        let callSite = CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
        let element = try await waitUntilActionable(callSite)
        guard element.isOn != isOn else {
            return
        }
        let control = element.allElements.dropFirst().first { [.switch, .checkBox, .radioButton].contains($0.elementType) } ?? element
        let frame = control.frame
        let point = frame.width > frame.height * 3 ? CGPoint(x: frame.maxX - min(frame.height, frame.width / 4), y: frame.midY) : control.center
        try await app.input(isOn ? "turn on" : "turn off", path) { try await device.tap(at: point, holdFor: .milliseconds(50)) }
        try await wait(
            until: isOn ? .isOn : .isOff,
            timeout: max(.seconds(2), pollInterval * 5),
            fileID: fileID,
            filePath: filePath,
            line: line,
            column: column
        )
    }

    /// Taps a stepper's increment button `count` times, or its decrement button
    /// for a negative `count`. Without such buttons, it adjusts the element
    /// through accessibility.
    public func step(
        by count: Int,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        let callSite = CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
        guard count != 0 else {
            return
        }
        let name = count > 0 ? "Increment" : "Decrement"
        // SwiftUI's Stepper has no element of its own on iOS: just two buttons,
        // identified "<id>-Increment" and "<id>-Decrement".
        if let identifier = query.identifierValue, index == 0, scope == nil {
            let paired = app.buttons[id: "\(identifier)-\(name)"]
            let found = try await Polling.until(timeout, every: pollInterval, holds: app.holds) { () -> Bool? in
                let root = try await app.snapshot()
                if locate(in: root) != nil {
                    return false
                }
                return paired.locate(in: root) != nil ? true : nil
            }
            if found == true {
                for _ in 0 ..< abs(count) {
                    try await paired.wait(until: .isEnabled, fileID: fileID, filePath: filePath, line: line, column: column)
                    try await paired.tap(fileID: fileID, filePath: filePath, line: line, column: column)
                }
                return
            }
        }
        let element = try await waitUntilActionable(callSite, requireHittable: false)
        let isButton: @Sendable (ElementSnapshot) -> Bool = { element in
            element.elementType == .button
                && (element.label == name || element.label?.hasSuffix(", \(name)") == true || element.identifier?.lowercased() == name.lowercased())
        }
        if element.allElements.dropFirst().contains(where: isButton) {
            let button = descendants(.matching("label == \"\(name)\"", isButton)).first
            for _ in 0 ..< abs(count) {
                try await button.wait(until: .isEnabled, fileID: fileID, filePath: filePath, line: line, column: column)
                try await button.tap(fileID: fileID, filePath: filePath, line: line, column: column)
            }
        } else {
            try await app.input("step \(count)", path) { try await device.accessibilityAdjust(at: element.center, by: count) }
        }
    }

    /// Moves a slider to `position`, from 0 (minimum) to 1 (maximum): natively
    /// where the backend can, otherwise by dragging its thumb from where its
    /// value says it is.
    public func adjust(
        toNormalizedPosition position: Double,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        let callSite = CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
        guard (0 ... 1).contains(position) else {
            throw UIDriverError(.inputFailed, "\(path): adjust(toNormalizedPosition: \(position)) needs a position from 0 to 1", callSite: callSite)
        }
        var element = try await waitUntilActionable(callSite)
        let native = try await app.input("adjust", "\(path) to \(position)") {
            try await device.adjust(elementAt: element.center, toNormalizedPosition: position)
        }
        if native {
            return
        }
        // Drag the thumb. Correct once if the value shows it landed off target.
        for _ in 0 ..< 2 {
            let (from, to) = Self.sliderPoints(element, to: position)
            try await app.input("drag thumb", "\(path) to \(position)") {
                try await device.perform(.drag(from: from, to: to, duration: .milliseconds(400), hold: .milliseconds(100)))
            }
            try await Task.sleep(for: .milliseconds(150))
            guard let updated = try await snapshot(), let value = updated.normalizedValue else {
                return
            }
            if abs(value - position) <= 0.05 {
                return
            }
            element = updated
        }
    }

    /// Presses `key` with `modifiers` held, focusing the element first if it's
    /// a text input.
    public func typeKey(
        _ key: KeyboardKey,
        modifiers: KeyModifiers = [],
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        let callSite = CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
        let element = try await waitUntilActionable(callSite)
        if [.textField, .secureTextField, .searchField, .textView].contains(element.elementType) {
            try await focus(callSite)
        }
        try await app.input("key", "\(key)\(modifiers.isEmpty ? "" : " with \(modifiers.rawValue)")") {
            try await device.press(key, modifiers: modifiers)
        }
    }

    /// A PNG of just this element, cropped from a screenshot.
    public func screenshot(
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws -> Data {
        let element = try await wait(until: .exists, fileID: fileID, filePath: filePath, line: line, column: column)!
        let root = try await app.snapshot()
        let image = try await app.screenshot()
        return try ImageCropping.crop(image, to: element.frame, in: root.frame.size)
    }

    /// Performs the element's default accessibility action without a touch,
    /// on devices that support it.
    public func accessibilityActivate(
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        try await act("activate", CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) { element in
            try await device.accessibilityActivate(at: element.center)
        }
    }

    /// Focuses the element (tapping it if needed) and types `text`.
    public func typeText(
        _ text: String,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        try await focus(CallSite(fileID: fileID, filePath: filePath, line: line, column: column))
        try await enter(text)
    }

    /// Focuses the element with the cursor at the end and deletes its text.
    public func clearText(fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column) async throws {
        try await focus(CallSite(fileID: fileID, filePath: filePath, line: line, column: column))
        try await deleteAll()
    }

    public func replaceText(
        _ text: String,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        try await clearText(fileID: fileID, filePath: filePath, line: line, column: column)
        try await enter(text)
    }

    /// The element and its ancestors (root first), if it's on screen in `root`.
    func locate(in root: ElementSnapshot) -> (element: ElementSnapshot, ancestors: [ElementSnapshot])? {
        guard app.process.owns(root) else {
            return nil
        }
        var remaining = index
        var found: ElementSnapshot?
        // Filled in while returning from the match: a search that finds nothing
        // copies nothing.
        var above: [ElementSnapshot] = []
        let recurse = !childrenOnly
        func visit(_ element: ElementSnapshot) -> Bool {
            for child in element.children {
                if query.matches(child) {
                    if remaining == 0 {
                        found = child
                        above.append(element)
                        return true
                    }
                    remaining -= 1
                }
                if recurse, visit(child) {
                    above.append(element)
                    return true
                }
            }
            return false
        }
        var outer: [ElementSnapshot] = []
        if let scope {
            guard let parent = scope(root) else { return nil }
            outer = parent.ancestors
            _ = visit(parent.element)
        } else {
            _ = visit(root)
        }
        return found.map { ($0, outer + above.reversed()) }
    }

    // MARK: Text input

    private func enter(_ text: String) async throws {
        guard let first = text.first else {
            return
        }
        guard device.capabilities.verifiesTyping else {
            try await app.input("type", "\"\(text)\"") { try await device.typeText(text) }
            return
        }
        // Check the first character arrives before typing the rest.
        let before = try await snapshot()?.value
        try await app.input("type", "\"\(first)\"") { try await device.typeText(String(first)) }
        if try await valueChange(from: before) != nil {
            try await app.input("type", "\"\(text.dropFirst())\"") { try await device.typeText(String(text.dropFirst())) }
        } else if let keyboard = device as? any OnScreenKeyboardTyping {
            try await app.input("type on screen", "\"\(text)\"") { try await keyboard.typeOnScreen(text, in: app) }
        } else {
            throw UIDriverError(.inputFailed, "\(path) didn't receive typed text")
        }
    }

    /// Deletes backwards from the end. An empty field's value is its
    /// placeholder, so with no placeholder reported, a few extra deletes are
    /// sent rather than none.
    private func deleteAll() async throws {
        guard let element = try await snapshot(), let value = element.value, value != element.placeholder else {
            return
        }
        try? await device.press(.moveToEnd)
        try await app.input("delete", "\(value.count) characters") { try await device.deleteBackward(count: value.count) }
        if device.capabilities.verifiesTyping, try await valueChange(from: value) == nil,
           let keyboard = device as? any OnScreenKeyboardTyping
        {
            try await app.input("delete on screen", "\(value.count) characters") {
                try await keyboard.deleteOnScreen(count: value.count, in: app)
            }
        }
    }

    /// The element's new value, once it differs from `value`, or `nil` if it
    /// stays the same for a short while.
    private func valueChange(from value: String?) async throws -> String?? {
        try await Polling.until(max(.milliseconds(500), pollInterval * 2), every: .milliseconds(50), holds: app.holds) { () -> String?? in
            let current = try await snapshot()?.value
            return current != value ? .some(current) : nil
        }
    }

    // MARK: Resolution

    /// Performs `body` once the element is actionable at `point` (normalized,
    /// its center by default).
    private func act(
        _ action: String,
        at point: CGPoint = CGPoint(x: 0.5, y: 0.5),
        _ callSite: CallSite,
        _ body: (ElementSnapshot) async throws -> Void
    ) async throws {
        let element = try await waitUntilActionable(callSite, at: point)
        try await app.input(action, path) { try await body(element) }
    }

    private func focus(_ callSite: CallSite) async throws {
        let element = try await waitUntilActionable(callSite)
        guard !element.hasFocus else {
            return
        }
        // Tapping a text input near its trailing edge puts the cursor after any
        // existing text.
        let isTextInput = [.textField, .secureTextField, .searchField, .textView].contains(element.elementType)
        let point = isTextInput ? CGPoint(x: element.frame.maxX - 8, y: element.frame.midY) : element.center
        try await app.input("focus", path) { try await device.tap(at: point, holdFor: .milliseconds(50)) }
        try await wait(
            until: .hasFocus,
            timeout: max(.seconds(2), pollInterval * 3),
            fileID: callSite.fileID,
            filePath: callSite.filePath,
            line: callSite.line,
            column: callSite.column
        )
    }

    /// Why an element can't be acted on (yet).
    private enum Obstacle {

        case disabled
        case moving
        case noArea
        case offScreen
        case covered(by: ElementSnapshot)

        func description(for element: ElementSnapshot) -> String {
            switch self {
            case .disabled: "is disabled"
            case .moving: "is still moving"
            case .noArea: "has no visible area"
            case .offScreen: "is off screen (scrollIntoView() can bring it into view)"
            case let .covered(by: other): "is covered by \(other.summary)"
            }
        }
    }

    /// Waits until the element can be acted on: with `requireHittable`, until a
    /// touch at `point` (normalized) would land on it.
    func waitUntilActionable(
        _ callSite: CallSite,
        at point: CGPoint = CGPoint(x: 0.5, y: 0.5),
        requireHittable: Bool = true
    ) async throws -> ElementSnapshot {
        try await app.waitForIdle(timeout: timeout, callSite: callSite)
        var previousFrame: CGRect?
        var last: (element: ElementSnapshot, obstacle: Obstacle)?
        var lastRoot: ElementSnapshot?
        let needsStableFrames = device.capabilities.needsStableFrames
        let interval = needsStableFrames ? min(.milliseconds(50), pollInterval) : pollInterval
        let element = try await Polling.until(timeout, every: interval, holds: app.holds) { () -> ElementSnapshot? in
            let root = try await observe(callSite)
            lastRoot = root
            guard let (element, ancestors) = locate(in: root) else {
                last = nil
                previousFrame = nil
                return nil
            }
            defer { previousFrame = element.frame }
            guard element.isEnabled else {
                last = (element, .disabled)
                return nil
            }
            guard element.isVisible else {
                last = (element, .noArea)
                return nil
            }
            if needsStableFrames, !Self.isSameFrame(element.frame, previousFrame) {
                last = (element, .moving)
                return nil
            }
            if requireHittable,
               let obstacle = try await obstacle(to: element, at: Self.point(point, in: element.frame), ancestors: ancestors, root: root)
            {
                last = (element, obstacle)
                return nil
            }
            return element
        }
        guard let element else {
            if let (element, obstacle) = last {
                throw await failure(
                    .elementNotActionable,
                    "\(obstacle.description(for: element)) after \(timeout). Observed: \(element.summary)",
                    root: nil,
                    callSite: callSite
                )
            }
            throw await failure(.elementNotFound, "doesn't exist after \(timeout).", root: lastRoot, callSite: callSite)
        }
        return element
    }

    /// What keeps a touch at `point` from landing on the element (or something
    /// inside it, or one of its ancestors), if anything does.
    private func obstacle(
        to element: ElementSnapshot,
        at point: CGPoint,
        ancestors: [ElementSnapshot],
        root: ElementSnapshot
    ) async throws -> Obstacle? {
        // Some platforms list what's scrolled out of view, and touch nothing there.
        if root.isVisible, !root.frame.contains(point) {
            return .offScreen
        }
        guard let hit = try await app.element(at: point, in: root) else {
            return nil
        }
        let isRelated = element.isSameElement(as: hit)
            || element.containsDescendant { $0.isSameElement(as: hit) }
            || ancestors.contains { $0.isSameElement(as: hit) }
        return isRelated ? nil : .covered(by: hit)
    }

    /// A fresh snapshot to look for the element in. Throws if the app's process
    /// has ended: whatever a caller is waiting for won't happen anymore, and an
    /// element "gone" with the app didn't go away as the test expects.
    private func observe(_ callSite: CallSite? = nil) async throws -> ElementSnapshot {
        let root = try await app.snapshot()
        if root.isUnanswered || !app.process.owns(root), await app.processState == .notRunning {
            throw await failure(.appExited, "can't be found.", root: nil, callSite: callSite)
        }
        return root
    }

    private func reveal(
        _ target: AppElement,
        in container: AppElement,
        direction: SwipeDirection?,
        maxSwipes: Int,
        callSite: CallSite
    ) async throws {
        var swipes = 0
        var lastRoot: ElementSnapshot?
        for planned in direction.map({ [$0] }) ?? [.up, .down] {
            var previous: String?
            while true {
                let root = try await app.snapshot()
                lastRoot = root
                guard let scroller = container.locate(in: root)?.element else {
                    throw await container.failure(.elementNotFound, "doesn't exist, so it can't be scrolled.", root: root, callSite: callSite)
                }
                let found = target.locate(in: root)?.element
                if let found, Self.isRevealed(found, in: scroller.frame) {
                    app.transcript.record("revealed", "\(target.path) after \(swipes) swipe(s)")
                    return
                }
                let contents = scroller.allElements.dropFirst().map(\.summary).joined(separator: "\n")
                guard contents != previous, swipes < maxSwipes else {
                    break
                }
                previous = contents
                // Head toward a target that's in the hierarchy but off screen.
                let heading = found.map { Self.direction(toward: $0.frame, from: scroller.frame) } ?? planned
                let (start, end) = Self.swipePoints(heading, in: scroller.frame, distance: 0.5)
                try await app.input("scroll \(heading)", container.path) {
                    try await device.perform(.drag(from: start, to: end, duration: .milliseconds(350), hold: .milliseconds(120)))
                }
                swipes += 1
                try await settle()
            }
        }
        throw await target.failure(
            .elementNotFound,
            "wasn't revealed after \(swipes) swipe(s) in \(container.path).",
            root: lastRoot,
            callSite: callSite
        )
    }

    /// Waits for scrolling to come to rest: two snapshots in a row the same.
    private func settle() async throws {
        var last: String?
        _ = try await Polling.until(.milliseconds(1500), every: .milliseconds(80), holds: app.holds) { () -> Bool? in
            let contents = try await app.snapshot().treeDescription
            defer { last = contents }
            return contents == last ? true : nil
        }
    }

    /// The largest element that scrolls. Some lists (SwiftUI's on iOS) report
    /// themselves as plain groups, so without one, the largest group of three
    /// or more children is taken as the list.
    static func likelyScroller(in root: ElementSnapshot) -> ElementSnapshot? {
        let elements = root.allElements.dropFirst()
        if let scroller = elements.filter(\.isScrollable).max(by: { $0.frame.area < $1.frame.area }) {
            return scroller
        }
        return elements
            .filter { [.group, .table, .collectionView, .other].contains($0.elementType) && $0.children.count >= 3 && $0.isVisible }
            .filter { $0.frame.area < root.frame.area * 0.95 }
            .max { $0.frame.area < $1.frame.area }
    }

    /// Frames within half a point (or pixel) of each other: accessibility
    /// frames can wobble by fractions while nothing visibly moves.
    static func isSameFrame(_ frame: CGRect, _ other: CGRect?) -> Bool {
        guard let other else {
            return false
        }
        return abs(frame.minX - other.minX) < 0.5 && abs(frame.minY - other.minY) < 0.5
            && abs(frame.width - other.width) < 0.5 && abs(frame.height - other.height) < 0.5
    }

    static func isRevealed(_ element: ElementSnapshot, in container: CGRect) -> Bool {
        guard element.isVisible else {
            return false
        }
        let visible = container.intersection(element.frame)
        return container.contains(element.center) && visible.height >= element.frame.height * 0.9 && visible.width >= element.frame.width * 0.5
    }

    static func direction(toward target: CGRect, from container: CGRect) -> SwipeDirection {
        if target.midY > container.maxY || (target.maxY > container.maxY && target.midY > container.midY) {
            return .up
        }
        if target.midY < container.minY || (target.minY < container.minY && target.midY < container.midY) {
            return .down
        }
        return target.midX > container.midX ? .left : .right
    }

    static func swipePoints(_ direction: SwipeDirection, in frame: CGRect, distance: Double) -> (CGPoint, CGPoint) {
        let center = CGPoint(x: frame.midX, y: frame.midY)
        let dx = frame.width * distance / 2
        let dy = frame.height * distance / 2
        return switch direction {
        case .up: (CGPoint(x: center.x, y: center.y + dy), CGPoint(x: center.x, y: center.y - dy))
        case .down: (CGPoint(x: center.x, y: center.y - dy), CGPoint(x: center.x, y: center.y + dy))
        case .left: (CGPoint(x: center.x + dx, y: center.y), CGPoint(x: center.x - dx, y: center.y))
        case .right: (CGPoint(x: center.x - dx, y: center.y), CGPoint(x: center.x + dx, y: center.y))
        }
    }

    static func point(_ normalized: CGPoint, in frame: CGRect) -> CGPoint {
        CGPoint(x: frame.minX + frame.width * normalized.x, y: frame.minY + frame.height * normalized.y)
    }

    static func checkNormalized(_ point: CGPoint, _ name: String, callSite: CallSite, path: String) throws {
        guard point.x.isFinite, point.y.isFinite, (0 ... 1).contains(point.x), (0 ... 1).contains(point.y) else {
            throw UIDriverError(.inputFailed, "\(path): \(name) (\(point.x), \(point.y)) must be within 0...1", callSite: callSite)
        }
    }

    /// The thumb's estimated position (from the slider's value) and the target's.
    static func sliderPoints(_ slider: ElementSnapshot, to position: Double) -> (CGPoint, CGPoint) {
        let frame = slider.frame
        let horizontal = frame.width >= frame.height
        let inset = min(frame.width, frame.height) / 2
        let current = slider.normalizedValue ?? 0.5
        if horizontal {
            let length = frame.width - inset * 2
            return (
                CGPoint(x: frame.minX + inset + length * current, y: frame.midY),
                CGPoint(x: frame.minX + inset + length * position, y: frame.midY)
            )
        }
        let length = frame.height - inset * 2
        return (
            CGPoint(x: frame.midX, y: frame.maxY - inset - length * current),
            CGPoint(x: frame.midX, y: frame.maxY - inset - length * position)
        )
    }

    fileprivate func failure(_ kind: UIDriverError.Kind, _ message: String, root: ElementSnapshot?, callSite: CallSite?) async -> UIDriverError {
        var kind = kind
        var text = "\(path) \(message)"
        let state = await app.processState
        switch state {
        case .notRunning:
            kind = .appExited
            text += "\n\(app.holds.name) is no longer running. It may have crashed."
        case .suspended:
            text += "\n\(app.holds.name) is suspended."
        default:
            if let root {
                if root.isUnanswered {
                    text += "\n\(app.holds.name) didn't answer (\(state))."
                } else if !app.process.owns(root) {
                    let frontmost = root.appIdentifier ?? root.label ?? root.processIdentifier.map { "pid \($0)" } ?? "another app"
                    text += "\nThe frontmost app is \(frontmost), not \(app.holds.name)."
                } else {
                    let onScreen = root.allElements
                        .dropFirst()
                        .filter { $0.identifier != nil || $0.label != nil }
                        .prefix(20)
                        .map { "  " + $0.summary }
                    text += onScreen.isEmpty ? "\nNo labeled elements are on screen." : "\nOn screen:\n" + onScreen.joined(separator: "\n")
                }
            }
        }
        app.transcript.record("failed", "\(path) \(message)")
        return UIDriverError(kind, text, callSite: callSite)
    }
}

/// How fast a swipe moves.
public enum SwipeSpeed: Sendable, Hashable {

    case slow
    case `default`
    case fast
    case custom(Duration)

    public var duration: Duration {
        switch self {
        case .slow: .milliseconds(800)
        case .default: .milliseconds(200)
        case .fast: .milliseconds(80)
        case let .custom(duration): duration
        }
    }
}

extension CGRect {

    var area: CGFloat {
        isNull ? 0 : width * height
    }
}
