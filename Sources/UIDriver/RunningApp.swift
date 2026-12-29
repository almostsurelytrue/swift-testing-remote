import BridgeCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// An app launched on a device, and the entry point for finding its elements.
/// The same on every platform: backends differ only behind ``Device``.
public struct RunningApp: Sendable {

    public let device: any Device
    public let artifact: AppArtifact
    public let process: LaunchedProcess
    /// Holds requests while a debugger has the app stopped, and keeps that time
    /// off the clock of waits in progress.
    public let holds: HoldGate
    /// Every command sent to the device for this app, with timing.
    public let transcript: Transcript
    /// How long element actions and waits poll before failing. Time the app
    /// spends paused in a debugger doesn't count.
    public var timeout: Duration
    /// What the app was launched with. ``relaunch(options:)`` reuses it.
    public let launchOptions: LaunchOptions
    /// When this process was launched, for logs and crash reports.
    public let launchedAt: Date
    /// Told about relaunches and device changes, so a test integration can
    /// track the current process and put settings back.
    public let observer: (any RunningAppObserver)?
    /// The app's idle beacon, when launched with ``LaunchOptions/waitsForIdle``.
    public let idleSync: IdleSync?

    /// Whether the app is running, and whether a debugger has it stopped.
    public var processState: TargetState {
        get async { await holds.state() }
    }

    public var buttons: ElementCollection {
        collection(.button, "buttons")
    }

    public var staticTexts: ElementCollection {
        collection(.staticText, "staticTexts")
    }

    public var textFields: ElementCollection {
        collection(.textField, "textFields")
    }

    public var secureTextFields: ElementCollection {
        collection(.secureTextField, "secureTextFields")
    }

    public var searchFields: ElementCollection {
        collection(.searchField, "searchFields")
    }

    public var textViews: ElementCollection {
        collection(.textView, "textViews")
    }

    public var switches: ElementCollection {
        collection(.switch, "switches")
    }

    public var sliders: ElementCollection {
        collection(.slider, "sliders")
    }

    public var images: ElementCollection {
        collection(.image, "images")
    }

    public var links: ElementCollection {
        collection(.link, "links")
    }

    public var cells: ElementCollection {
        collection(.cell, "cells")
    }

    public var headings: ElementCollection {
        collection(.heading, "headings")
    }

    public var checkBoxes: ElementCollection {
        collection(.checkBox, "checkBoxes")
    }

    public var radioButtons: ElementCollection {
        collection(.radioButton, "radioButtons")
    }

    public var segmentedControls: ElementCollection {
        collection(.segmentedControl, "segmentedControls")
    }

    public var steppers: ElementCollection {
        collection(.stepper, "steppers")
    }

    public var pickers: ElementCollection {
        collection(.picker, "pickers")
    }

    public var progressIndicators: ElementCollection {
        collection(.progressIndicator, "progressIndicators")
    }

    public var tables: ElementCollection {
        collection(.table, "tables")
    }

    public var scrollViews: ElementCollection {
        collection(.scrollView, "scrollViews")
    }

    public var alerts: ElementCollection {
        collection(.alert, "alerts")
    }

    public var webViews: ElementCollection {
        collection(.webView, "webViews")
    }

    public var groups: ElementCollection {
        collection(.group, "groups")
    }

    public var otherElements: ElementCollection {
        collection(.other, "otherElements")
    }

    init(
        device: any Device,
        artifact: AppArtifact,
        process: LaunchedProcess,
        transcript: Transcript,
        timeout: Duration,
        launchOptions: LaunchOptions = LaunchOptions(),
        launchedAt: Date = Date(),
        observer: (any RunningAppObserver)? = nil,
        idleSync: IdleSync? = nil
    ) {
        self.idleSync = idleSync
        self.device = device
        self.artifact = artifact
        self.process = process
        self.transcript = transcript
        self.timeout = timeout
        self.launchOptions = launchOptions
        self.launchedAt = launchedAt
        self.observer = observer
        let pid = process.processIdentifier.map { "pid \($0)" } ?? "process"
        self.holds = HoldGate(name: "\(artifact.identifier) (\(pid)) on \(device.name)", state: process.state)
    }

