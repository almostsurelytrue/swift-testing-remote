import DemoApp
import Foundation
import Testing
import UIDriverTesting

extension Tag {

    /// Tests that exist to show what single-source, cross-platform tests buy.
    @Tag static var crossPlatform: Self
}

/// The demo's counter screen as a screen object, written once for both
/// platforms.
///
/// Every step takes the caller's location and hands it to UIDriver, so a
/// failure inside `screen.expectCount(3)` is reported at that line of the
/// test, not here (the same pattern as `UIBridge/UITests/Tasks/TasksScreens.swift`).
struct CounterScreen {

    let app: RunningApp

    var countLabel: AppElement { app.staticTexts[id: "countLabel"] }
    var incrementButton: AppElement { app.buttons[id: "incrementButton"] }
    var showMessageButton: AppElement { app.buttons[id: "showMessageButton"] }
    var delayedMessage: AppElement { app[id: "delayedMessage"] }
    var nameField: AppElement { app.textFields[id: "nameField"] }
    var greetingLabel: AppElement { app[id: "greetingLabel"] }

    /// The identifiers both builds of the demo show, top to bottom.
    static let identifiers = ["countLabel", "incrementButton", "showMessageButton", "nameField", "greetingLabel"]

    func increment(
        times: Int = 1,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        for _ in 0 ..< times {
            try await incrementButton.tap(fileID: fileID, filePath: filePath, line: line, column: column)
        }
    }

    func expectCount(
        _ count: Int,
        timeout: Duration? = nil,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        try await countLabel.wait(
            until: .label("Count: \(count)"),
            timeout: timeout,
            fileID: fileID,
            filePath: filePath,
            line: line,
            column: column
        )
    }

    func enterName(
        _ name: String,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        try await nameField.replaceText(name, fileID: fileID, filePath: filePath, line: line, column: column)
    }

    func expectGreeting(
        for name: String?,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        let greeting = name.map { "Hello, \($0)!" } ?? "Hello!"
        try await greetingLabel.wait(until: .label(greeting), fileID: fileID, filePath: filePath, line: line, column: column)
    }

    /// What the screen shows, without anything platform-specific: identifier,
    /// type, and text, top to bottom. Frames are left out (points on iOS,
    /// pixels on Android). A text field contributes its value. A label or
    /// button its label (Android reports no label for an editable field).
    func normalizedContents() async throws -> [String] {
        try await app.snapshot().allElements
            .filter { $0.identifier.map(Self.identifiers.contains) ?? false }
            .map { element in
                let text = element.elementType == .textField ? element.value : element.label
                return "\(element.identifier!) \(element.elementType) \"\(text ?? "")\""
            }
    }
}
