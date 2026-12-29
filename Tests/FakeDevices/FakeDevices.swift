import BridgeCore
import Foundation
import UIDriver
#if canImport(ImageIO)
import CoreGraphics
import ImageIO
#endif

/// An in-memory backend: a whole `DevicePlatform` + `Device` that simulates
/// the demo app (a counter, a name field, a greeting). It shows what a backend
/// implements, and tests UIDriver without any simulator or emulator.
public final class FakePlatform: DevicePlatform {

    public let id: String
    public let displayName: String
    public let capabilities: DeviceCapabilities
    public let leases = Locked(0)
    private let pool: ResourcePool<FakeProvider>

    public init(id: String, capabilities: DeviceCapabilities = .fake(), devices: Int = 2, dropsKeys: Bool = false) {
        self.id = id
        self.displayName = "Fake \(id)"
        self.capabilities = capabilities
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("fake-devices-\(UUID().uuidString)")
        pool = ResourcePool(
            provider: FakeProvider(platformID: id, count: devices, capabilities: capabilities, dropsKeys: dropsKeys),
            configuration: .init(capacity: devices, lockDirectory: directory, namespace: id)
        )
    }

    public func isAtCapacity() async -> Bool {
        await pool.isAtCapacity
    }

    public func hasWaitingLeases() async -> Bool {
        await pool.hasWaitingLeases
    }

    public func lease(owner: String) async throws -> DeviceLease {
        leases.withLock { $0 += 1 }
        let lease = try await pool.lease(owner: owner)
        return DeviceLease(device: lease.resource) { await lease.release() }
    }

    public func summary() async throws -> String {
        try await pool.summary()
    }
}

public extension DeviceCapabilities {

    static func fake(needsStableFrames: Bool = false, hasNativeHitTest: Bool = false, verifiesTyping: Bool = false) -> Self {
        Self(
            needsStableFrames: needsStableFrames,
            hasNativeHitTest: hasNativeHitTest,
            verifiesTyping: verifiesTyping,
            defaultTimeout: .seconds(1),
            pollInterval: .milliseconds(10),
            launchTimeout: .seconds(1)
        )
    }
}

final class FakeProvider: ResourceProvider {

    let devices: [FakeDevice]

    var exhaustedDescription: String {
        "All fake devices are leased."
    }

    init(platformID: String, count: Int, capabilities: DeviceCapabilities, dropsKeys: Bool) {
        devices = (1 ... count).map {
            FakeDevice(
                id: "\(platformID)-\($0)-\(UUID().uuidString.prefix(8))",
                platformID: platformID,
                capabilities: capabilities,
                dropsKeys: dropsKeys
            )
        }
    }

    func candidates(maxAge: Duration) async throws -> [ResourceCandidate] {
        devices.map { ResourceCandidate(id: $0.id, name: $0.name, isWarm: true) }
    }

    func create(owner: String) async throws -> ResourceCandidate? {
        nil
    }

    func prepare(_ candidate: ResourceCandidate) async throws -> FakeDevice {
        devices.first { $0.id == candidate.id }!
    }

    func cleanUp(_ candidate: ResourceCandidate, policy: CleanupPolicy) -> String? {
        nil
    }

    func summary(capacity: Int) async throws -> String {
        "\(devices.count) fake devices"
    }
}

/// The simulated app's state, and the device around it.
public final class FakeDevice: Device, OnScreenKeyboardTyping, @unchecked Sendable {

    struct AppState {

        var running = false
        var frontmost = false
        var count = 0
        var name = ""
        var focused = false
        var covered = false
        var launches = 0
        var installs = 0
        var onScreenTyping = 0
        var pid: Int32 = 1000
        var showcase = false
        var launchOptions = LaunchOptions()
        // The showcase screen
        var notifications = false
        var volume = 0.5
        var quantity = 1
        var listOffset: CGFloat = 0
        var permissionPrompt = false
    }

    /// Device-wide state that outlives app launches.
    struct DeviceState {

