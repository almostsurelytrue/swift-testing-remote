import UITesting

@MainActor
@Suite(.launchesApp(arguments: ["-TextFocusDemo"]))
struct TextFocusTests {
    @Test
    func longValuesReplaceAndAppendCompletely() async throws {
        let app = LaunchedApp.current
        let long = "Long title 0123456789 ABCDEFGHIJKLMNOPQRSTUVWXYZ 0123456789 complete tail"
        let field = app.textFields["focusText"]
        try await field.replaceText(long)
        try await app.staticTexts["fieldValue"].wait(until: .label("Value: " + long))
        try await field.tap(atNormalizedPoint: CGPoint(x: 0.1, y: 0.5))
        try await field.typeText(" appended")
        try await app.staticTexts["fieldValue"].wait(until: .label("Value: " + long + " appended"))
        try await field.replaceText("Short")
        try await app.staticTexts["fieldValue"].wait(until: .label("Value: Short"))

        let search = app.searchFields["focusSearch"]
        try await search.replaceText(long)
        try await search.typeText(" appended")
        try await app.staticTexts["queryValue"].wait(until: .label("Query: " + long + " appended"))
        try await search.replaceText("Short")
        try await app.staticTexts["queryValue"].wait(until: .label("Query: Short"))
        try await search.clearText()
        try await app.staticTexts["queryValue"].wait(until: .label("Query: "))
        #expect(app.staticTexts["accessoryTaps"].label == "Accessory taps: 0")
    }

    @Test
    func multilineReplacementAndAppend() async throws {
        let app = LaunchedApp.current
        let notes = app.textViews["focusNotes"]
        try await app.scrollViews.first.scroll(toReveal: notes, direction: .up, maxSwipes: 3)
        try await notes.typeText(" appended")
        try await notes.wait(until: .value("First line\nSecond line\nFinal line appended"))
        try await notes.replaceText("New 👨‍👩‍👧‍👦 café\nFinal line")
        try await notes.wait(until: .value("New 👨‍👩‍👧‍👦 café\nFinal line"))
        try await notes.clearText()
        try await notes.wait(until: .snapshot("empty multiline value") { ($0.value ?? "").isEmpty })
        try await app.staticTexts["notesValue"].wait(until: .label("Notes: "))
    }

    @Test
    func searchTypingAvoidsBookmarkAndClear() async throws {
        let app = LaunchedApp.current
        let search = app.searchFields["focusSearch"]
        try #require(search.buttons.count > 0)
        try await search.typeText("Ada")
        try await app.staticTexts["queryValue"].wait(until: .label("Query: Ada"))
        try await search.typeText(" Lovelace")
        try await app.staticTexts["queryValue"].wait(until: .label("Query: Ada Lovelace"))
        try await search.replaceText("Grace")
        try await app.staticTexts["queryValue"].wait(until: .label("Query: Grace"))
        try await search.typeKey(.delete)
        try await app.staticTexts["queryValue"].wait(until: .label("Query: Grac"))
        try await search.clearText()
        try await app.staticTexts["queryValue"].wait(until: .label("Query: "))
        #expect(app.staticTexts["accessoryTaps"].label == "Accessory taps: 0")
    }

    @Test
    func fieldTypingAvoidsTrailingAction() async throws {
        let app = LaunchedApp.current
        let field = app.textFields["focusText"]
        try #require(field.buttons["textAccessory"].exists)
        try await field.typeText(" value")
        try await app.staticTexts["fieldValue"].wait(until: .label("Value: Seed value"))
        try await field.replaceText("Replacement")
        try await app.staticTexts["fieldValue"].wait(until: .label("Value: Replacement"))
        try await field.clearText()
        try await app.staticTexts["fieldValue"].wait(until: .label("Value: "))
        #expect(app.staticTexts["accessoryTaps"].label == "Accessory taps: 0")
        try await field.buttons["textAccessory"].tap()
        try await app.staticTexts["accessoryTaps"].wait(until: .label("Accessory taps: 1"))
    }
}
