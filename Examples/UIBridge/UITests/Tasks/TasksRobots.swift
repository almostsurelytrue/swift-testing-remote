import UITesting

// Robots for the Tasks demo, which every Tasks test is written with. Each step
// returns the robot for the screen it ends on, so a flow is one expression
// under a single `try await`, and the types follow the app's navigation: the
// list's `open(_:)` returns the detail's robot, whose `goBack()` returns the
// list's.
//
//     try await TaskListRobot.loaded()
//         .add("Buy milk", priority: "High")
//         .showStats()
//         .expectActive(1)
//
// Every step still takes `#_sourceLocation`, and in a chain that's the step's
// own line, so a failure points at it. Checks (`expect…`) wait for the screen
// to get there, like `wait(until:)`, and end the chain if it doesn't.
// `attachScreenshot(named:)` attaches what the app looks like at that point.
//
// Steps that take more than one action are built on the screen objects in
// `TasksScreens.swift`.

/// A robot for one screen of the Tasks demo.
@MainActor
protocol Robot {

    var tasks: TasksApp { get }
}

extension Robot {

    /// Attaches a screenshot of the app, as it is at this step, to the test.
    @discardableResult
    func attachScreenshot(named name: String, sourceLocation: SourceLocation = #_sourceLocation) -> Self {
        tasks.app.attachScreenshot(named: name, sourceLocation: sourceLocation)
        return self
    }

    /// Rotates the device and waits for the app's window to follow.
    @discardableResult
    func rotate(to orientation: Device.Orientation, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await Device.current.rotate(to: orientation, sourceLocation: sourceLocation)
        let isLandscape = orientation.isLandscape
        try await tasks.app.windows.first.wait(
            until: .snapshot(isLandscape ? "be landscape" : "be portrait") {
                ($0.frame.width > $0.frame.height) == isLandscape
            },
            sourceLocation: sourceLocation
        )
        return self
    }