        var appearance = DeviceAppearance.light
        var orientation = DeviceOrientation.portrait
        var location: DeviceLocation?
        var permissions: [String: PermissionState] = [:]
        var clipboard: String?
        var gestures: [TouchGesture] = []
        var keys: [(KeyboardKey, KeyModifiers)] = []
        var openedURLs: [URL] = []
        var installed = true
        var recordings = 0
        /// What the app's idle beacon reports busy. Empty is idle.
        var busy: [String] = []
        /// The address the last launch's beacon was given, if it was asked to serve.
        var idleAddress: String?
        /// Whether the fake app links the beacon at all.
        var hasIdleBeacon = true
        var idleQueries = 0
        /// Added to the app's screen, on top.
        var extraElements: [ElementSnapshot] = []
        /// Whether the app has stopped answering requests.
        var isUnanswering = false
        /// Whether the app crashes as soon as it's launched.
        var crashesAtLaunch = false
    }

    // Showcase layout
    static let screen = CGRect(x: 0, y: 0, width: 400, height: 800)
    static let switchFrame = CGRect(x: 20, y: 100, width: 360, height: 44)
    static let sliderFrame = CGRect(x: 20, y: 160, width: 360, height: 30)
    static let stepperFrame = CGRect(x: 20, y: 210, width: 200, height: 44)
    public static let listFrame = CGRect(x: 0, y: 300, width: 400, height: 300)
    static let rowHeight: CGFloat = 50
    static let rows = 30
    static let permissionButton = CGRect(x: 20, y: 640, width: 360, height: 44)
    static let tinyButton = CGRect(x: 20, y: 700, width: 20, height: 20)

    public let id: String
    public let platformID: String
    public let capabilities: DeviceCapabilities
    let state = Locked(AppState())
    let device = Locked(DeviceState())
    let target = FakeState()
    let dropsKeys: Bool

    public var name: String {
        "Fake \(id.prefix(12))"
    }

    public var launches: Int {
        state.value.launches
    }

    public var installs: Int {
        state.value.installs
    }

    public var onScreenTyping: Int {
        state.value.onScreenTyping
    }

    public var appearanceSetting: DeviceAppearance {
        device.value.appearance
    }

    public var orientationSetting: DeviceOrientation {
        device.value.orientation
    }

    public var locationSetting: DeviceLocation? {
        device.value.location
    }

    public var gestures: [TouchGesture] {
        device.value.gestures
    }

    public var openedURLs: [URL] {
        device.value.openedURLs
    }

    public var lastLaunchOptions: LaunchOptions {
        state.value.launchOptions
    }

    /// Makes the app's idle beacon report busy for `reasons` (empty: idle).
    public func setBusy(_ reasons: [String]) {
        device.withLock { $0.busy = reasons }
    }

    /// Whether the fake app links the idle beacon.
    public func setHasIdleBeacon(_ hasBeacon: Bool) {
        device.withLock { $0.hasIdleBeacon = hasBeacon }
    }

    public var idleAddress: String? {
        device.value.idleAddress
    }

    public func idleEndpoint() async throws -> IdleEndpoint? {
        let address = "fake-idle-\(UUID().uuidString.prefix(8))"
        return IdleEndpoint(address: address) { [self] in
            let state = device.value
            guard state.hasIdleBeacon, state.idleAddress == address else {
                throw IdleChannelError("Nothing serves \(address)")
            }
            return FakeIdleChannel(device: self)
        }
    }

    public func permission(_ permission: AppPermission) -> PermissionState? {
        device.value.permissions["\(permission)"]
    }

    init(id: String, platformID: String, capabilities: DeviceCapabilities, dropsKeys: Bool) {
        self.id = id
        self.platformID = platformID
        self.capabilities = capabilities
        self.dropsKeys = dropsKeys
    }

    /// Ends the app as a crash would.
    public func crash() {
        state.withLock { $0.running = false
            $0.frontmost = false
        }
        target.state.value = .notRunning
    }

    public func setCrashesAtLaunch(_ crashes: Bool) {
        device.withLock { $0.crashesAtLaunch = crashes }
    }

    /// Stops the app answering, as a blocked main thread does.
    public func setUnanswering(_ isUnanswering: Bool) {
        device.withLock { $0.isUnanswering = isUnanswering }
    }

