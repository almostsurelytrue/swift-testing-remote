import Foundation
import Observation

enum Priority: String, Codable, CaseIterable, Identifiable, Sendable {

    case low
    case medium
    case high

    var id: Self {
        self
    }

    var title: String {
        rawValue.capitalized
    }

    var rank: Int {
        switch self {
        case .low: 0
        case .medium: 1
        case .high: 2
        }
    }
}

struct TaskItem: Identifiable, Codable, Hashable, Sendable {

    var id = UUID()
    var title: String
    var notes = ""
    var priority = Priority.medium
    var isDone = false
    var isFlagged = false
    /// In pomodoros.
    var estimate = 0
    /// From 0 to 1.
    var progress = 0.0

    /// The row's second line: "High · Flagged · 2 pomodoros · 50%".
    var summary: String {
        var parts = [priority.title]
        if isFlagged {
            parts.append("Flagged")
        }
        if estimate > 0 {
            parts.append(estimate == 1 ? "1 pomodoro" : "\(estimate) pomodoros")
        }
        if progress > 0 {
            parts.append("\(Int((progress * 100).rounded()))%")
        }
        return parts.joined(separator: " · ")
    }
}

/// The Tasks demo's data: loaded from a pretend server, kept on disk.
///
/// Launch environment, for tests:
/// - `TASKS_RESET=1`: forget saved tasks and settings.
/// - `TASKS_SEED`: what a first load returns: `sample` (five named tasks) or
///   a number (`Task 1` …).
/// - `TASKS_FAIL_LOADS`: how many loads fail before one succeeds.
/// - `TASKS_LOAD_DELAY_MS`: how long a load takes. Defaults to 800.
@MainActor
@Observable
final class TaskStore {

    enum LoadState: Equatable {

        case loading
        case loaded
        case failed(String)
    }

    enum Filter: String, CaseIterable, Identifiable {

        case all = "All"
        case active = "Active"
        case done = "Done"
        var id: Self {
            self
        }
    }

    private struct Saved: Codable {

        var tasks: [TaskItem]
        var showsCompleted: Bool
        var dailyGoal: Int
    }

    private(set) var tasks: [TaskItem] = []
    private(set) var state = LoadState.loading
    var showsCompleted = true {
        didSet { save() }
    }

    var dailyGoal = 3 {
        didSet { save() }
    }

    @ObservationIgnored
    private var failuresLeft: Int
    @ObservationIgnored
    private let loadDelay: Duration
    @ObservationIgnored
    private let seed: String?
    @ObservationIgnored
    private let file = URL.applicationSupportDirectory.appending(path: "tasks.json")

    var activeCount: Int {
        tasks.count { !$0.isDone }
    }

    var doneCount: Int {
        tasks.count(where: \.isDone)
    }

    var flaggedCount: Int {
        tasks.count { $0.isFlagged && !$0.isDone }
    }

    var remainingEstimate: Int {
        tasks.filter { !$0.isDone }.reduce(0) { $0 + $1.estimate }
    }

    init(environment: [String: String] = ProcessInfo.processInfo.environment) {
        if environment["TASKS_RESET"] == "1" {
            try? FileManager.default.removeItem(at: file)
        }
        failuresLeft = Int(environment["TASKS_FAIL_LOADS"] ?? "") ?? 0
        loadDelay = .milliseconds(Int(environment["TASKS_LOAD_DELAY_MS"] ?? "") ?? 800)
        seed = environment["TASKS_SEED"]
    }

    static func seedTasks(_ seed: String?) -> [TaskItem] {
        switch seed {
        case "sample":
            [
                TaskItem(title: "Buy milk", priority: .high),
                TaskItem(title: "Call mom", priority: .medium, isFlagged: true),
                TaskItem(title: "Write report", priority: .high, isDone: true, estimate: 3),
                TaskItem(title: "Book flights", priority: .low),
                TaskItem(title: "Water plants", priority: .low, isDone: true),
            ]
        case let seed?:
            (1 ... max(1, Int(seed) ?? 0)).map { TaskItem(title: "Task \($0)", priority: Priority.allCases[$0 % 3]) }
        case nil:
            []
        }
    }

    // MARK: Loading and saving

    func load() async {
        state = .loading
        try? await Task.sleep(for: loadDelay)
        if failuresLeft > 0 {
            failuresLeft -= 1
            state = .failed("Couldn't reach the server.")
            return
        }
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            tasks = saved.tasks
            showsCompleted = saved.showsCompleted
            dailyGoal = saved.dailyGoal
        } else {
            tasks = Self.seedTasks(seed)
        }
        state = .loaded
    }

    // MARK: Reading

    func task(_ id: UUID) -> TaskItem? {
        tasks.first { $0.id == id }
    }

    /// Tasks to list: matching the filter and the search, without completed
    /// ones unless they're shown, highest priority first (otherwise in the
    /// order they were added).
    func visibleTasks(filter: Filter, query: String) -> [TaskItem] {
        let query = query.trimmingCharacters(in: .whitespaces)
        return tasks.enumerated()
            .filter { _, task in
                switch filter {
                case .all: showsCompleted || !task.isDone
                case .active: !task.isDone
                case .done: showsCompleted && task.isDone
                }
            }
            .filter { _, task in
                query.isEmpty || task.title.localizedCaseInsensitiveContains(query) || task.notes.localizedCaseInsensitiveContains(query)
            }
            .sorted { ($0.element.priority.rank, -$0.offset) > ($1.element.priority.rank, -$1.offset) }
            .map(\.element)
    }

    // MARK: Changing

    func add(_ task: TaskItem) {
        tasks.append(task)
        save()
    }

    func update(_ id: UUID, _ change: (inout TaskItem) -> Void) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        change(&tasks[index])
        save()
    }

    func toggleDone(_ id: UUID) {
        update(id) { $0.isDone.toggle() }
    }

    func delete(_ id: UUID) {
        tasks.removeAll { $0.id == id }
        save()
    }

    /// Adds "<title> copy" right after the original.
    func duplicate(_ id: UUID) {
        guard let index = tasks.firstIndex(where: { $0.id == id }) else { return }
        var copy = tasks[index]
        copy.id = UUID()
        copy.title += " copy"
        copy.isDone = false
        tasks.insert(copy, at: index + 1)
        save()
    }

    func resetAll() {
        tasks.removeAll()
        save()
    }

    private func save() {
        guard state == .loaded else { return }
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(Saved(tasks: tasks, showsCompleted: showsCompleted, dailyGoal: dailyGoal)).write(to: file)
    }
}
