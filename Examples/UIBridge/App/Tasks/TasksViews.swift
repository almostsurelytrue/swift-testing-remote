import SwiftUI

/// A small to-do app, shown when the demo launches with `-TasksDemo`, for UI
/// tests with real flows: loading from a server that can fail, a validated
/// composer sheet, a detail editor, swipe actions and context menus, search
/// and filters, stats, settings behind a confirmation alert, persistence
/// across launches, and a `tasks-demo://new?title=…` deep link.
struct TasksRootView: View {

    enum Tab: Hashable {

        case tasks
        case stats
        case settings
    }

    @State
    private var store = TaskStore()
    @State
    private var tab = Tab.tasks
    @State
    private var draft: Draft?

    var body: some View {
        TabView(selection: $tab) {
            TaskListView(store: store, draft: $draft)
                .tabItem { Label("Tasks", systemImage: "checklist") }
                .tag(Tab.tasks)
            StatsView(store: store)
                .tabItem { Label("Stats", systemImage: "chart.bar") }
                .tag(Tab.stats)
            SettingsView(store: store)
                .tabItem { Label("Settings", systemImage: "gearshape") }
                .tag(Tab.settings)
        }
        .sheet(item: $draft) { draft in
            ComposerView(draft: draft, existingTitles: Set(store.tasks.map(\.title))) { store.add($0) }
        }
        .task { await store.load() }
        .onOpenURL { url in
            guard url.scheme == "tasks-demo", url.host() == "new" else { return }
            let title = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "title" }?.value
            tab = .tasks
            draft = Draft(title: title ?? "")
        }
    }
}

struct Draft: Identifiable {

    let id = UUID()
    var title = ""
}

// MARK: List

struct TaskListView: View {

    let store: TaskStore
    @Binding
    var draft: Draft?
    @State
    private var filter = TaskStore.Filter.all
    @State
    private var query = ""

    var body: some View {
        NavigationStack {
            content
                .navigationTitle("Tasks")
                .toolbar {
                    ToolbarItem(placement: .primaryAction) {
                        Button("Add Task", systemImage: "plus") { draft = Draft() }
                            .accessibilityIdentifier("addTaskButton")
                            .disabled(store.state != .loaded)
                    }
                }
                .navigationDestination(for: UUID.self) { TaskDetailView(store: store, id: $0) }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch store.state {
        case .loading:
            ProgressView("Loading tasks…")
                .accessibilityIdentifier("loadingIndicator")
        case let .failed(message):
            ContentUnavailableView {
                Label("Offline", systemImage: "wifi.slash")
            } description: {
                Text(message).accessibilityIdentifier("loadError")
            } actions: {
                Button("Retry") { Task { await store.load() } }
                    .accessibilityIdentifier("retryButton")
            }
        case .loaded where store.tasks.isEmpty:
            ContentUnavailableView {
                Label("No Tasks", systemImage: "checklist")
            } description: {
                Text("Tap + to add your first task.").accessibilityIdentifier("emptyState")
            }
        case .loaded:
            list
        }
    }

    private var list: some View {
        let visible = store.visibleTasks(filter: filter, query: query)
        let active = visible.filter { !$0.isDone }
        let done = visible.filter(\.isDone)
        return List {
            Picker("Filter", selection: $filter) {
                ForEach(TaskStore.Filter.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("filterPicker")
            if visible.isEmpty {
                Text("No matching tasks").accessibilityIdentifier("noMatches")
            }
            if !active.isEmpty {
                Section("Active") { ForEach(active) { row($0) } }
            }
            if !done.isEmpty {
                Section("Done") { ForEach(done) { row($0) } }
            }
        }
        .accessibilityIdentifier("taskList")
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search tasks")
    }

    private func row(_ task: TaskItem) -> some View {
        TaskRow(task: task) { store.toggleDone(task.id) }
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button("Delete", role: .destructive) { store.delete(task.id) }
                Button(task.isFlagged ? "Unflag" : "Flag") { store.update(task.id) { $0.isFlagged.toggle() } }
                    .tint(.orange)
            }
            .contextMenu {
                Button("Duplicate", systemImage: "plus.square.on.square") { store.duplicate(task.id) }
                Button("Delete", systemImage: "trash", role: .destructive) { store.delete(task.id) }
            }
    }
}

struct TaskRow: View {

    let task: TaskItem
    let toggleDone: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: toggleDone) {
                Image(systemName: task.isDone ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
            }
            .buttonStyle(.borderless)
            .accessibilityLabel(task.isDone ? "Reopen \(task.title)" : "Complete \(task.title)")
            .accessibilityIdentifier("done:\(task.title)")
            NavigationLink(value: task.id) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(task.title).strikethrough(task.isDone)
                    Text(task.summary).font(.caption).foregroundStyle(.secondary)
                }
            }
            .accessibilityIdentifier("task:\(task.title)")
        }
    }
}