    /// Launches the app (ending any running copy) and waits until it's frontmost
    /// with content. With `options.waitForDebugger`, the app starts suspended,
    /// the launch prints how to attach, and it waits for a debugger first.
    public static func launch(
        _ artifact: AppArtifact,
        on device: any Device,
        options: LaunchOptions = LaunchOptions(),
        timeout: Duration? = nil,
        transcript: Transcript = Transcript(),
        attachTimeout: Duration? = nil,
        observer: (any RunningAppObserver)? = nil
    ) async throws -> RunningApp {
        let launchedAt = Date()
        // The beacon gets a fresh address per launch, passed in the environment.
        var deviceOptions = options
        var idleSync: IdleSync?
        if options.waitsForIdle {
            if let endpoint = try await device.idleEndpoint() {
                deviceOptions.environment[IdleEndpoint.environmentKey] = endpoint.address
                idleSync = IdleSync(endpoint: endpoint, appName: artifact.identifier)
            } else {
                Notices.post("\(device.name) can't synchronize with the app's idle state, so actions won't wait for it.")
            }
        }
        let process = try await transcript.measure("launch", artifact.identifier) { [deviceOptions] in
            try await device.launch(artifact, options: deviceOptions)
        }
        let app = RunningApp(
            device: device,
            artifact: artifact,
            process: process,
            transcript: transcript,
            timeout: timeout ?? device.capabilities.defaultTimeout,
            launchOptions: options,
            launchedAt: launchedAt,
            observer: observer,
            idleSync: idleSync
        )
        do {
            if options.waitForDebugger {
                try await app.waitForDebugger(timeout: attachTimeout ?? DebugSettings.attachTimeout(platformID: device.platformID))
            }
            try await app.waitUntilReady(timeout: device.capabilities.launchTimeout)
        } catch {
            // Don't leave a half-launched app (and its debug plumbing) behind.
            try? await app.terminate()
            throw error
        }
        return app
    }

    /// Sends input to the device: once a debugger lets the app run, recorded in
    /// the transcript, and with the next wait for idle allowing the app a
    /// moment to react.
    func input<Result>(_ action: String, _ detail: String? = nil, _ body: () async throws -> Result) async throws -> Result {
        try await holds.waitWhilePaused()
        defer { idleSync?.noteInput() }
        return try await transcript.measure(action, detail, body)
    }

    public func terminate() async throws {
        await idleSync?.close()
        try await transcript.measure("terminate", artifact.identifier) {
            try await device.terminate(process)
        }
    }

    /// Waits until the app's idle beacon says it's idle, when it was launched
    /// with ``LaunchOptions/waitsForIdle``. Otherwise it returns at once. Actions
    /// and reads call this themselves.
    public func waitForIdle(
        timeout: Duration? = nil,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        try await waitForIdle(timeout: timeout, callSite: CallSite(fileID: fileID, filePath: filePath, line: line, column: column))
    }

    func waitForIdle(timeout: Duration? = nil, callSite: CallSite) async throws {
        guard let idleSync else {
            return
        }
        let timeout = timeout ?? self.timeout
        if let busy = try await idleSync.waitForIdle(timeout: timeout, holds: holds, transcript: transcript) {
            throw UIDriverError(.appNotReady, "\(holds.name) was still busy after \(timeout): \(busy.reasons.joined(separator: ", ")).", callSite: callSite)
        }
    }

    /// Returns the existing app to the foreground and waits for its content.
    /// The backend must preserve process identity. A stopped app is an error.
    public func activate() async throws {
        try await holds.waitWhilePaused()
        guard await processState != .notRunning else {
            throw UIDriverError(.appNotReady, "\(holds.name) is no longer running, and activate cannot relaunch it.")
        }
        try await input("activate", artifact.identifier) {
            try await device.activate(process, artifact: artifact)
        }
        try await waitUntilReady(timeout: device.capabilities.launchTimeout)
    }

    /// Ends the app and launches it again. The returned value is the new
    /// process. With no `options`, it relaunches with the options it was
    /// launched with (a `.uiTest` trait's arguments and environment, say).
    ///
    /// A test integration that tracks apps (the `.uiTest` trait) learns about
    /// the new process, so failure diagnostics describe it and it's ended with
    /// the test.
    public func relaunch(options: LaunchOptions? = nil) async throws -> RunningApp {
        let relaunched = try await Self.launch(
            artifact,
            on: device,
            options: options ?? launchOptions,
            timeout: timeout,
            transcript: transcript,
            observer: observer
        )
        observer?.app(self, didRelaunchAs: relaunched)
        return relaunched
    }

