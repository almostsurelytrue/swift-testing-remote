import UITesting

// Screen objects for the Tasks demo (the demo app launched with `-TasksDemo`):
// where each screen's elements are, and the steps that take more than one
// action ("add a task", "swipe to flag it"). Tests don't call these directly.
// They go through the robots in `TasksRobots.swift`. Every step waits for what
// it needs and takes the caller's source location, so a failure points at the
// test's line, not at this file.

extension AccessibilityID {

    // Task list
    static let taskList: Self = "taskList"
    static let addTaskButton: Self = "addTaskButton"
    static let filterPicker: Self = "filterPicker"
    static let loadingIndicator: Self = "loadingIndicator"
    static let loadError: Self = "loadError"
    static let retryButton: Self = "retryButton"
    static let emptyState: Self = "emptyState"
    static let noMatches: Self = "noMatches"
    static let backButton: Self = "BackButton"
    static let popoverDismissRegion: Self = "PopoverDismissRegion"
    // Composer
    static let titleField: Self = "titleField"
    static let notesField: Self = "notesField"
    static let priorityPicker: Self = "priorityPicker"
    static let flagToggle: Self = "flagToggle"
    static let estimateStepper: Self = "estimateStepper"
    static let saveButton: Self = "saveButton"
    static let cancelButton: Self = "cancelButton"
    static let composerError: Self = "composerError"
    // Detail
    static let detailTitleField: Self = "detailTitleField"
    static let detailPriorityPicker: Self = "detailPriorityPicker"
    static let detailFlagToggle: Self = "detailFlagToggle"
    static let detailEstimateStepper: Self = "detailEstimateStepper"
    static let progressSlider: Self = "progressSlider"
    static let progressLabel: Self = "progressLabel"
    static let deleteTaskButton: Self = "deleteTaskButton"
    // Stats
    static let activeCount: Self = "activeCount"
    static let doneCount: Self = "doneCount"
    static let flaggedCount: Self = "flaggedCount"
    static let remainingEstimate: Self = "remainingEstimate"
    static let goalProgress: Self = "goalProgress"
    static let goalReached: Self = "goalReached"
    // Settings
    static let showCompletedToggle: Self = "showCompletedToggle"
    static let dailyGoalStepper: Self = "dailyGoalStepper"
    static let resetAllButton: Self = "resetAllButton"

    /// A task's row, which opens its detail.
    static func task(_ title: String) -> Self {
        Self("task:\(title)")
    }

    /// The button that completes or reopens a task.
    static func done(_ title: String) -> Self {
        Self("done:\(title)")
    }
}

extension Trait where Self == LaunchedAppTrait {

    /// The Tasks demo, starting from an empty store, with a short pretend
    /// server delay.
    static var tasksDemo: Self {
        .launchesApp(arguments: ["-TasksDemo"], environment: ["TASKS_RESET": "1", "TASKS_LOAD_DELAY_MS": "500"])
    }

    /// Five tasks: Buy milk (high), Call mom (medium, flagged), Book flights
    /// (low), and, done, Write report (high, 3 pomodoros) and Water plants (low).
    static var sampleTasks: Self {
        .launchesApp(environment: ["TASKS_SEED": "sample"])
    }
}

@MainActor
struct TasksApp {

    enum Tab: String {

        case tasks = "Tasks"
        case stats = "Stats"
        case settings = "Settings"
    }

    let app: LaunchedApp

    var list: TaskList {
        TaskList(app: app)
    }

    var composer: Composer {
        Composer(app: app)
    }

    var detail: TaskDetail {
        TaskDetail(app: app)
    }

    var stats: Stats {
        Stats(app: app)
    }

    var settings: Settings {
        Settings(app: app)
    }

    init(_ app: LaunchedApp = .current) {
        self.app = app
    }

    func show(_ tab: Tab, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await app.tabBars.buttons[tab.rawValue].tap(sourceLocation: sourceLocation)
    }

    /// Waits for the pretend server to answer: until the list, the empty
    /// state, or an error shows.
    func waitUntilLoaded(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntil("the tasks to load", timeout: .seconds(10), sourceLocation: sourceLocation) {
            !app[.loadingIndicator].exists && (app[.taskList].exists || app[.emptyState].exists || app[.loadError].exists)
        }
    }
}

// MARK: List

@MainActor
struct TaskList {

    enum Section {

        case all
        case active
        case done
    }

    let app: LaunchedApp

    func row(_ title: String) -> AppElement {
        app.buttons[.task(title)]
    }

