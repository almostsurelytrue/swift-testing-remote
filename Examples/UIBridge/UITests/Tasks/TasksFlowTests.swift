import UITesting

/// End-to-end flows through the Tasks demo: a tabbed to-do app that loads
/// from a pretend server, keeps its data on disk, and has sheets, a detail
/// editor, swipe actions, context menus, search, confirmations, and a deep
/// link. Each test is one chain of robot steps and checks
/// (`TasksRobots.swift`) under a single `try await`, and a failure is reported
/// at the step's line. Some chains attach screenshots at the steps worth seeing.
///
/// Every launch starts from an empty store (`TASKS_RESET=1`). Tests that need
/// data add `.sampleTasks` or their own `TASKS_SEED`.
@MainActor
@Suite(.tasksDemo)
struct TasksFlowTests {

    @Test
    func startsEmptyThenAddsADetailedTask() async throws {
        try await TaskListRobot.loaded()
            .expectEmptyState()
            .add("Buy milk", notes: "Oat, 2 cartons", priority: "High", flagged: true, estimate: 2)
            .expectRow("Buy milk", details: "High · Flagged · 2 pomodoros")
            .expectNoEmptyState()
            .showStats()
            .expectActive(1)
            .expectFlagged(1)
            .expectRemainingEstimate(2)
    }

    @Test(.sampleTasks)
    func validatesTheComposerAndConfirmsDiscarding() async throws {
        try await TaskListRobot.loaded()
            .startNewTask()
            .expectSaveDisabled()
            .enterTitle("   ")
            .expectSaveDisabled()
            // A duplicate title is refused, and the sheet stays open.
            .enterTitle("Buy milk")
            .tapSave()
            .expectError("A task named “Buy milk” already exists.")
            .attachScreenshot(named: "duplicate-title")
            .enterTitle("Buy bread")
            .save()
            .expectRow("Buy bread")
            // Cancelling with changes asks first. Dismissing the question keeps the draft.
            .startNewTask()
            .enterTitle("Half-written")
            .cancelButKeepEditing()
            .expectTitle("Half-written")
            .cancelAndDiscard()
            .expectNoRow("Half-written")
    }

    @Test(.sampleTasks)
    func editsATaskInDetail() async throws {
        try await TaskListRobot.loaded()
            .open("Book flights")
            .rename(to: "Book flights to Lisbon")
            .expectTitle("Book flights to Lisbon")
            .setPriority("High")
            .setFlagged(true)
            .changeEstimate(by: 3)
            .expectEstimate(3)
            .setProgress(0.75)
            .expectProgress(75)
            .attachScreenshot(named: "edited-detail")
            .goBack()
            .expectRow("Book flights to Lisbon", details: "High · Flagged · 3 pomodoros · 75%")
            // High priority now, so it moves up, after the older high-priority task.
            .expectTitles(["Buy milk", "Book flights to Lisbon", "Call mom"], in: .active)
            .attachScreenshot(ofRow: "Book flights to Lisbon", named: "edited-row")
    }

    @Test(.sampleTasks)
    func completesTasksAndTracksTheDailyGoal() async throws {
        try await TaskListRobot.loaded()
            .showStats()
            .expectGoalProgress(2, of: 3)
            .expectGoalNotReached()
            .showTasks()
            .complete("Call mom")
            .expectTitles(["Buy milk", "Book flights"], in: .active)
            .expectTitles(["Write report", "Call mom", "Water plants"], in: .done)
            .showStats()
            .expectDone(3)
            .expectGoalReached()
            .attachScreenshot(named: "goal-reached")
            // A bigger goal isn't reached any more.
            .showSettings()
            .changeDailyGoal(by: 2)
            .expectDailyGoal(5)
            .showStats()
            .expectGoalProgress(3, of: 5)
            .expectGoalNotReached()
            .showTasks()
            .reopen("Call mom")
            .showStats()
            .expectDone(2)
    }

    @Test(.sampleTasks)
    func filtersSearchesAndHidesCompletedTasks() async throws {
        try await TaskListRobot.loaded()
            .filter("Active")
            .expectTitles(["Buy milk", "Call mom", "Book flights"])
            .filter("Done")
            .expectTitles(["Write report", "Water plants"])
            .filter("All")
            .expectTitles(["Buy milk", "Call mom", "Book flights", "Write report", "Water plants"])
            .search("MILK")
            .expectTitles(["Buy milk"])
            .search("zzz")
            .expectNoMatches()
            .endSearch()
            .expectTitles(["Buy milk", "Call mom", "Book flights", "Write report", "Water plants"])
            .showSettings()
            .setShowsCompleted(false)
            .showTasks()
            .expectTitles(["Buy milk", "Call mom", "Book flights"])
            .filter("Done")
            .expectNoMatches()
    }