    /// Relaunches with `options` layered over the original launch options:
    /// arguments append, environment entries override.
    public func relaunch(layering options: LaunchOptions) async throws -> RunningApp {
        try await relaunch(options: launchOptions.merging(options))
    }

    // MARK: App state

    /// Whether the app is running, and whether it's in front.
    public func state() async -> AppState {
        switch await processState {
        case .notRunning: return .notRunning
        case .pausedInDebugger: return .pausedInDebugger
        case .suspended:
            // iOS suspends apps soon after they leave the screen. That's still
            // the background. Suspended in front means waiting for a debugger.
            guard let root = try? await device.snapshot(maxDepth: 1), !root.isUnanswered, process.owns(root) else {
                return .runningBackground
            }
            return .suspended
        case .running, .runningUnderDebugger:
            guard let root = try? await device.snapshot(maxDepth: 1), !root.isUnanswered else {
                return .runningBackground
            }
            return process.owns(root) ? .runningForeground : .runningBackground
        }
    }

    /// Waits until the app is in one of `states`.
    public func wait(
        for states: AppState...,
        timeout: Duration? = nil,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        var last = AppState.notRunning
        let reached = try await Polling.until(timeout ?? self.timeout, every: device.capabilities.pollInterval) { () -> Bool? in
            last = await state()
            return states.contains(last) ? true : nil
        }
        guard reached != nil else {
            let wanted = states.map { "\($0)" }.joined(separator: " or ")
            throw UIDriverError(
                .conditionTimedOut,
                "\(holds.name) wasn't \(wanted) within \(timeout ?? self.timeout). It's \(last).",
                callSite: CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
            )
        }
    }

    // MARK: Device and system

    /// Opens `url` as a deep link into this app and waits for it to be in
    /// front. If the system asks first (iOS's "Open in “App”?"), it answers
    /// with `confirming`.
    public func open(
        _ url: URL,
        confirming: String = "Open",
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        let callSite = CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
        try await perform("open", url.absoluteString, callSite: callSite) { try await device.open(url, in: artifact) }
        var confirmed = false
        let opened = try await Polling.until(timeout, every: device.capabilities.pollInterval, holds: holds) { () -> Bool? in
            if await state() == .runningForeground {
                return true
            }
            if !confirmed, let root = try? await device.systemSnapshot(maxDepth: 64),
               Self.alertButton(confirming, in: root, owner: process) != nil
            {
                confirmed = true
                _ = try await tapSystemAlertButton(confirming, timeout: timeout, callSite: callSite)
            }
            return nil
        }
        guard opened != nil else {
            throw UIDriverError(.appNotReady, "\(holds.name) didn't come to the front after opening \(url) within \(timeout).", callSite: callSite)
        }
    }

    /// Switches the device to light or dark mode. The `.uiTest` trait puts it
    /// back when the test ends.
    public func setAppearance(
        _ appearance: DeviceAppearance,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        await observer?.app(self, willChange: .appearance)
        try await perform("appearance", "\(appearance)", callSite: CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) {
            try await device.setAppearance(appearance)
        }
    }

    /// Rotates the device. The `.uiTest` trait puts it back when the test ends.
    public func rotate(
        to orientation: DeviceOrientation,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        await observer?.app(self, willChange: .orientation)
        try await perform("rotate", "\(orientation)", callSite: CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) {
            try await device.setOrientation(orientation)
        }
    }

    /// Simulates the device's location (`nil` clears it). The `.uiTest` trait
    /// clears it when the test ends.
    public func setLocation(
        _ location: DeviceLocation?,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        await observer?.app(self, willChange: .location)
        try await perform("location", location.map { "\($0)" } ?? "clear", callSite: CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) {
            try await device.setLocation(location)
        }
    }

    /// Grants, denies, or resets one of this app's permissions. The `.uiTest`
    /// trait resets it (the app would ask again) when the test ends.
    public func setPermission(
        _ permission: AppPermission,
        to state: PermissionState,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        await observer?.app(self, willChange: .permission(permission))
        try await perform("permission", "\(permission) \(state)", callSite: CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) {
            try await device.setPermission(permission, to: state, for: artifact)
        }
    }

