import BridgeCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import UIDriver

/// One Android device (an emulator, or any device adb can reach). Apps go
/// through `am` and `pm`. The screen and input go through UIDriver's
/// on-device agent (``AndroidAgent``) when it's running, and otherwise
/// through the SDK's own tools: `uiautomator dump` for the screen, `input`
/// for touch and keys.
public final class AndroidDevice: Device, Sendable {

    struct DebugSession {

        var proxy: JDWPDebugProxy
        var forwardedPort: UInt16
    }

    static let deleteKey = 67
    static let controlLeftKey = 113
    /// `KeyEvent.META_CTRL_ON | META_CTRL_LEFT_ON`.
    static let controlMeta = 0x1000 | 0x2000

    public let id: String
    public let name: String
    public let serial: String
    let sdk: AndroidSDK
    /// How long the UI must go without accessibility events before an agent
    /// snapshot describes it.
    let idleWindow: Duration
    let debugSessions = Locked<[Int32: DebugSession]>([:])
    private let agent = Locked<AndroidAgent?>(nil)
    /// Screen density in dpi (`wm density`), read when the device is prepared.
    let density = Locked<Double>(420)
    /// Packages this device gave a locale, so a later launch without one resets it.
    let localizedPackages = Locked<Set<String>>([])

    public var platformID: String {
        "android"
    }

    /// Both the agent and uiautomator wait for the app to go idle before they
    /// describe it, so one snapshot is enough to act on. A dump takes a couple
    /// of seconds, and an agent snapshot a few milliseconds plus the idle window.
    public var capabilities: DeviceCapabilities {
        DeviceCapabilities(
            needsStableFrames: false,
            hasNativeHitTest: false,
            verifiesTyping: false,
            defaultTimeout: isUsingAgent ? .seconds(10) : .seconds(15),
            pollInterval: isUsingAgent ? .milliseconds(100) : .milliseconds(250),
            launchTimeout: .seconds(60),
            // 48 dp, in pixels.
            minimumTouchTarget: 48 * density.value / 160
        )
    }

    // MARK: Agent

    /// Whether the screen and input go through the on-device agent.
    public var isUsingAgent: Bool {
        agent.value != nil
    }

    /// Whether every debuggable app launches behind a JDWP proxy, not only apps
    /// launched waiting for a debugger.
    let debugProxyForEveryLaunch: Bool

    public init(
        id: String,
        name: String,
        serial: String,
        sdk: AndroidSDK,
        idleWindow: Duration = .milliseconds(150),
        debugProxyForEveryLaunch: Bool = false
    ) {
        self.id = id
        self.name = name
        self.serial = serial
        self.sdk = sdk
        self.idleWindow = idleWindow
        self.debugProxyForEveryLaunch = debugProxyForEveryLaunch
    }

    /// `am`'s `--esa` splits its value on commas. `\,` is a literal comma.
    static func stringArrayExtra(_ values: [String]) -> String {
        values.map { $0.replacingOccurrences(of: ",", with: "\\,") }.joined(separator: ",")
    }

    /// Android key codes (`KeyEvent.KEYCODE_*`) and the meta state to hold.
    static func keyCode(for key: KeyboardKey) -> (code: Int, meta: Int) {
        switch key {
        case .returnKey: (66, 0)
        case .delete: (deleteKey, 0)
        case .escape: (111, 0)
        case .tab: (61, 0)
        case .space: (62, 0)
        case .moveToEnd: (123, 0)
        case .upArrow: (19, 0)
        case .downArrow: (20, 0)
        case .leftArrow: (21, 0)
        case .rightArrow: (22, 0)
        case .selectAll: (29, controlMeta)
        case .forwardDelete: (112, 0)
        case .home: (122, 0)
        case .end: (123, 0)
        case .pageUp: (92, 0)
        case .pageDown: (93, 0)
        case let .character(character): (characterKeyCode(character) ?? 0, 0)
        }
    }