    @Test(.sampleTasks)
    func usesSwipeActionsAndContextMenus() async throws {
        try await TaskListRobot.loaded()
            .swipe("Book flights", andTap: "Flag")
            .expectRow("Book flights", details: "Low · Flagged")
            .swipe("Call mom", andTap: "Unflag")
            .expectRow("Call mom", details: "Medium")
            .contextMenu("Buy milk", choose: "Duplicate")
            .expectTitles(["Buy milk", "Buy milk copy", "Call mom", "Book flights"], in: .active)
            .swipe("Buy milk copy", andTap: "Delete")
            .expectNoRow("Buy milk copy")
            .contextMenu("Water plants", choose: "Delete")
            .expectTitles(["Write report"], in: .done)
            .showStats()
            .expectActive(3)
            .expectDone(1)
            .expectFlagged(1)
    }

    @Test(.sampleTasks)
    func deletesFromTheDetailScreenAfterConfirming() async throws {
        try await TaskListRobot.loaded()
            .open("Write report")
            .delete()
            .expectNoRow("Write report")
            .expectTitles(["Water plants"], in: .done)
    }

    @Test
    func keepsTasksAndSettingsAcrossRelaunches() async throws {
        try await TaskListRobot.loaded()
            .add("Renew passport", priority: "Low")
            .showSettings()
            .changeDailyGoal(by: 1)
            .expectDailyGoal(4)
            // Same launch configuration, but keep what's on disk this time.
            .relaunch(environment: ["TASKS_RESET": "0"])
            .expectRow("Renew passport", details: "Low")
            .showSettings()
            .expectDailyGoal(4)
    }

    @Test(.sampleTasks, .launchesApp(environment: ["TASKS_FAIL_LOADS": "2"]))
    func retriesAfterTheServerFails() async throws {
        try await TaskListRobot.loaded()
            .expectLoadError("Couldn't reach the server.")
            // Nothing to add to until the tasks load.
            .expectAddDisabled()
            // The first retry fails too. The second gets through.
            .retry()
            .expectLoadError("Couldn't reach the server.")
            .retry()
            .expectTitles(["Buy milk", "Call mom", "Book flights", "Write report", "Water plants"])
            .expectAddEnabled()
    }

    @Test
    func opensAPrefilledComposerFromADeepLink() async throws {
        try await TaskListRobot.loaded()
            .showStats()
            .openNewTaskLink(title: "Pick up dry cleaning")
            .expectTitle("Pick up dry cleaning")
            .setPriority("Low")
            .save()
            // The link switched to the Tasks tab.
            .expectRow("Pick up dry cleaning", details: "Low")
            .expectSelectedTab(.tasks)
    }

    @Test(.sampleTasks)
    func asksBeforeResettingEverything() async throws {
        try await TaskListRobot.loaded()
            .showSettings()
            .tapResetAll()
            .expectMessage("This deletes all 5 tasks.")
            .cancel()
            .showTasks()
            .expectRow("Buy milk")
            .showSettings()
            .tapResetAll()
            .confirm()
            .expectResetAllDisabled()
            .showTasks()
            .expectEmptyState()
    }

    @Test(.launchesApp(environment: ["TASKS_SEED": "40"]))
    func scrollsALongListToFindATask() async throws {
        try await TaskListRobot.loaded()
            // Low priority, so near the bottom of 40 rows.
            .expectRowOffScreen("Task 39")
            .scroll(toReveal: "Task 39")
            .complete("Task 39")
            .showStats()
            .expectDone(1)
            .expectActive(39)
    }

    @Test
    func keepsADraftThroughRotation() async throws {
        try await TaskListRobot.loaded()
            .startNewTask()
            .enterTitle("Rotate me")
            .setPriority("High")
            .rotate(to: .landscapeLeft)
            .expectTitle("Rotate me")
            .save()
            .expectRow("Rotate me", details: "High")
        // The device goes back to portrait when the test ends.
    }

    /// New tasks go after existing ones of the same priority.
    @Test(.sampleTasks, arguments: [
        ("High", ["Buy milk", "New High", "Call mom", "Book flights"]),
        ("Medium", ["Buy milk", "Call mom", "New Medium", "Book flights"]),
        ("Low", ["Buy milk", "Call mom", "Book flights", "New Low"]),
    ])
    func ordersNewTasksByPriority(_ priority: String, expected: [String]) async throws {
        try await TaskListRobot.loaded()
            .add("New \(priority)", priority: priority)
            .expectTitles(expected, in: .active)
    }

    /// Screenshots attached to the test along the way: the whole app, then just
    /// one row. `screenshot: .always` also attaches the app's last state
    /// (`final-state`), which is otherwise attached only when a test fails.
    @Test(.sampleTasks, .launchesApp(screenshot: .always))
    func attachesScreenshotsAlongTheWay() async throws {
        try await TaskListRobot.loaded()
            .attachScreenshot(named: "sample-tasks")
            .attachScreenshot(ofRow: "Call mom", named: "flagged-row")
            .startNewTask()
            .enterTitle("Water the garden")
            .setPriority("High")
            .setFlagged(true)
            .attachScreenshot(named: "filled-in-composer")
            .save()
            .showStats()
            .expectActive(4)
    }

    @Test(.sampleTasks)
    func labelsEveryControlForVoiceOver() async throws {
        try await TaskListRobot.loaded()
            .expectNoAccessibilityIssues(.sufficientElementDescription)
    }
}