    public func setClipboard(_ text: String, fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column) async throws {
        try await perform("set clipboard", "\(text.count) characters", callSite: CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) {
            try await device.setClipboardText(text)
        }
    }

    public func clipboard(fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column) async throws -> String? {
        try await perform("read clipboard", nil, callSite: CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) {
            try await device.clipboardText()
        }
    }

    /// Presses a key on the device's keyboard, with modifiers held.
    public func press(
        _ key: KeyboardKey,
        modifiers: KeyModifiers = [],
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws {
        try await perform("key", "\(key)", callSite: CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) {
            try await device.press(key, modifiers: modifiers)
        }
    }

    /// Ends the app and deletes its data, so the next launch starts fresh.
    public func clearData(fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column) async throws {
        try await perform("clear data", artifact.identifier, callSite: CallSite(fileID: fileID, filePath: filePath, line: line, column: column)) {
            try await device.clearData(artifact)
        }
    }

    /// Waits for a system alert (a permission prompt, say) over the app, taps
    /// its button labeled `button`, and waits for the alert to go away.
    /// Returns the alert's title or message if the backend reports one.
    @discardableResult
    public func handleSystemAlert(
        tapping button: String,
        timeout: Duration? = nil,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws -> String? {
        let callSite = CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
        return try await tapSystemAlertButton(button, timeout: timeout ?? self.timeout, callSite: callSite)
    }

    /// Waits for a system alert's `label` button to appear and stop moving (an
    /// alert ignores touches while it animates in), taps it with a deliberate
    /// press, and waits for it to go away, tapping again if the first touch
    /// didn't take.
    private func tapSystemAlertButton(_ label: String, timeout: Duration, callSite: CallSite) async throws -> String? {
        var seen: [String] = []
        var previous: ElementSnapshot?
        let found = try await Polling.until(timeout, every: device.capabilities.pollInterval, holds: holds) { () -> (ElementSnapshot, String?)? in
            try await holds.waitWhilePaused()
            let root = try await device.systemSnapshot(maxDepth: 64)
            guard let match = Self.alertButton(label, in: root, owner: process) else {
                seen = root.allElements.filter { $0.elementType == .button }.compactMap(\.label)
                previous = nil
                return nil
            }
            defer { previous = match.0 }
            return previous?.frame == match.0.frame ? match : nil
        }
        guard let (target, title) = found else {
            let buttons = seen.isEmpty ? "no buttons" : seen.prefix(12).map { "\"\($0)\"" }.joined(separator: ", ")
            throw UIDriverError(
                .elementNotFound,
                "No system alert with a \"\(label)\" button appeared within \(timeout). Buttons on screen: \(buttons).",
                callSite: callSite
            )
        }
        for attempt in 1 ... 3 {
            try await Task.sleep(for: .milliseconds(250))
            try await input("system alert", "tap \"\(label)\"\(title.map { " in \"\($0)\"" } ?? "")\(attempt > 1 ? " (again)" : "")") {
                try await device.tap(at: target.center, holdFor: .milliseconds(120))
            }
            let gone = try await Polling.until(.seconds(2), every: device.capabilities.pollInterval, holds: holds) { () -> Bool? in
                let root = try await device.systemSnapshot(maxDepth: 64)
                return Self.alertButton(label, in: root, owner: process) == nil ? true : nil
            }
            if gone != nil {
                return title
            }
        }
        throw UIDriverError(.conditionTimedOut, "The system alert's \"\(label)\" button was tapped three times, but the alert didn't close.", callSite: callSite)
    }

    /// Records the screen while `body` runs and returns the video (an MP4).
    /// The recording stops whether `body` returns or throws.
    public func recordScreen(_ body: () async throws -> Void) async throws -> Data {
        let recording = try await transcript.measure("start recording") { try await device.startRecording() }
        do {
            try await body()
        } catch {
            await recording.cancel()
            throw error
        }
        return try await transcript.measure("stop recording") { try await recording.stop() }
    }

    /// The app's log since it launched (or since `date`, if later), if the
    /// backend can read it.
    public func logs(since date: Date? = nil) async throws -> String? {
        try await device.logs(for: process, since: max(launchedAt, date ?? launchedAt))
    }

    /// Crash reports this app left since it launched (or since `date`, if later).
    public func crashReports(since date: Date? = nil) async throws -> [CrashReport] {
        try await device.crashReports(for: process, since: max(launchedAt, date ?? launchedAt))
    }