// MARK: Composer

struct ComposerView: View {

    let draft: Draft
    let existingTitles: Set<String>
    let save: (TaskItem) -> Void

    @Environment(\.dismiss)
    private var dismiss
    @State
    private var title: String
    @State
    private var notes = ""
    @State
    private var priority = Priority.medium
    @State
    private var isFlagged = false
    @State
    private var estimate = 0
    @State
    private var error: String?
    @State
    private var confirmsDiscard = false

    private var trimmedTitle: String {
        title.trimmingCharacters(in: .whitespaces)
    }

    private var hasChanges: Bool {
        title != draft.title || !notes.isEmpty || priority != .medium || isFlagged || estimate != 0
    }

    init(draft: Draft, existingTitles: Set<String>, save: @escaping (TaskItem) -> Void) {
        self.draft = draft
        self.existingTitles = existingTitles
        self.save = save
        _title = State(initialValue: draft.title)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Title", text: $title)
                        .accessibilityIdentifier("titleField")
                    TextField("Notes", text: $notes, axis: .vertical)
                        .lineLimit(2 ... 4)
                        .accessibilityIdentifier("notesField")
                } footer: {
                    // Under the title, not at the bottom of the form, where the
                    // keyboard would cover it.
                    if let error {
                        Text(error).foregroundStyle(.red).accessibilityIdentifier("composerError")
                    }
                }
                Section("Details") {
                    Picker("Priority", selection: $priority) {
                        ForEach(Priority.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("priorityPicker")
                    Toggle("Flag", isOn: $isFlagged)
                        .accessibilityIdentifier("flagToggle")
                    Stepper("Estimate: \(estimate) pomodoros", value: $estimate, in: 0 ... 8)
                        .accessibilityIdentifier("estimateStepper")
                }
            }
            .navigationTitle("New Task")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        if hasChanges {
                            confirmsDiscard = true
                        } else {
                            dismiss()
                        }
                    }
                    .accessibilityIdentifier("cancelButton")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save", action: submit)
                        .disabled(trimmedTitle.isEmpty)
                        .accessibilityIdentifier("saveButton")
                }
            }
            .confirmationDialog("Discard this task?", isPresented: $confirmsDiscard, titleVisibility: .visible) {
                Button("Discard", role: .destructive) { dismiss() }
                Button("Keep Editing", role: .cancel) {}
            }
        }
        .interactiveDismissDisabled(hasChanges)
    }

    private func submit() {
        guard !existingTitles.contains(trimmedTitle) else {
            error = "A task named “\(trimmedTitle)” already exists."
            return
        }
        save(TaskItem(title: trimmedTitle, notes: notes, priority: priority, isFlagged: isFlagged, estimate: estimate))
        dismiss()
    }
}

// MARK: Detail

struct TaskDetailView: View {

    let store: TaskStore
    let id: UUID
    @Environment(\.dismiss)
    private var dismiss
    @State
    private var confirmsDelete = false