    /// Puts `elements` on the app's screen, on top of the others.
    public func add(_ elements: ElementSnapshot...) {
        device.withLock { $0.extraElements += elements }
    }

    /// How often the app's idle beacon was asked.
    public var idleQueries: Int {
        device.value.idleQueries
    }

    /// Covers the screen with an overlay, so taps land on it.
    public func cover(_ covered: Bool) {
        state.withLock { $0.covered = covered }
    }

    /// Pauses the app as a debugger would.
    public func pause(_ paused: Bool) {
        target.state.value = paused ? .pausedInDebugger : .runningUnderDebugger
    }

    public func install(_ artifact: AppArtifact) async throws {
        state.withLock { $0.installs += 1 }
    }

    public func launch(_ artifact: AppArtifact, options: LaunchOptions) async throws -> LaunchedProcess {
        let pid = state.withLock { state -> Int32 in
            state = AppState(
                running: true,
                frontmost: true,
                count: Int(options.environment["START_COUNT"] ?? "") ?? 0,
                launches: state.launches + 1,
                installs: state.installs,
                pid: state.pid + 1,
                showcase: options.arguments.contains("-Showcase"),
                launchOptions: options
            )
            return state.pid
        }
        device.withLock { $0.idleAddress = options.environment[IdleEndpoint.environmentKey] }
        target.state.value = options.waitForDebugger ? .suspended : .running
        if device.value.crashesAtLaunch {
            crash()
        }
        if options.waitForDebugger {
            // A fake debugger attaches shortly after.
            _ = Task { [target] in
                try await Task.sleep(for: .milliseconds(100))
                target.state.value = .runningUnderDebugger
            }
        }
        return LaunchedProcess(
            appIdentifier: artifact.identifier,
            processIdentifier: pid,
            state: target,
            debuggerAttach: DebuggerAttach(instructions: "  fake-debugger attach \(pid)", command: ["fake-debugger", "\(pid)"])
        )
    }

    public func terminate(_ process: LaunchedProcess) async throws {
        state.withLock { $0.running = false
            $0.frontmost = false
        }
        target.state.value = .notRunning
    }

    public func activate(_ process: LaunchedProcess, artifact: AppArtifact) async throws {
        try state.withLock { state in
            guard state.running, state.pid == process.processIdentifier, artifact.identifier == process.appIdentifier else {
                throw UIDriverError(.appNotReady, "The requested fake process is no longer running")
            }
            state.frontmost = true
        }
    }

    public func snapshot(maxDepth: Int) async throws -> ElementSnapshot {
        let app = state.value
        let device = device.value
        if device.isUnanswering {
            return ElementSnapshot(elementType: .application, processIdentifier: app.pid)
        }
        guard app.frontmost else {
            return ElementSnapshot(
                elementType: .application,
                label: "Home",
                frame: CGRect(x: 0, y: 0, width: 400, height: 800),
                processIdentifier: 1,
                platformRole: "home",
                children: [
                    ElementSnapshot(
                        elementType: .image,
                        label: "Wallpaper",
                        frame: CGRect(x: 0, y: 0, width: 400, height: 800)
                    ),
                ]
            )
        }
        if app.showcase {
            return showcaseSnapshot(app)
        }
        var children = [
            ElementSnapshot(
                elementType: .staticText,
                identifier: "countLabel",
                label: "Count: \(app.count)",
                frame: CGRect(x: 100, y: 100, width: 200, height: 40)
            ),
            ElementSnapshot(
                elementType: .button,
                identifier: "incrementButton",
                label: "Increment",
                frame: CGRect(x: 100, y: 160, width: 200, height: 40)
            ),
            ElementSnapshot(
                elementType: .textField,
                identifier: "nameField",
                value: app.name.isEmpty ? "Name" : app.name,
                placeholder: "Name",
                frame: CGRect(x: 20, y: 220, width: 360, height: 40),
                hasFocus: app.focused
            ),
            ElementSnapshot(
                elementType: .staticText,
                identifier: "greetingLabel",
                label: app.name.isEmpty ? "Hello!" : "Hello, \(app.name)!",
                frame: CGRect(x: 100, y: 280, width: 200, height: 40)
            ),
        ] + device.extraElements
        if app.covered {
            children.append(ElementSnapshot(
                elementType: .other,
                identifier: "overlay",
                frame: CGRect(x: 0, y: 0, width: 400, height: 800),
                platformRole: "Overlay"
            ))
        }
        return ElementSnapshot(
            elementType: .application,
            label: "Demo",
            frame: CGRect(x: 0, y: 0, width: 400, height: 800),
            processIdentifier: app.pid,
            appIdentifier: "dev.example.demo",
            platformRole: "app",
            children: children
        )
    }