    /// The same process, reported to `observer` and recording into
    /// `transcript` from now on: for a test integration that hands one launch
    /// to several test cases, each with its own transcript and settings to put
    /// back.
    public func adopted(by observer: (any RunningAppObserver)?, transcript: Transcript) -> RunningApp {
        RunningApp(
            device: device,
            artifact: artifact,
            process: process,
            transcript: transcript,
            timeout: timeout,
            launchOptions: launchOptions,
            launchedAt: launchedAt,
            observer: observer,
            idleSync: idleSync
        )
    }

    /// A button labeled `label` in an alert: in a hierarchy another process
    /// owns (a system prompt over the app), or inside an alert element.
    public static func alertButton(_ label: String, in root: ElementSnapshot, owner: LaunchedProcess) -> (ElementSnapshot, String?)? {
        func search(_ element: ElementSnapshot, alert: ElementSnapshot?) -> (ElementSnapshot, String?)? {
            let alert = element.elementType == .alert ? element : alert
            if element.elementType == .button || element.platformRole.hasSuffix("Button"), element.label == label || element.title == label,
               alert != nil || !owner.owns(root)
            {
                let title = (alert ?? root).allElements.first { $0.elementType == .staticText && $0.label != nil }?.label
                return (element, title)
            }
            for child in element.children {
                if let found = search(child, alert: alert) {
                    return found
                }
            }
            return nil
        }
        return search(root, alert: nil)
    }

    private func perform<Result>(_ action: String, _ detail: String?, callSite: CallSite, _ body: () async throws -> Result) async throws -> Result {
        do {
            return try await input(action, detail, body)
        } catch let error as CancellationError {
            throw error
        } catch var error as UIDriverError {
            error.callSite = error.callSite ?? callSite
            throw error
        } catch {
            throw UIDriverError(.inputFailed, "\(action) failed on \(device.name): \(error)", callSite: callSite)
        }
    }

    // MARK: Screen contents

    /// The frontmost app's UI, normally this app's. ``LaunchedProcess/owns(_:)``
    /// says whether it is.
    ///
    /// While a debugger has the app stopped, this waits for it to continue: a
    /// stopped app can't answer, and its snapshot would be empty or partial.
    public func snapshot(maxDepth: Int = 64) async throws -> ElementSnapshot {
        let clock = ContinuousClock()
        var retries = 0
        while true {
            try await holds.waitWhilePaused()
            let started = clock.now
            let root: ElementSnapshot
            do {
                root = try await transcript.measure("snapshot", combiningRepeats: true) { try await device.snapshot(maxDepth: maxDepth) }
            } catch let error as UIDriverError where error.kind == .appPausedInDebugger {
                // It stopped partway through. That time was time at a breakpoint.
                holds.recordHeld(clock.now - started)
                continue
            } catch {
                guard await holds.state().isDebuggerAttached, retries < 3 else {
                    throw error
                }
                retries += 1
                continue
            }
            let state = await holds.state()
            if state == .pausedInDebugger {
                holds.recordHeld(clock.now - started)
                continue
            }
            if state.isDebuggerAttached, root.isUnanswered, retries < 3 {
                retries += 1
                continue
            }
            return root
        }
    }

    /// The deepest element at `point`: from the device if it can hit-test,
    /// otherwise from `snapshot`.
    public func element(at point: CGPoint, in snapshot: ElementSnapshot? = nil) async throws -> ElementSnapshot? {
        guard device.capabilities.hasNativeHitTest else {
            if let snapshot {
                return snapshot.hitTest(point)
            }
            return try await self.snapshot().hitTest(point)
        }
        while true {
            try await holds.waitWhilePaused()
            do {
                let element = try await device.element(at: point)
                if await holds.state() != .pausedInDebugger {
                    return element
                }
            } catch let error as UIDriverError where error.kind == .appPausedInDebugger {}
        }
    }

    /// The UI as indented text, for logs and attachments.
    public func hierarchy() async throws -> String {
        try await snapshot().treeDescription
    }

    public func screenshot() async throws -> Data {
        try await transcript.measure("screenshot") { try await device.screenshot() }
    }

    /// Presses a hardware button (Home, Back, …), if the device has it.
    public func press(_ button: HardwareButton) async throws {
        try await input("press", "\(button)") { try await device.press(button) }
    }