    /// The titles of the rows on screen, top to bottom, from one snapshot.
    /// Active rows' buttons say "Complete …". Done rows' say "Reopen …".
    func titles(_ section: Section = .all) -> [String] {
        (app.element.snapshot()?.allElements ?? [])
            .filter { $0.elementType == .button && $0.identifier.hasPrefix("done:") }
            .filter { button in
                switch section {
                case .all: true
                case .active: button.label.hasPrefix("Complete ")
                case .done: button.label.hasPrefix("Reopen ")
                }
            }
            .map { String($0.identifier.dropFirst("done:".count)) }
    }

    /// Waits until the rows on screen are exactly `expected`, in order.
    func waitForTitles(_ expected: [String], in section: Section = .all, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await waitUntil(
            "the \(section) rows to be \(expected)",
            observed: { "They're \(titles(section))." },
            sourceLocation: sourceLocation
        ) { titles(section) == expected }
    }

    /// Adds a task through the composer and waits for its row.
    func add(
        _ title: String,
        notes: String? = nil,
        priority: String? = nil,
        flagged: Bool? = nil,
        estimate: Int? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        try await app.buttons[.addTaskButton].tap(sourceLocation: sourceLocation)
        let composer = Composer(app: app)
        try await composer.fill(
            title: title,
            notes: notes,
            priority: priority,
            flagged: flagged,
            estimate: estimate,
            sourceLocation: sourceLocation
        )
        try await composer.save(sourceLocation: sourceLocation)
        try await row(title).wait(until: .exists, sourceLocation: sourceLocation)
    }

    /// Opens a task's detail.
    func open(_ title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await row(title).tap(sourceLocation: sourceLocation)
        try await app.textFields[.detailTitleField].wait(until: .exists, sourceLocation: sourceLocation)
    }

    func complete(_ title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await app.buttons[.done(title)].tap(sourceLocation: sourceLocation)
        try await app.buttons[.done(title)].wait(until: .label("Reopen \(title)"), sourceLocation: sourceLocation)
    }

    func reopen(_ title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await app.buttons[.done(title)].tap(sourceLocation: sourceLocation)
        try await app.buttons[.done(title)].wait(until: .label("Complete \(title)"), sourceLocation: sourceLocation)
    }

    /// Swipes a row left and taps one of the actions it reveals ("Flag", "Unflag", "Delete").
    func swipe(_ title: String, andTap action: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await row(title).swipe(.left, sourceLocation: sourceLocation)
        try await app.buttons[action].tap(sourceLocation: sourceLocation)
    }

    /// Long-presses a row and picks from its context menu ("Duplicate", "Delete").
    func contextMenu(_ title: String, choose action: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await row(title).press(for: .seconds(1), sourceLocation: sourceLocation)
        try await app.buttons[action].tap(sourceLocation: sourceLocation)
        try await app.buttons[action].wait(until: .doesNotExist, sourceLocation: sourceLocation)
    }

    func filter(_ name: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await app.segmentedControls[.filterPicker].buttons[name].tap(sourceLocation: sourceLocation)
        try await app.segmentedControls[.filterPicker].buttons[name].wait(until: .isSelected, sourceLocation: sourceLocation)
    }

    func search(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await app.searchFields["Search tasks"].replaceText(text, sourceLocation: sourceLocation)
    }

    /// Ends searching: clears the query and puts the keyboard away (which
    /// otherwise hides the tab bar). The search bar's button for it is "Close"
    /// on iOS 26 and later, "Cancel" before.
    func endSearch(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await app.navigationBars
            .buttons
            .matching(NSPredicate(format: "label IN {'Close', 'Cancel'}"))
            .first
            .tap(sourceLocation: sourceLocation)
        try await app.keyboards.wait(until: .isEmpty, sourceLocation: sourceLocation)
    }
}

// MARK: Composer

@MainActor
struct Composer {

    let app: LaunchedApp

    var titleField: AppElement {
        app.textFields[.titleField]
    }

    var saveButton: AppElement {
        app.buttons[.saveButton]
    }

    var error: AppElement {
        app.staticTexts[.composerError]
    }

    func open(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await app.buttons[.addTaskButton].tap(sourceLocation: sourceLocation)
        try await titleField.wait(until: .exists, sourceLocation: sourceLocation)
    }

    /// Sets the fields that aren't `nil`. The title replaces what's there.
    func fill(
        title: String? = nil,
        notes: String? = nil,
        priority: String? = nil,
        flagged: Bool? = nil,
        estimate: Int? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        if let title {
            try await titleField.replaceText(title, sourceLocation: sourceLocation)
        }
        if let notes {
            try await app.textFields[.notesField].typeText(notes, sourceLocation: sourceLocation)
        }
        if let priority {
            try await app.segmentedControls[.priorityPicker].buttons[priority].tap(sourceLocation: sourceLocation)
        }
        if let flagged {
            try await app.switches[.flagToggle].setOn(flagged, sourceLocation: sourceLocation)
        }
        if let estimate {
            try await app.steppers[.estimateStepper].step(by: estimate, sourceLocation: sourceLocation)
        }
    }