    /// `KEYCODE_A`… for letters, `KEYCODE_0`… for digits, and common punctuation.
    static func characterKeyCode(_ character: Character) -> Int? {
        let lower = Character(character.lowercased())
        if let ascii = lower.asciiValue, ("a" ... "z").contains(lower) {
            return 29 + Int(ascii - Character("a").asciiValue!)
        }
        if let ascii = lower.asciiValue, ("0" ... "9").contains(lower) {
            return 7 + Int(ascii - Character("0").asciiValue!)
        }
        let punctuation: [Character: Int] = [
            " ": 62, ",": 55, ".": 56, "-": 69, "=": 70, "[": 71, "]": 72, "\\": 73, ";": 74, "'": 75, "/": 76, "`": 68,
        ]
        return punctuation[lower]
    }

    /// `KeyEvent.META_*` for `modifiers`.
    static func metaState(for modifiers: KeyModifiers) -> Int {
        var meta = 0
        if modifiers.contains(.shift) { meta |= 0x1 | 0x40 }
        if modifiers.contains(.control) { meta |= controlMeta }
        if modifiers.contains(.option) { meta |= 0x2 | 0x10 }
        if modifiers.contains(.command) { meta |= 0x10000 | 0x20000 }
        return meta
    }

    // MARK: Apps

    public func install(_ artifact: AppArtifact) async throws {
        guard let apk = artifact.location else {
            return
        }
        // -r: replace, -t: allow test-only packages.
        _ = try await sdk.adb(["install", "-r", "-t", apk.path], serial: serial, timeout: .seconds(300))
    }

    public func activate(_ process: LaunchedProcess, artifact: AppArtifact) async throws {
        guard artifact.identifier == process.appIdentifier, let expectedPID = process.processIdentifier,
              try await pid(of: artifact.identifier) == expectedPID else {
            throw UIDriverError(.appNotReady, "\(process.appIdentifier)'s original process is no longer running on \(name)")
        }
        guard let activity = artifact.entryPoint else {
            throw UIDriverError(.unsupported, "\(artifact.identifier) has no activity to activate")
        }
        let output = try await sdk.shell(serial, [
            "am", "start", "-W", "--activity-reorder-to-front", "-n", "\(artifact.identifier)/\(activity)",
        ])
        guard AndroidSDK.activityManagerError(in: output) == nil, try await pid(of: artifact.identifier) == expectedPID else {
            throw UIDriverError(.appNotReady, "\(artifact.identifier) did not activate with its original process on \(name): \(output)")
        }
    }

    /// Environment entries become string intent extras (`--es`), and arguments
    /// the string-array extra `arguments`, since Android apps have neither.
    /// With `waitForDebugger`, the app starts with `-D` (it waits for a JDWP
    /// debugger) and a JDWP proxy is set up for the debugger to attach to.
    public func launch(_ artifact: AppArtifact, options: LaunchOptions) async throws -> LaunchedProcess {
        guard let activity = artifact.entryPoint else {
            throw UIDriverError(
                .launchFailed,
                "\(artifact.identifier) has no activity to start. Use AppArtifact.android(apk:package:activity:)."
            )
        }
        let package = artifact.identifier
        _ = try await sdk.shell(serial, ["am", "force-stop", package])
        try await applyLocale(options.locale, to: package)
        // -W waits for the activity to draw, which never happens while waiting for a debugger.
        var command = ["am", "start", options.waitForDebugger ? "-D" : "-W", "-n", "\(package)/\(activity)"]
        for (key, value) in options.environment.sorted(by: { $0.key < $1.key }) {
            command += ["--es", key, value]
        }
        if !options.arguments.isEmpty {
            command += ["--esa", "arguments", Self.stringArrayExtra(options.arguments)]
        }
        let output = try await sdk.shell(serial, command)
        if let error = AndroidSDK.activityManagerError(in: output) {
            throw UIDriverError(.launchFailed, "`am start` failed: \(error)")
        }
        guard let pid = try await Polling.until(.seconds(15), every: .milliseconds(100), { try await self.pid(of: package) }) else {
            throw UIDriverError(.launchFailed, "\(package) didn't start on \(name)")
        }
        let liveness = AndroidProcessState(device: self, package: package, pid: pid)
        guard options.waitForDebugger || debugProxyForEveryLaunch else {
            return LaunchedProcess(appIdentifier: package, processIdentifier: pid, state: liveness)
        }
        if !options.waitForDebugger {
            // UIDRIVER_ANDROID_DEBUG_PROXY: put every debuggable app behind the
            // JDWP proxy, so a debugger attached mid-test (through it) holds waits.
            guard try await isDebuggable(package) else {
                return LaunchedProcess(appIdentifier: package, processIdentifier: pid, state: liveness)
            }
        }
        let forwarded = try await sdk.adb(["forward", "tcp:0", "jdwp:\(pid)"], serial: serial)
            .output
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard let upstream = UInt16(forwarded) else {
            throw UIDriverError(.launchFailed, "`adb forward … jdwp:\(pid)` didn't return a port: \(forwarded)")
        }
        let proxy = try JDWPDebugProxy(upstreamPort: upstream) { await liveness.isAlive() }
        debugSessions.withLock { $0[pid] = DebugSession(proxy: proxy, forwardedPort: upstream) }
        if !options.waitForDebugger {
            Notices.post("\(package) (pid \(pid)) on \(name) can be debugged mid-test: jdb -attach localhost:\(proxy.port)")
        }
        return LaunchedProcess(
            appIdentifier: package,
            processIdentifier: pid,
            state: proxy,
            debuggerAttach: DebuggerAttach(
                instructions: """
                  Attach with:  jdb -attach localhost:\(proxy.port)
                  or an IDE's "Remote JVM Debug" configuration for localhost:\(proxy.port).
                """,
                command: ["jdb", "-attach", "localhost:\(proxy.port)"]
            )
        )
    }