    public func screenshot() async throws -> Data {
        Self.blankScreen
    }

    /// A white PNG the size of the screen.
    static let blankScreen: Data = {
        #if canImport(ImageIO)
        let width = Int(screen.width)
        let height = Int(screen.height)
        let context = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(screen)
        let data = NSMutableData()
        let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, context.makeImage()!, nil)
        CGImageDestinationFinalize(destination)
        return data as Data
        #else
        return Data([0x89, 0x50, 0x4E, 0x47])
        #endif
    }()

    public func element(at point: CGPoint) async throws -> ElementSnapshot? {
        try await snapshot(maxDepth: 64).hitTest(point)
    }

    public func tap(at point: CGPoint, holdFor duration: Duration) async throws {
        state.withLock { app in
            guard app.frontmost, !app.covered else { return }
            if app.permissionPrompt {
                // The prompt's buttons. Anything else is behind it.
                if CGRect(x: 60, y: 420, width: 280, height: 44).contains(point) || CGRect(x: 60, y: 470, width: 280, height: 44).contains(point) {
                    app.permissionPrompt = false
                }
                return
            }
            if app.showcase {
                Self.tapShowcase(&app, at: point)
                return
            }
            if CGRect(x: 100, y: 160, width: 200, height: 40).contains(point) {
                app.count += 1
            }
            app.focused = CGRect(x: 20, y: 220, width: 360, height: 40).contains(point)
        }
    }

    public func drag(from start: CGPoint, to end: CGPoint, duration: Duration) async throws {
        try await perform(.drag(from: start, to: end, duration: duration))
    }

    public func perform(_ gesture: TouchGesture) async throws {
        device.withLock { $0.gestures.append(gesture) }
        guard gesture.fingers.count == 1, let start = gesture.fingers[0].first, let end = gesture.fingers[0].last else {
            return
        }
        state.withLock { app in
            guard app.frontmost, app.showcase, !app.permissionPrompt else { return }
            if Self.listFrame.contains(start) {
                let maximum = CGFloat(Self.rows) * Self.rowHeight - Self.listFrame.height
                app.listOffset = min(max(app.listOffset + (start.y - end.y), 0), maximum)
            } else if Self.sliderFrame.insetBy(dx: 0, dy: -10).contains(start) {
                let inset = Self.sliderFrame.height / 2
                app.volume = min(max(Double((end.x - Self.sliderFrame.minX - inset) / (Self.sliderFrame.width - inset * 2)), 0), 1)
            }
        }
    }

    public func press(_ key: KeyboardKey, modifiers: KeyModifiers) async throws {
        device.withLock { $0.keys.append((key, modifiers)) }
    }

    public func accessibilityAdjust(at point: CGPoint, by steps: Int) async throws {
        state.withLock { app in
            if Self.sliderFrame.contains(point) {
                app.volume = min(max(app.volume + Double(steps) * 0.1, 0), 1)
            }
        }
    }

    public func uninstall(_ artifact: AppArtifact) async throws {
        device.withLock { $0.installed = false }
        try await terminate(LaunchedProcess(appIdentifier: artifact.identifier, processIdentifier: nil, state: target))
    }

    public func clearData(_ artifact: AppArtifact) async throws {
        try await terminate(LaunchedProcess(appIdentifier: artifact.identifier, processIdentifier: nil, state: target))
        device.withLock { $0.permissions = [:] }
    }

    public func open(_ url: URL, in app: AppArtifact?) async throws {
        device.withLock { $0.openedURLs.append(url) }
        state.withLock { state in
            guard state.running else { return }
            state.frontmost = true
            // demo://count/<n>
            if url.host == "count", let count = Int(url.lastPathComponent) {
                state.count = count
            }
        }
    }

    public func appearance() async throws -> DeviceAppearance {
        device.value.appearance
    }

    public func setAppearance(_ appearance: DeviceAppearance) async throws {
        device.withLock { $0.appearance = appearance }
    }

    public func orientation() async throws -> DeviceOrientation {
        device.value.orientation
    }

    public func setOrientation(_ orientation: DeviceOrientation) async throws {
        device.withLock { $0.orientation = orientation }
    }

    public func setLocation(_ location: DeviceLocation?) async throws {
        device.withLock { $0.location = location }
    }

    public func setPermission(_ permission: AppPermission, to state: PermissionState, for app: AppArtifact) async throws {
        device.withLock { $0.permissions["\(permission)"] = state }
    }

    public func clipboardText() async throws -> String? {
        device.value.clipboard
    }

    public func setClipboardText(_ text: String) async throws {
        device.withLock { $0.clipboard = text }
    }

    public func systemSnapshot(maxDepth: Int) async throws -> ElementSnapshot {
        guard state.value.permissionPrompt else {
            return try await snapshot(maxDepth: maxDepth)
        }
        return ElementSnapshot(
            elementType: .application,
            label: "System",
            frame: Self.screen,
            processIdentifier: 1,
            appIdentifier: "system",
            platformRole: "system",
            children: [
                ElementSnapshot(elementType: .alert, frame: CGRect(x: 40, y: 300, width: 320, height: 240), children: [
                    ElementSnapshot(elementType: .staticText, label: "“Demo” would like to use the microphone", frame: CGRect(x: 60, y: 320, width: 280, height: 60)),
                    ElementSnapshot(elementType: .button, label: "Allow", frame: CGRect(x: 60, y: 420, width: 280, height: 44)),
                    ElementSnapshot(elementType: .button, label: "Don’t Allow", frame: CGRect(x: 60, y: 470, width: 280, height: 44)),
                ]),
            ]
        )
    }

    public func logs(for process: LaunchedProcess, since date: Date) async throws -> String? {
        "fake log for pid \(process.processIdentifier ?? 0)"
    }

    public func startRecording() async throws -> any ScreenRecording {
        device.withLock { $0.recordings += 1 }
        return FakeRecording()
    }

    // MARK: Showcase screen

    func showcaseSnapshot(_ app: AppState) -> ElementSnapshot {
        let first = Int(app.listOffset / Self.rowHeight)
        let rows = (first ..< min(Self.rows, first + Int(Self.listFrame.height / Self.rowHeight) + 1)).compactMap { index -> ElementSnapshot? in
            let frame = CGRect(
                x: 0,
                y: Self.listFrame.minY + CGFloat(index) * Self.rowHeight - app.listOffset,
                width: 400,
                height: Self.rowHeight
            ).intersection(Self.listFrame)
            guard !frame.isNull, frame.height > 0 else { return nil }
            return ElementSnapshot(elementType: .cell, identifier: "row-\(index + 1)", frame: frame, children: [
                ElementSnapshot(elementType: .staticText, label: "Item \(index + 1)", frame: frame),
            ])
        }
        var children = [
            ElementSnapshot(
                elementType: .switch,
                identifier: "notificationsToggle",
                label: "Notifications",
                value: app.notifications ? "1" : "0",
                frame: Self.switchFrame
            ),
            ElementSnapshot(
                elementType: .slider,
                identifier: "volumeSlider",
                label: "Volume",
                value: "\(Int((app.volume * 100).rounded()))%",
                frame: Self.sliderFrame
            ),
            ElementSnapshot(elementType: .stepper, identifier: "quantityStepper", label: "Quantity", value: "\(app.quantity)", frame: Self.stepperFrame, children: [
                ElementSnapshot(elementType: .button, label: "Quantity, Decrement", frame: CGRect(x: 20, y: 210, width: 100, height: 44)),
                ElementSnapshot(elementType: .button, label: "Quantity, Increment", frame: CGRect(x: 120, y: 210, width: 100, height: 44)),
            ]),
            ElementSnapshot(elementType: .staticText, identifier: "quantityLabel", label: "Quantity: \(app.quantity)", frame: CGRect(x: 240, y: 210, width: 140, height: 44)),
            ElementSnapshot(elementType: .table, identifier: "itemsList", frame: Self.listFrame, children: rows),
            ElementSnapshot(elementType: .button, identifier: "microphoneButton", label: "Use Microphone", frame: Self.permissionButton),
            ElementSnapshot(elementType: .button, identifier: "tinyButton", frame: Self.tinyButton),
        ]
        if app.covered {
            children.append(ElementSnapshot(elementType: .other, identifier: "overlay", frame: Self.screen, platformRole: "Overlay"))
        }
        if app.permissionPrompt {
            // The app is still the frontmost app. The prompt belongs to the system.
            children = children.map { var child = $0
                child.isEnabled = false
                return child
            }
        }
        return ElementSnapshot(
            elementType: .application,
            label: "Demo",
            frame: Self.screen,
            processIdentifier: app.pid,
            appIdentifier: "dev.example.demo",
            platformRole: "app",
            children: children
        )
    }

    static func tapShowcase(_ app: inout AppState, at point: CGPoint) {
        // The toggle spans its row. Only its trailing switch turns it.
        if switchFrame.contains(point), point.x > switchFrame.maxX - 70 {
            app.notifications.toggle()
        } else if CGRect(x: 20, y: 210, width: 100, height: 44).contains(point) {
            app.quantity = max(0, app.quantity - 1)
        } else if CGRect(x: 120, y: 210, width: 100, height: 44).contains(point) {
            app.quantity += 1
        } else if permissionButton.contains(point) {
            app.permissionPrompt = true
        }
    }

    public func typeText(_ text: String) async throws {
        guard !dropsKeys else { return }
        state.withLock {
            if $0.focused {
                $0.name += text
            }
        }
    }

    public func deleteBackward(count: Int) async throws {
        guard !dropsKeys else { return }
        state.withLock {
            if $0.focused {
                $0.name = String($0.name.dropLast(count))
            }
        }
    }

    public func press(_ key: KeyboardKey) async throws {}

    public func press(_ button: HardwareButton) async throws {
        guard button == .home else {
            throw UIDriverError(.unsupported, "The fake device has no \(button) button")
        }
        state.withLock { $0.frontmost = false }
    }

    public func typeOnScreen(_ text: String, in app: RunningApp) async throws {
        state.withLock { $0.name += text
            $0.onScreenTyping += 1
        }
    }

    public func deleteOnScreen(count: Int, in app: RunningApp) async throws {
        state.withLock { $0.name = String($0.name.dropLast(count)) }
    }
}

struct FakeRecording: ScreenRecording {

    func stop() async throws -> Data {
        Data("fake video".utf8)
    }

    func cancel() async {}
}

public final class FakeState: TargetStateProvider {

    let state = Locked(TargetState.running)
    public init() {}
    public func currentState() async -> TargetState {
        state.value
    }
}

public extension AppArtifact {

    static func fake(_ platformID: String) -> AppArtifact {
        let bundle = FileManager.default.temporaryDirectory.appendingPathComponent("FakeDemo-\(platformID).app", isDirectory: true)
        try? FileManager.default.createDirectory(at: bundle, withIntermediateDirectories: true)
        return AppArtifact(platformID: platformID, identifier: "dev.example.demo", location: bundle)
    }
}

/// The fake app's idle beacon.
struct FakeIdleChannel: AppIdleChannel {

    let device: FakeDevice

    func status() async throws -> AppIdleStatus {
        let busy = device.device.withLock { device in
            device.idleQueries += 1
            return device.busy
        }
        return AppIdleStatus(isIdle: busy.isEmpty, reasons: busy)
    }

    func close() async {}
}
