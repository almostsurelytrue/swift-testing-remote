#if canImport(UIKit)
import Testing
@testable import UITesting
import XCUIAutomation

/// UITesting's own types stand in for XCUI's, so they have to line up.
@MainActor
struct MappingTests {

    @Test
    func `element types match XCUIs`() {
        #expect(ElementType.allCases.count == 83)
        let pairs: [(ElementType, XCUIElement.ElementType)] = [
            (.any, .any),
            (.button, .button),
            (.staticText, .staticText),
            (.textField, .textField),
            (.switch, .switch),
            (.cell, .cell),
            (.keyboard, .keyboard),
            (.webView, .webView),
            (.statusItem, .statusItem),
        ]
        for (type, xcui) in pairs {
            #expect(type.xcui == xcui)
            #expect(ElementType(xcui) == type)
        }
        #expect(ElementType.staticText.description == "StaticText")
    }

    @Test
    func `keys and modifiers match XCUIs`() {
        #expect(KeyboardKey.delete.rawValue == XCUIKeyboardKey.delete.rawValue)
        #expect(KeyboardKey.function(12).rawValue == XCUIKeyboardKey.F12.rawValue)
        #expect(KeyModifiers([.command, .shift]).xcui == [.command, .shift])
        #expect(KeyModifiers.function.xcui == .function)
    }

    @Test
    func `other types match XCUIs`() {
        #expect(AccessibilityAuditType.contrast.xcui == .contrast)
        #expect(AccessibilityAuditType([.dynamicType, .trait]).xcui == [.dynamicType, .trait])
        #expect(AccessibilityAuditType.all.xcui == .all)
        #expect(GestureVelocity.fast.xcui == .fast)
        #expect(AppState(.runningBackgroundSuspended) == .runningBackgroundSuspended)
        #expect(ProtectedResource.microphone.xcui == .microphone)
        #expect(Device.Button.home.xcui == .home)
        #expect(Device.Appearance.dark.xcui == .dark)
        #expect(Device.Orientation.landscapeLeft.uiKit == .landscapeLeft)
    }
}
#endif