    public func terminate(_ process: LaunchedProcess) async throws {
        _ = try await sdk.shell(serial, ["am", "force-stop", process.appIdentifier], allowFailure: true)
        if let pid = process.processIdentifier, let session = debugSessions.withLock({ $0.removeValue(forKey: pid) }) {
            session.proxy.stop()
            _ = try? await sdk.adb(["forward", "--remove", "tcp:\(session.forwardedPort)"], serial: serial, allowFailure: true)
        }
    }

    // MARK: Screen contents

    public func snapshot(maxDepth: Int) async throws -> ElementSnapshot {
        let document = try await withAgent(.deviceUnavailable, repeatable: true) {
            try await $0.snapshot(maxDepth: maxDepth, idle: idleWindow, idleTimeout: .seconds(3))
        }
        if let document {
            return try UIAutomatorHierarchy.parse(document: document)
        }
        let output = try await sdk.adb(["exec-out", "uiautomator", "dump", "/dev/tty"], serial: serial, allowFailure: true).output
        return try UIAutomatorHierarchy.parse(output)
    }

    public func screenshot() async throws -> Data {
        if let png = try await withAgent(.deviceUnavailable, repeatable: true, { try await $0.screenshot() }) {
            return png
        }
        return try await sdk.adb(["exec-out", "screencap", "-p"], serial: serial).standardOutput
    }

    // MARK: Input (pixels, the coordinate space snapshots report)

    public func tap(at point: CGPoint, holdFor duration: Duration) async throws {
        if try await withAgent(.inputFailed, { try await $0.tap(x: point.x, y: point.y, hold: duration) }) != nil {
            return
        }
        let x = pixel(point.x)
        let y = pixel(point.y)
        if duration >= .milliseconds(400) {
            _ = try await sdk.shell(serial, ["input", "swipe", x, y, x, y, milliseconds(duration)])
        } else {
            _ = try await sdk.shell(serial, ["input", "tap", x, y])
        }
    }

    public func drag(from start: CGPoint, to end: CGPoint, duration: Duration) async throws {
        if try await withAgent(.inputFailed, { try await $0.drag(from: start, to: end, duration: duration) }) != nil {
            return
        }
        _ = try await sdk.shell(
            serial,
            ["input", "swipe", pixel(start.x), pixel(start.y), pixel(end.x), pixel(end.y), milliseconds(duration)]
        )
    }

