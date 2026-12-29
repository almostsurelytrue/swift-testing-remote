#if canImport(UIKit)
// `import UITesting` is all a UI test needs: it brings in Swift Testing,
// Foundation, and CoreGraphics (frames and points are CGRects and CGPoints).
// The public API names no XCUIAutomation type, apart from the `xcui*` escape
// hatches.
@_exported import CoreGraphics
@_exported import Foundation
@_exported import Testing
#endif