    // MARK: Queries

    /// The element of any type whose test identifier is `identifier`.
    public subscript(id identifier: String) -> AppElement {
        AppElement(app: self, query: .identifier(identifier), path: "app[id: \"\(identifier)\"]")
    }

    public func element(_ query: ElementQuery) -> AppElement {
        AppElement(app: self, query: query, path: "app.element(\(query))")
    }

    public func elements(_ query: ElementQuery) -> ElementCollection {
        ElementCollection(app: self, query: query, path: "app.elements(\(query))")
    }

    public func descendants(matching type: ElementType) -> ElementCollection {
        ElementCollection(app: self, query: .type(type), path: "app.descendants(matching: .\(type))")
    }

    /// Prints how to attach, and publishes a session file for tools (see
    /// ``DebugSessions``), until a debugger attaches.
    private func waitForDebugger(timeout: Duration) async throws {
        let attach = process.debuggerAttach ?? DebuggerAttach(instructions: "  Attach a debugger to \(holds.name).", command: [])
        let session = DebugSessions.publish(DebugSessions.Session(
            platform: device.platformID,
            app: artifact.identifier,
            device: device.name,
            pid: process.processIdentifier,
            command: attach.command,
            instructions: attach.instructions,
            ownerProcessIdentifier: ProcessInfo.processInfo.processIdentifier
        ))
        defer { DebugSessions.withdraw(session) }
        try await holds.waitForDebugger(timeout: timeout, instructions: attach.instructions)
        transcript.record("debugger attached")
    }

    private func waitUntilReady(timeout: Duration) async throws {
        var frontmost = "nothing"
        let clock = ContinuousClock()
        var goneSince: ContinuousClock.Instant?
        let ready = try await Polling.until(timeout, every: .milliseconds(50), holds: holds) { () -> Bool? in
            let root = try? await snapshot(maxDepth: 1)
            // An app that crashed while starting won't become ready. (A moment's
            // grace, since a process may take one to show up.)
            if root.map({ $0.isUnanswered || !process.owns($0) }) ?? true, await processState == .notRunning {
                let since = goneSince ?? clock.now
                goneSince = since
                if clock.now - since >= .seconds(1) {
                    throw UIDriverError(.appExited, "\(holds.name) exited while it was launching. It may have crashed.")
                }
            } else {
                goneSince = nil
            }
            guard let root else {
                return nil
            }
            frontmost = [root.appIdentifier, root.label?.trimmingCharacters(in: .whitespaces), root.processIdentifier.map { "pid \($0)" }]
                .compactMap { $0 }
                .first { !$0.isEmpty } ?? root.platformRole
            return process.owns(root) && !root.children.isEmpty ? true : nil
        }
        guard ready != nil else {
            // Something else in front, like a system alert a test left open, says why.
            var detail = ""
            if let root = try? await device.snapshot(maxDepth: 16), !process.owns(root) {
                let labeled = root.allElements.dropFirst().filter { $0.label != nil }.prefix(8).map { "  " + $0.summary }
                if !labeled.isEmpty {
                    detail = " It shows:\n" + labeled.joined(separator: "\n")
                }
            }
            throw UIDriverError(.appNotReady, "\(holds.name) wasn't frontmost with content within \(timeout). Frontmost: \(frontmost).\(detail)")
        }
    }

    private func collection(_ type: ElementType, _ name: String) -> ElementCollection {
        ElementCollection(app: self, query: .type(type), path: "app.\(name)")
    }
}

/// Elements matching a query.
public struct ElementCollection: Sendable, CustomStringConvertible {

    public let app: RunningApp
    public let query: ElementQuery
    let path: String
    private let scope: AppElement?
    private let childrenOnly: Bool

    init(app: RunningApp, query: ElementQuery, path: String, scope: AppElement? = nil, childrenOnly: Bool = false) {
        self.app = app
        self.query = query
        self.path = path
        self.scope = scope
        self.childrenOnly = childrenOnly && scope != nil
    }

    public var description: String {
        path
    }

    public var first: AppElement {
        element(query, "\(path).first")
    }

    /// The first element whose identifier, label, or title is `key`.
    public subscript(_ key: String) -> AppElement {
        element(query.and(.key(key)), "\(path)[\"\(key)\"]")
    }