    /// Through the agent: any text. ASCII (with newlines) is typed as key
    /// presses. Anything else is inserted at the focused field's cursor with
    /// the accessibility set-text action. Without it: `input text`, which types
    /// single-line ASCII and reads `%s` as a space.
    public func typeText(_ text: String) async throws {
        if try await withAgent(.inputFailed, { try await $0.type(text) }) != nil {
            return
        }
        guard text.allSatisfy({ $0.isASCII && !$0.isNewline }) else {
            throw UIDriverError(.unsupported, "`input text` types single-line ASCII, so it can't type \"\(text)\" without UIDriver's agent")
        }
        _ = try await sdk.shell(serial, ["input", "text", text.replacingOccurrences(of: " ", with: "%s")])
    }

    public func deleteBackward(count: Int) async throws {
        guard count > 0 else {
            return
        }
        if try await withAgent(.inputFailed, { try await $0.key(Self.deleteKey, repeat: count) }) != nil {
            return
        }
        var remaining = count
        while remaining > 0 {
            let batch = min(remaining, 50)
            _ = try await sdk.shell(serial, ["input", "keyevent"] + Array(repeating: "\(Self.deleteKey)", count: batch))
            remaining -= batch
        }
    }

    public func press(_ key: KeyboardKey) async throws {
        try await press(key, modifiers: [])
    }

    public func press(_ key: KeyboardKey, modifiers: KeyModifiers) async throws {
        var (code, meta) = Self.keyCode(for: key)
        guard code != 0 else {
            throw UIDriverError(.unsupported, "\(key) has no Android key code")
        }
        meta |= Self.metaState(for: modifiers)
        if try await withAgent(.inputFailed, { try await $0.key(code, meta: meta) }) != nil {
            return
        }
        guard meta == 0 || meta == Self.controlMeta else {
            throw UIDriverError(.unsupported, "Keys with modifiers other than Control need UIDriver's agent")
        }
        let command = meta == 0 ? ["input", "keyevent", "\(code)"] : ["input", "keycombination", "\(Self.controlLeftKey)", "\(code)"]
        _ = try await sdk.shell(serial, command)
    }

    public func press(_ button: HardwareButton) async throws {
        let code = switch button {
        case .home: 3
        case .back: 4
        // The power button: Android's side button.
        case .lock, .side: 26
        case .volumeUp: 24
        case .volumeDown: 25
        case .siri, .applePay: throw UIDriverError(.unsupported, "Android devices have no \(button) button")
        }
        if try await withAgent(.inputFailed, { try await $0.key(code) }) != nil {
            return
        }
        _ = try await sdk.shell(serial, ["input", "keyevent", "\(code)"])
    }

    /// Clicks the clickable element at `point` through accessibility, without a
    /// touch. Needs the agent.
    public func accessibilityActivate(at point: CGPoint) async throws {
        if try await withAgent(.inputFailed, { try await $0.activate(x: point.x, y: point.y) }) != nil {
            return
        }
        throw UIDriverError(.unsupported, "\(name) can activate elements through accessibility only with UIDriver's agent")
    }

    /// Builds, installs, and starts the agent if needed (a quick check when it's
    /// already serving). If it can't run, the device keeps using adb's tools.
    func startAgent() async {
        if let output = try? await sdk.shell(serial, ["wm", "density"], allowFailure: true),
           let number = output.split(whereSeparator: { !$0.isNumber }).last.flatMap({ Double($0) }), number > 0
        {
            density.value = number
        }
        do {
            if let agent = agent.value {
                try await agent.ensureRunning()
                return
            }
            let build = try await AndroidAgentBuild.product(sdk: sdk)
            let agent = AndroidAgent(serial: serial, deviceName: name, sdk: sdk, build: build)
            try await agent.ensureRunning()
            self.agent.value = agent
        } catch {
            await stopUsingAgent(because: "\(error)")
        }
    }

    func pid(of package: String) async throws -> Int32? {
        // `pidof` fails when there's no such process. So does adb without a
        // device, which has to be told apart.
        let result = try await sdk.adb(["shell", "pidof \(AndroidSDK.quote(package)); true"], serial: serial)
        return result.output.split(whereSeparator: \.isWhitespace).first.flatMap { Int32($0) }
    }

    /// Whether `pid` is still the process it was when `package` was launched.
    /// Throws if the device doesn't answer.
    func isRunning(_ pid: Int32, package: String) async throws -> Bool {
        let result = try await sdk.adb(["shell", "cat /proc/\(pid)/cmdline 2>/dev/null; true"], serial: serial)
        return Self.isCommandLine(result.output, of: package)
    }