    var body: some View {
        if let task = store.task(id) {
            Form {
                Section {
                    TextField("Title", text: binding(\.title, task))
                        .accessibilityIdentifier("detailTitleField")
                }
                Section("Details") {
                    Picker("Priority", selection: binding(\.priority, task)) {
                        ForEach(Priority.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("detailPriorityPicker")
                    Toggle("Flagged", isOn: binding(\.isFlagged, task))
                        .accessibilityIdentifier("detailFlagToggle")
                    Stepper("Estimate: \(task.estimate) pomodoros", value: binding(\.estimate, task), in: 0 ... 8)
                        .accessibilityIdentifier("detailEstimateStepper")
                }
                Section("Progress") {
                    Slider(value: binding(\.progress, task), in: 0 ... 1, step: 0.25)
                        .accessibilityIdentifier("progressSlider")
                    Text("Progress: \(Int((task.progress * 100).rounded()))%")
                        .accessibilityIdentifier("progressLabel")
                }
                Section {
                    Button("Delete Task", role: .destructive) { confirmsDelete = true }
                        .accessibilityIdentifier("deleteTaskButton")
                }
            }
            .navigationTitle(task.title)
            .navigationBarTitleDisplayMode(.inline)
            .confirmationDialog("Delete “\(task.title)”?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) {
                    dismiss()
                    store.delete(id)
                }
            }
        } else {
            ContentUnavailableView("Task Deleted", systemImage: "trash")
        }
    }

    /// Reads and writes one field of the task, falling back to `task` once it's deleted.
    private func binding<Value>(_ keyPath: WritableKeyPath<TaskItem, Value>, _ task: TaskItem) -> Binding<Value> {
        Binding(
            get: { (store.task(id) ?? task)[keyPath: keyPath] },
            set: { value in store.update(id) { $0[keyPath: keyPath] = value } }
        )
    }
}

// MARK: Stats

struct StatsView: View {

    let store: TaskStore

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Active: \(store.activeCount)").accessibilityIdentifier("activeCount")
                    Text("Done: \(store.doneCount)").accessibilityIdentifier("doneCount")
                    Text("Flagged: \(store.flaggedCount)").accessibilityIdentifier("flaggedCount")
                    Text("Remaining estimate: \(store.remainingEstimate) pomodoros").accessibilityIdentifier("remainingEstimate")
                }
                Section("Today") {
                    Text("Daily goal: \(store.doneCount) of \(store.dailyGoal)").accessibilityIdentifier("goalProgress")
                    ProgressView(value: Double(min(store.doneCount, store.dailyGoal)), total: Double(store.dailyGoal))
                    if store.doneCount >= store.dailyGoal {
                        Label("Goal reached!", systemImage: "star.fill").accessibilityIdentifier("goalReached")
                    }
                }
            }
            .navigationTitle("Stats")
        }
    }
}

// MARK: Settings

struct SettingsView: View {

    @Bindable
    var store: TaskStore
    @State
    private var confirmsReset = false

    var body: some View {
        NavigationStack {
            Form {
                Section("List") {
                    Toggle("Show Completed", isOn: $store.showsCompleted)
                        .accessibilityIdentifier("showCompletedToggle")
                }
                Section("Goals") {
                    Stepper("Daily Goal: \(store.dailyGoal)", value: $store.dailyGoal, in: 1 ... 10)
                        .accessibilityIdentifier("dailyGoalStepper")
                }
                Section {
                    Button("Reset All Tasks", role: .destructive) { confirmsReset = true }
                        .disabled(store.tasks.isEmpty)
                        .accessibilityIdentifier("resetAllButton")
                }
            }
            .navigationTitle("Settings")
            .alert("Reset all tasks?", isPresented: $confirmsReset) {
                Button("Cancel", role: .cancel) {}
                Button("Reset", role: .destructive) { store.resetAll() }
            } message: {
                Text("This deletes all \(store.tasks.count) tasks.")
            }
        }
    }
}