    public subscript(id identifier: String) -> AppElement {
        element(query.and(.identifier(identifier)), "\(path)[id: \"\(identifier)\"]")
    }

    public subscript(label label: String) -> AppElement {
        element(query.and(.label(label)), "\(path)[label: \"\(label)\"]")
    }

    public func matching(_ other: ElementQuery) -> ElementCollection {
        ElementCollection(app: app, query: query.and(other), path: "\(path).matching(\(other))", scope: scope, childrenOnly: childrenOnly)
    }

    public func element(boundBy index: Int) -> AppElement {
        AppElement(app: app, query: query, index: index, path: "\(path).element(boundBy: \(index))", scope: scope, childrenOnly: childrenOnly)
    }

    /// Elements that also have a descendant matching `query`, like rows
    /// containing a particular label.
    public func containing(_ query: ElementQuery) -> ElementCollection {
        ElementCollection(app: app, query: self.query.and(.containing(query)), path: "\(path).containing(\(query))", scope: scope, childrenOnly: childrenOnly)
    }

    /// The matching elements on screen right now.
    public func snapshots() async throws -> [ElementSnapshot] {
        matches(in: try await app.snapshot())
    }

    /// One element per match on screen right now, by index.
    public func elements() async throws -> [AppElement] {
        try await (0 ..< count()).map { element(boundBy: $0) }
    }

    public func count() async throws -> Int {
        try await snapshots().count
    }

    /// Waits until the matching elements satisfy `condition` (a count, say)
    /// and returns them.
    @discardableResult
    public func wait(
        until condition: QueryCondition,
        timeout: Duration? = nil,
        fileID: String = #fileID,
        filePath: String = #filePath,
        line: Int = #line,
        column: Int = #column
    ) async throws -> [ElementSnapshot] {
        let timeout = timeout ?? app.timeout
        var last: [ElementSnapshot] = []
        let met = try await Polling.until(timeout, every: app.device.capabilities.pollInterval, holds: app.holds) { () -> Bool? in
            last = try await snapshots()
            return condition.isSatisfied(last) ? true : nil
        }
        guard met != nil else {
            let observed = last.prefix(10).map { "  " + $0.summary }.joined(separator: "\n")
            throw UIDriverError(
                .conditionTimedOut,
                "\(path) did not \(condition) within \(timeout). Found \(last.count)\(last.isEmpty ? "." : ":\n" + observed)",
                callSite: CallSite(fileID: fileID, filePath: filePath, line: line, column: column)
            )
        }
        return last
    }

    func matches(in root: ElementSnapshot) -> [ElementSnapshot] {
        guard app.process.owns(root) else { return [] }
        guard let scope else {
            return query.matches(in: root)
        }
        guard let parent = scope.locate(in: root) else { return [] }
        return childrenOnly ? parent.element.children.filter(query.matches) : query.matches(in: parent.element)
    }

    private func element(_ query: ElementQuery, _ path: String) -> AppElement {
        AppElement(app: app, query: query, path: path, scope: scope, childrenOnly: childrenOnly)
    }
}

/// Where an app is in its lifecycle.
public enum AppState: Sendable, Hashable, CustomStringConvertible {

    case notRunning
    /// Running, but another app (or the home screen) is in front. Includes an
    /// app the system suspended in the background, as iOS does.
    case runningBackground
    case runningForeground
    /// Stopped in front without a debugger (launched waiting for one, say).
    case suspended
    case pausedInDebugger

    public var description: String {
        switch self {
        case .notRunning: "not running"
        case .runningBackground: "running in the background"
        case .runningForeground: "running in the foreground"
        case .suspended: "suspended"
        case .pausedInDebugger: "paused in a debugger"
        }
    }
}

/// A device setting a test changed through ``RunningApp``.
public enum DeviceSetting: Sendable, Hashable {

    case appearance
    case orientation
    case location
    case permission(AppPermission)
}

/// Hears about what happens to a ``RunningApp`` after launch, so a test
/// integration can follow relaunches and restore device settings.
public protocol RunningAppObserver: AnyObject, Sendable {

    func app(_ app: RunningApp, didRelaunchAs relaunched: RunningApp)
    /// Called before `setting` changes, while it still has its old value.
    func app(_ app: RunningApp, willChange setting: DeviceSetting) async
}