    /// Whether `/proc/<pid>/cmdline` is that of an app's process. (Empty: there's
    /// no such process.) Asking by name (`pidof`) isn't reliable: a process goes
    /// by `<pre-initialized>` for a moment while its app starts.
    static func isCommandLine(_ commandLine: String, of package: String) -> Bool {
        let name = commandLine.prefix { $0 != "\0" && !$0.isWhitespace }
        return name == package || name.hasPrefix("\(package):") || name == "<pre-initialized>"
    }

    /// Falls back to adb's tools for the rest of the run. `uiautomator dump`
    /// can't connect while the agent holds UiAutomation, so it's stopped.
    private func stopUsingAgent(because reason: String) async {
        let running = agent.withLock { agent in defer { agent = nil }
            return agent
        }
        Notices.post("\(name) is using `uiautomator dump` and `input` (slower) instead of UIDriver's agent: \(reason)")
        if let running {
            await running.stop()
        } else {
            _ = try? await sdk.shell(serial, ["am", "force-stop", AndroidAgent.package], allowFailure: true)
        }
    }

    /// Runs `body` with the agent, or returns `nil` when the device isn't using
    /// it (the caller then uses adb's tools). A broken connection restarts the
    /// agent and retries once. If that fails, the device stops using it. A
    /// command the agent performed and reported failed throws `kind`.
    ///
    /// Input that the agent may have performed before its connection broke
    /// isn't sent again, which could tap or type twice: that throws `kind`,
    /// too. `repeatable` says that `body` only reads, or sets something to a
    /// value, so doing it twice is the same as once.
    func withAgent<Result>(
        _ kind: UIDriverError.Kind,
        repeatable: Bool = false,
        _ body: (AndroidAgent) async throws -> Result
    ) async throws -> Result? {
        guard let agent = agent.value else {
            return nil
        }
        for attempt in 1 ... 2 {
            do {
                return try await body(agent)
            } catch let error as AndroidAgent.CommandError {
                throw UIDriverError(kind, "\(error)")
            } catch let error as CancellationError {
                // The test was stopped. Nothing's wrong with the agent.
                throw error
            } catch {
                let mayHavePerformed = !repeatable && (error as? AndroidAgent.TransportError)?.wasSent == true
                guard attempt == 1 || mayHavePerformed else {
                    await stopUsingAgent(because: "\(error)")
                    return nil
                }
                do {
                    try await agent.ensureRunning()
                } catch let error as CancellationError {
                    throw error
                } catch {
                    await stopUsingAgent(because: "\(error)")
                    if !mayHavePerformed {
                        return nil
                    }
                }
                if mayHavePerformed {
                    throw UIDriverError(kind, "\(name)'s agent stopped answering during this action, which may or may not have happened: \(error)")
                }
            }
        }
        return nil
    }

    private func pixel(_ value: CGFloat) -> String {
        "\(Int(value.rounded()))"
    }

    private func milliseconds(_ duration: Duration) -> String {
        "\(Int(duration / .milliseconds(1)))"
    }
}

/// Whether an app's process is still alive, checked at most once a second. There's no debugger in the picture, so it's either running or not.
final class AndroidProcessState: TargetStateProvider {

    /// Throws if it can't tell.
    private let isRunning: @Sendable () async throws -> Bool
    private let checked = Locked<(alive: Bool, at: ContinuousClock.Instant)?>(nil)

    convenience init(device: AndroidDevice, package: String, pid: Int32) {
        self.init { try await device.isRunning(pid, package: package) }
    }

    init(isRunning: @escaping @Sendable () async throws -> Bool) {
        self.isRunning = isRunning
    }

    func currentState() async -> TargetState {
        await isAlive() ? .running : .notRunning
    }

    func isAlive() async -> Bool {
        let last = checked.value
        // A process that ended stays ended.
        if let last, !last.alive || ContinuousClock.now - last.at < .seconds(1) {
            return last.alive
        }
        do {
            let alive = try await isRunning()
            checked.value = (alive, ContinuousClock.now)
            return alive
        } catch {
            // adb didn't answer, or the test was cancelled. That's no news of the app.
            return true
        }
    }
}