    /// Taps Save and waits for the sheet to close.
    func save(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await saveButton.tap(sourceLocation: sourceLocation)
        try await titleField.wait(until: .doesNotExist, sourceLocation: sourceLocation)
    }

    /// Taps Cancel. With unsaved changes the composer asks first: `discard`
    /// picks Discard, otherwise the question is dismissed and editing goes on.
    func cancel(discard: Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await app.buttons[.cancelButton].tap(sourceLocation: sourceLocation)
        let question = app.sheets["Discard this task?"]
        try await question.wait(until: .exists, sourceLocation: sourceLocation)
        if discard {
            try await question.buttons["Discard"].tap(sourceLocation: sourceLocation)
            try await titleField.wait(until: .doesNotExist, sourceLocation: sourceLocation)
        } else {
            // A confirmation dialog shows as a popover, without its Cancel button:
            // tapping outside it is the cancel. (The middle of the screen: the
            // keyboard covers the bottom, and it's in a window above the app's.)
            try await app.otherElements[.popoverDismissRegion].tap(sourceLocation: sourceLocation)
            try await question.wait(until: .doesNotExist, sourceLocation: sourceLocation)
        }
    }
}

// MARK: Detail

@MainActor
struct TaskDetail {

    let app: LaunchedApp

    var titleField: AppElement {
        app.textFields[.detailTitleField]
    }

    var progressLabel: AppElement {
        app.staticTexts[.progressLabel]
    }

    /// Renames the task and ends editing, so the keyboard goes away.
    func rename(to title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await titleField.replaceText(title, sourceLocation: sourceLocation)
        try await titleField.typeKey(.return, sourceLocation: sourceLocation)
        try await app.keyboards.wait(until: .isEmpty, sourceLocation: sourceLocation)
    }

    func setPriority(_ priority: String, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await app.segmentedControls[.detailPriorityPicker].buttons[priority].tap(sourceLocation: sourceLocation)
    }

    func setFlagged(_ isFlagged: Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await app.switches[.detailFlagToggle].setOn(isFlagged, sourceLocation: sourceLocation)
    }

    func changeEstimate(by count: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await app.steppers[.detailEstimateStepper].step(by: count, sourceLocation: sourceLocation)
    }

    /// Drags the progress slider, which snaps to quarters.
    func setProgress(_ fraction: CGFloat, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await app.sliders[.progressSlider].adjust(toNormalizedPosition: fraction, sourceLocation: sourceLocation)
    }

    /// Deletes the task, confirming when asked, and waits to be back on the list.
    func delete(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await app.buttons[.deleteTaskButton].tap(sourceLocation: sourceLocation)
        try await app.sheets.buttons["Delete"].tap(sourceLocation: sourceLocation)
        try await titleField.wait(until: .doesNotExist, sourceLocation: sourceLocation)
    }

    func goBack(sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await app.navigationBars.buttons[.backButton].tap(sourceLocation: sourceLocation)
        try await titleField.wait(until: .doesNotExist, sourceLocation: sourceLocation)
    }
}

// MARK: Stats and Settings

@MainActor
struct Stats {

    let app: LaunchedApp

    var active: AppElement {
        app.staticTexts[.activeCount]
    }

    var done: AppElement {
        app.staticTexts[.doneCount]
    }

    var flagged: AppElement {
        app.staticTexts[.flaggedCount]
    }

    var remainingEstimate: AppElement {
        app.staticTexts[.remainingEstimate]
    }

    var goalProgress: AppElement {
        app.staticTexts[.goalProgress]
    }

    var goalReached: AppElement {
        app[.goalReached]
    }
}

@MainActor
struct Settings {

    let app: LaunchedApp

    var resetButton: AppElement {
        app.buttons[.resetAllButton]
    }

    var dailyGoal: AppElement {
        app.steppers[.dailyGoalStepper]
    }

    /// The question Reset All Tasks asks.
    var resetAlert: AppElement {
        app.alerts["Reset all tasks?"]
    }

    func setShowsCompleted(_ shows: Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await app.switches[.showCompletedToggle].setOn(shows, sourceLocation: sourceLocation)
    }

    func changeDailyGoal(by count: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        try await dailyGoal.step(by: count, sourceLocation: sourceLocation)
    }
}