    /// Relaunches the app, with `environment` on top of the test's, and waits
    /// for the tasks to load.
    @discardableResult
    func relaunch(
        environment: [String: String],
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> TaskListRobot {
        try await tasks.app.relaunch(environment: environment, sourceLocation: sourceLocation)
        try await tasks.waitUntilLoaded(sourceLocation: sourceLocation)
        return TaskListRobot(tasks: tasks)
    }

    @discardableResult
    func expectNoAccessibilityIssues(
        _ auditTypes: AccessibilityAuditType = .all,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Self {
        let findings = try await tasks.app.auditAccessibility(auditTypes, sourceLocation: sourceLocation)
        try #require(findings.isEmpty, sourceLocation: sourceLocation)
        return self
    }
}

/// A robot for one of the tabs, which can switch to the others.
@MainActor
protocol TabRobot: Robot {}

extension TabRobot {

    @discardableResult
    func showTasks(sourceLocation: SourceLocation = #_sourceLocation) async throws -> TaskListRobot {
        try await tasks.show(.tasks, sourceLocation: sourceLocation)
        return TaskListRobot(tasks: tasks)
    }

    @discardableResult
    func showStats(sourceLocation: SourceLocation = #_sourceLocation) async throws -> StatsRobot {
        try await tasks.show(.stats, sourceLocation: sourceLocation)
        return StatsRobot(tasks: tasks)
    }

    @discardableResult
    func showSettings(sourceLocation: SourceLocation = #_sourceLocation) async throws -> SettingsRobot {
        try await tasks.show(.settings, sourceLocation: sourceLocation)
        return SettingsRobot(tasks: tasks)
    }

    /// Opens a `tasks-demo://new?title=…` link, which shows the composer with
    /// the title filled in.
    @discardableResult
    func openNewTaskLink(title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> ComposerRobot {
        var link = URLComponents()
        link.scheme = "tasks-demo"
        link.host = "new"
        link.queryItems = [URLQueryItem(name: "title", value: title)]
        let url = try #require(link.url, sourceLocation: sourceLocation)
        tasks.app.open(url)
        try await tasks.composer.titleField.wait(until: .exists, sourceLocation: sourceLocation)
        return ComposerRobot(tasks: tasks)
    }

    @discardableResult
    func expectSelectedTab(_ tab: TasksApp.Tab, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await tasks.app.tabBars.buttons[tab.rawValue].wait(until: .isSelected, sourceLocation: sourceLocation)
        return self
    }
}

// MARK: List

@MainActor
struct TaskListRobot: TabRobot {

    let tasks: TasksApp

    private var list: TaskList {
        tasks.list
    }

    /// Starts a flow on the list, once the pretend server has answered.
    static func loaded(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        let tasks = TasksApp()
        try await tasks.waitUntilLoaded(sourceLocation: sourceLocation)
        return Self(tasks: tasks)
    }

    @discardableResult
    func add(
        _ title: String,
        notes: String? = nil,
        priority: String? = nil,
        flagged: Bool? = nil,
        estimate: Int? = nil,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Self {
        try await list.add(
            title,
            notes: notes,
            priority: priority,
            flagged: flagged,
            estimate: estimate,
            sourceLocation: sourceLocation
        )
        return self
    }

    /// Opens the composer.
    @discardableResult
    func startNewTask(sourceLocation: SourceLocation = #_sourceLocation) async throws -> ComposerRobot {
        try await tasks.composer.open(sourceLocation: sourceLocation)
        return ComposerRobot(tasks: tasks)
    }

    /// Opens a task's detail.
    @discardableResult
    func open(_ title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> TaskDetailRobot {
        try await list.open(title, sourceLocation: sourceLocation)
        return TaskDetailRobot(tasks: tasks)
    }

    @discardableResult
    func complete(_ title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await list.complete(title, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func reopen(_ title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await list.reopen(title, sourceLocation: sourceLocation)
        return self
    }

    /// Swipes a row left and taps one of the actions it reveals ("Flag", "Unflag", "Delete").
    @discardableResult
    func swipe(_ title: String, andTap action: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await list.swipe(title, andTap: action, sourceLocation: sourceLocation)
        return self
    }

    /// Long-presses a row and picks from its context menu ("Duplicate", "Delete").
    @discardableResult
    func contextMenu(_ title: String, choose action: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await list.contextMenu(title, choose: action, sourceLocation: sourceLocation)
        return self
    }

    /// Picks "All", "Active", or "Done".
    @discardableResult
    func filter(_ name: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await list.filter(name, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func search(_ text: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await list.search(text, sourceLocation: sourceLocation)
        return self
    }

    /// Clears the search and puts the keyboard away.
    @discardableResult
    func endSearch(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await list.endSearch(sourceLocation: sourceLocation)
        return self
    }

    /// Scrolls the list until a row is on screen.
    @discardableResult
    func scroll(toReveal title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await tasks.app.collectionViews[.taskList].scroll(toReveal: list.row(title), sourceLocation: sourceLocation)
        return self
    }

    /// Taps Retry after a failed load and waits for the server to answer again.
    @discardableResult
    func retry(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await tasks.app.buttons[.retryButton].tap(sourceLocation: sourceLocation)
        try await tasks.app[.loadingIndicator].wait(until: .exists, sourceLocation: sourceLocation)
        try await tasks.waitUntilLoaded(sourceLocation: sourceLocation)
        return self
    }

    /// Attaches a screenshot of just one row, once it's there.
    @discardableResult
    func attachScreenshot(
        ofRow title: String,
        named name: String,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Self {
        try await list.row(title).attachScreenshot(named: name, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func expectEmptyState(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await tasks.app[.emptyState].wait(until: .exists, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func expectNoEmptyState(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await tasks.app[.emptyState].wait(until: .doesNotExist, sourceLocation: sourceLocation)
        return self
    }

    /// Checks for the message shown when a search or filter matches nothing.
    @discardableResult
    func expectNoMatches(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await tasks.app[.noMatches].wait(until: .exists, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func expectLoadError(_ message: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await tasks.app.staticTexts[.loadError].wait(until: .label(message), sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func expectAddEnabled(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await tasks.app.buttons[.addTaskButton].wait(until: .isEnabled, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func expectAddDisabled(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await tasks.app.buttons[.addTaskButton].wait(until: .isDisabled, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func expectRow(_ title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await list.row(title).wait(until: .exists, sourceLocation: sourceLocation)
        return self
    }

    /// Checks a row's second line, such as "High · Flagged · 2 pomodoros".
    @discardableResult
    func expectRow(_ title: String, details: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await list.row(title).wait(until: .label("\(title), \(details)"), sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func expectNoRow(_ title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await list.row(title).wait(until: .doesNotExist, sourceLocation: sourceLocation)
        return self
    }

    /// Checks that a row can't be tapped where it is: it's scrolled out of view.
    @discardableResult
    func expectRowOffScreen(_ title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await waitUntil("“\(title)” to be off screen", sourceLocation: sourceLocation) {
            !list.row(title).isHittable
        }
        return self
    }

    /// Checks that the rows on screen are exactly `expected`, in order.
    @discardableResult
    func expectTitles(
        _ expected: [String],
        in section: TaskList.Section = .all,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws -> Self {
        try await list.waitForTitles(expected, in: section, sourceLocation: sourceLocation)
        return self
    }
}

// MARK: Composer

@MainActor
struct ComposerRobot: Robot {

    let tasks: TasksApp

    private var composer: Composer {
        tasks.composer
    }

    /// Replaces the title.
    @discardableResult
    func enterTitle(_ title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await composer.fill(title: title, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func setPriority(_ priority: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await composer.fill(priority: priority, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func setFlagged(_ isFlagged: Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await composer.fill(flagged: isFlagged, sourceLocation: sourceLocation)
        return self
    }

    /// Taps Save and stays on the composer, for when it refuses.
    @discardableResult
    func tapSave(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await composer.saveButton.tap(sourceLocation: sourceLocation)
        return self
    }

    /// Saves and waits for the sheet to close.
    @discardableResult
    func save(sourceLocation: SourceLocation = #_sourceLocation) async throws -> TaskListRobot {
        try await composer.save(sourceLocation: sourceLocation)
        return TaskListRobot(tasks: tasks)
    }

    /// Taps Cancel, then dismisses the question it asks, keeping the draft.
    @discardableResult
    func cancelButKeepEditing(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await composer.cancel(discard: false, sourceLocation: sourceLocation)
        return self
    }

    /// Taps Cancel and confirms discarding the draft.
    @discardableResult
    func cancelAndDiscard(sourceLocation: SourceLocation = #_sourceLocation) async throws -> TaskListRobot {
        try await composer.cancel(discard: true, sourceLocation: sourceLocation)
        return TaskListRobot(tasks: tasks)
    }

    @discardableResult
    func expectTitle(_ title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await composer.titleField.wait(until: .value(title), sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func expectSaveDisabled(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await composer.saveButton.wait(until: .isDisabled, sourceLocation: sourceLocation)
        return self
    }

    /// Checks the error message, and that it's where it can be seen: not
    /// behind the keyboard, say.
    @discardableResult
    func expectError(_ message: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await composer.error.wait(until: .label(message), sourceLocation: sourceLocation)
        try await composer.error.wait(until: .isHittable, sourceLocation: sourceLocation)
        return self
    }
}

// MARK: Detail

@MainActor
struct TaskDetailRobot: Robot {

    let tasks: TasksApp

    private var detail: TaskDetail {
        tasks.detail
    }

    @discardableResult
    func rename(to title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await detail.rename(to: title, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func setPriority(_ priority: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await detail.setPriority(priority, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func setFlagged(_ isFlagged: Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await detail.setFlagged(isFlagged, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func changeEstimate(by count: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await detail.changeEstimate(by: count, sourceLocation: sourceLocation)
        return self
    }

    /// Drags the progress slider, which snaps to quarters.
    @discardableResult
    func setProgress(_ fraction: CGFloat, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await detail.setProgress(fraction, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func goBack(sourceLocation: SourceLocation = #_sourceLocation) async throws -> TaskListRobot {
        try await detail.goBack(sourceLocation: sourceLocation)
        return TaskListRobot(tasks: tasks)
    }

    /// Deletes the task, confirming when asked, and goes back to the list.
    @discardableResult
    func delete(sourceLocation: SourceLocation = #_sourceLocation) async throws -> TaskListRobot {
        try await detail.delete(sourceLocation: sourceLocation)
        return TaskListRobot(tasks: tasks)
    }

    /// Checks the navigation bar's title.
    @discardableResult
    func expectTitle(_ title: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await tasks.app.navigationBars[title].wait(until: .exists, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func expectEstimate(_ pomodoros: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await tasks.app.steppers[.detailEstimateStepper]
            .wait(until: .label("Estimate: \(pomodoros) pomodoros"), sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func expectProgress(_ percent: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await detail.progressLabel.wait(until: .label("Progress: \(percent)%"), sourceLocation: sourceLocation)
        return self
    }
}

// MARK: Stats

@MainActor
struct StatsRobot: TabRobot {

    let tasks: TasksApp

    private var stats: Stats {
        tasks.stats
    }

    @discardableResult
    func expectActive(_ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await stats.active.wait(until: .label("Active: \(count)"), sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func expectDone(_ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await stats.done.wait(until: .label("Done: \(count)"), sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func expectFlagged(_ count: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await stats.flagged.wait(until: .label("Flagged: \(count)"), sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func expectRemainingEstimate(_ pomodoros: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await stats.remainingEstimate
            .wait(until: .label("Remaining estimate: \(pomodoros) pomodoros"), sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func expectGoalProgress(_ done: Int, of goal: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await stats.goalProgress.wait(until: .label("Daily goal: \(done) of \(goal)"), sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func expectGoalReached(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await stats.goalReached.wait(until: .exists, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func expectGoalNotReached(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await stats.goalReached.wait(until: .doesNotExist, sourceLocation: sourceLocation)
        return self
    }
}

// MARK: Settings

@MainActor
struct SettingsRobot: TabRobot {

    let tasks: TasksApp

    private var settings: Settings {
        tasks.settings
    }

    @discardableResult
    func setShowsCompleted(_ shows: Bool, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await settings.setShowsCompleted(shows, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func changeDailyGoal(by count: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await settings.changeDailyGoal(by: count, sourceLocation: sourceLocation)
        return self
    }

    /// Taps Reset All Tasks, which asks first.
    @discardableResult
    func tapResetAll(sourceLocation: SourceLocation = #_sourceLocation) async throws -> ResetAlertRobot {
        try await settings.resetButton.tap(sourceLocation: sourceLocation)
        try await settings.resetAlert.wait(until: .exists, sourceLocation: sourceLocation)
        return ResetAlertRobot(tasks: tasks)
    }

    @discardableResult
    func expectDailyGoal(_ goal: Int, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await settings.dailyGoal.wait(until: .label("Daily Goal: \(goal)"), sourceLocation: sourceLocation)
        return self
    }

    /// Checks that Reset All Tasks is disabled: there's nothing to reset.
    @discardableResult
    func expectResetAllDisabled(sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await settings.resetButton.wait(until: .isDisabled, sourceLocation: sourceLocation)
        return self
    }
}

/// The "Reset all tasks?" alert.
@MainActor
struct ResetAlertRobot: Robot {

    let tasks: TasksApp

    @discardableResult
    func expectMessage(_ message: String, sourceLocation: SourceLocation = #_sourceLocation) async throws -> Self {
        try await tasks.settings.resetAlert.staticTexts[message].wait(until: .exists, sourceLocation: sourceLocation)
        return self
    }

    @discardableResult
    func cancel(sourceLocation: SourceLocation = #_sourceLocation) async throws -> SettingsRobot {
        try await tasks.app.handleSystemAlert(tapping: "Cancel", sourceLocation: sourceLocation)
        return SettingsRobot(tasks: tasks)
    }

    /// Resets, deleting every task.
    @discardableResult
    func confirm(sourceLocation: SourceLocation = #_sourceLocation) async throws -> SettingsRobot {
        try await tasks.app.handleSystemAlert(tapping: "Reset", sourceLocation: sourceLocation)
        return SettingsRobot(tasks: tasks)
    }
}
