import BridgeCore
import CoreGraphics
import UIDriver

/// Types by tapping the on-screen keyboard's keys, which are in the
/// accessibility tree. Used when hardware keys don't arrive: Xcode's Device
/// Hub takes over the keyboard of simulators in the default device set, but
/// leaves touches alone, and iOS then shows the on-screen keyboard.
extension IOSSimulatorDevice: OnScreenKeyboardTyping {

    public func typeOnScreen(_ text: String, in app: RunningApp) async throws {
        let keyboard = OnScreenKeyboard(app: app)
        try await keyboard.settle()
        var previous: Character?
        for character in text {
            // iOS turns auto-capitalization on asynchronously, at the start of a
            // field and after sentence punctuation.
            if let previous, " .!?\n".contains(previous), character.isLetter {
                try await keyboard.settle()
            }
            try await keyboard.type(character)
            previous = character
        }
    }

    public func deleteOnScreen(count: Int, in app: RunningApp) async throws {
        let keyboard = OnScreenKeyboard(app: app)
        for _ in 0 ..< count {
            try await keyboard.tap(id: "delete")
        }
    }
}

struct OnScreenKeyboard {

    struct Layout {

        var keys: [ElementSnapshot]

        func key(id: String) -> ElementSnapshot? {
            keys.first { $0.identifier == id }
        }

        func key(for character: Character) -> ElementSnapshot? {
            switch character {
            case " ": return key(id: "space")
            case "\n": return key(id: "Return")
            default:
                let label = character == "&" ? "ampersand" : String(character)
                return keys.first { key in
                    key.identifier == nil && (character.isLetter ? key.label?.lowercased() == label.lowercased() : key.label == label)
                }
            }
        }
    }

    let app: RunningApp

    /// The visible keyboard's keys, or `nil` if there's no keyboard on screen.
    func layout() async throws -> Layout? {
        let buttons = try await app.snapshot().allElements.filter { $0.elementType == .button }
        guard let space = buttons.first(where: { $0.identifier == "space" }) else {
            return nil
        }
        // Keys share the space bar's height, which leaves out the suggestion bar,
        // the emoji and dictation buttons, and the app's own buttons.
        let rows = space.frame.minY - space.frame.height * 4
        return Layout(keys: buttons.filter { $0.frame.minY >= rows && abs($0.frame.height - space.frame.height) < 2 })
    }

    /// Waits until two snapshots in a row show the same layer and letter case.
    func settle() async throws {
        var last: [String?]?
        _ = try await Polling.until(.seconds(1), every: .milliseconds(100), holds: app.holds) { () -> Bool? in
            guard let layout = try await layout() else {
                return true
            }
            let state = [layout.key(id: "shift")?.label, layout.key(id: "more")?.label, layout.key(for: "a")?.label]
            defer { last = state }
            return state == last ? true : nil
        }
    }

    func tap(id: String) async throws {
        guard let key = try await layout()?.key(id: id) else {
            throw UIDriverError(.inputFailed, "The on-screen keyboard has no \"\(id)\" key")
        }
        try await press(key)
    }

    func type(_ character: Character) async throws {
        for _ in 0 ..< 6 {
            guard let layout = try await layout() else {
                throw UIDriverError(.inputFailed, "No on-screen keyboard is visible")
            }
            if let key = layout.key(for: character) {
                // Letter keys are labeled in the case they'll type. (The shift key's
                // selected state isn't reliable.)
                if character.isLetter, key.label != String(character), let shift = layout.key(id: "shift") {
                    try await press(shift)
                    _ = try await Polling.until(.milliseconds(500), every: .milliseconds(50), holds: app.holds) { () -> Bool? in
                        try await self.layout()?.key(for: character)?.label == String(character) ? true : nil
                    }
                    continue
                }
                try await press(key)
                return
            }
            // Letters ("numbers" key) → numbers ("symbols" key) → symbols → letters.
            let more = layout.key(id: "more")
            let shift = layout.key(id: "shift")
            guard let next = more?.label == "numbers" ? more : shift?.label == "symbols" ? shift : more else {
                break
            }
            try await press(next)
        }
        throw UIDriverError(.inputFailed, "Can't find a key for \"\(character)\" on the on-screen keyboard")
    }

    private func press(_ key: ElementSnapshot) async throws {
        try await app.holds.waitWhilePaused()
        try await app.device.tap(at: key.center, holdFor: .milliseconds(30))
    }
}
