@_exported import BridgeCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

// The contract between UIDriver and a device backend. A backend (iOS
// Simulator, Android Emulator, …) is a package that implements
// `DevicePlatform` and `Device`. Tests pick it with a `DeviceTarget`.

/// One kind of device UIDriver can drive.
public protocol DevicePlatform: AnyObject, Sendable {

    /// Short and lowercase, like "ios" or "android". `UIDRIVER_TARGETS` and
    /// ``AppArtifact/platformID`` use it.
    var id: String { get }
    /// For test names and messages, like "iOS Simulator".
    var displayName: String { get }
    /// Leases a device for exclusive use, preparing it (booting it) if needed.
    func lease(owner: String) async throws -> DeviceLease
    /// One line saying which devices it uses and how many at once.
    func summary() async throws -> String
    /// Whether this process already holds as many devices as it may, so a new
    /// lease would wait. Default: `false`.
    func isAtCapacity() async -> Bool
    /// Whether a lease in this process is waiting for a device. Default: `false`.
    func hasWaitingLeases() async -> Bool
}

public extension DevicePlatform {

    func isAtCapacity() async -> Bool {
        false
    }

    func hasWaitingLeases() async -> Bool {
        false
    }
}

/// Exclusive use of a device until ``release()``.
public struct DeviceLease: Sendable {

    public let device: any Device
    private let releaseAction: @Sendable () async -> Void

    public init(device: any Device, release: @escaping @Sendable () async -> Void) {
        self.device = device
        self.releaseAction = release
    }

    public func release() async {
        await releaseAction()
    }
}

/// How a device behaves, so the platform-neutral layer adapts its strategy.
public struct DeviceCapabilities: Sendable {

    /// Elements may still be animating in a snapshot, so actions wait until two
    /// snapshots agree on an element's frame. (iOS: yes. Android: uiautomator
    /// waits for the app to be idle before it dumps.)
    public var needsStableFrames: Bool
    /// The device can hit-test a point. Without it, hit tests use the snapshot.
    public var hasNativeHitTest: Bool
    /// Typed keys can be lost (iOS simulators in the default device set while
    /// Xcode's Device Hub is attached), so typing checks the first character
    /// arrived before typing the rest.
    public var verifiesTyping: Bool
    /// How long actions and waits poll by default.
    public var defaultTimeout: Duration
    /// How often waits poll. Slow snapshots warrant a longer interval.
    public var pollInterval: Duration
    /// How long a launch waits for the app's UI to appear.
    public var launchTimeout: Duration
    /// The smallest comfortable touch target, in the snapshot's coordinate
    /// space (44 points on iOS, 48 dp converted to pixels on Android). Accessibility
    /// audits flag smaller interactive elements.
    public var minimumTouchTarget: CGFloat

    public init(
        needsStableFrames: Bool,
        hasNativeHitTest: Bool,
        verifiesTyping: Bool,
        defaultTimeout: Duration,
        pollInterval: Duration,
        launchTimeout: Duration,
        minimumTouchTarget: CGFloat = 44
    ) {
        self.needsStableFrames = needsStableFrames
        self.hasNativeHitTest = hasNativeHitTest
        self.verifiesTyping = verifiesTyping
        self.defaultTimeout = defaultTimeout
        self.pollInterval = pollInterval
        self.launchTimeout = launchTimeout
        self.minimumTouchTarget = minimumTouchTarget
    }
}

/// A device a test has leased.
public protocol Device: AnyObject, Sendable {

    /// Stable and unique, like a UDID or an AVD name.
    var id: String { get }
    var name: String { get }
    var platformID: String { get }
    var capabilities: DeviceCapabilities { get }

    // App lifecycle
    func install(_ artifact: AppArtifact) async throws
    /// Launches the app, ending any running copy first.
    func launch(_ artifact: AppArtifact, options: LaunchOptions) async throws -> LaunchedProcess
    /// Brings this existing process to the foreground without relaunching it.
    func activate(_ process: LaunchedProcess, artifact: AppArtifact) async throws
    func terminate(_ process: LaunchedProcess) async throws

    // Screen contents
    /// The frontmost app's UI.
    func snapshot(maxDepth: Int) async throws -> ElementSnapshot
    /// The deepest element at `point`, if ``DeviceCapabilities/hasNativeHitTest``.
    func element(at point: CGPoint) async throws -> ElementSnapshot?
    /// A PNG of the screen.
    func screenshot() async throws -> Data

    // Input, in the snapshot's coordinate space
    func tap(at point: CGPoint, holdFor duration: Duration) async throws
    func doubleTap(at point: CGPoint) async throws
    func drag(from start: CGPoint, to end: CGPoint, duration: Duration) async throws
    /// Types into whatever has focus.
    func typeText(_ text: String) async throws
    func deleteBackward(count: Int) async throws
    func press(_ key: KeyboardKey) async throws
    func press(_ button: HardwareButton) async throws
    /// Performs the element's default accessibility action, without a touch.
    func accessibilityActivate(at point: CGPoint) async throws

    // Optional: each has a default that throws `unsupported` (or falls back, as noted).

    /// Removes the app.
    func uninstall(_ artifact: AppArtifact) async throws
    /// Deletes the app's data (documents, preferences, databases), as a fresh
    /// install would have it. The app isn't running afterwards.
    func clearData(_ artifact: AppArtifact) async throws
    /// One gesture with one or more fingers. Default: single-finger paths
    /// become a ``drag(from:to:duration:)``. More fingers are unsupported.
    func perform(_ gesture: TouchGesture) async throws
    /// A key with modifiers held. Default: without modifiers, ``press(_:)-(KeyboardKey)``.
    func press(_ key: KeyboardKey, modifiers: KeyModifiers) async throws
    /// Moves an adjustable element (a slider) at `point` to `position`
    /// (0...1) natively. Returns `false` to let UIDriver drag its thumb instead.
    /// Default: `false`.
    func adjust(elementAt point: CGPoint, toNormalizedPosition position: Double) async throws -> Bool
    /// Increments (positive `steps`) or decrements an adjustable element
    /// through accessibility, without a touch.
    func accessibilityAdjust(at point: CGPoint, by steps: Int) async throws
    /// Opens `url`: a deep link into `app` if given, otherwise system-wide.
    func open(_ url: URL, in app: AppArtifact?) async throws
    func appearance() async throws -> DeviceAppearance
    func setAppearance(_ appearance: DeviceAppearance) async throws
    func orientation() async throws -> DeviceOrientation
    func setOrientation(_ orientation: DeviceOrientation) async throws
    /// Sets the simulated location, or clears it with `nil`.
    func setLocation(_ location: DeviceLocation?) async throws
    /// Grants, revokes, or resets one of the app's permissions, so tests don't
    /// depend on a prompt (or can test the prompt from a known state).
    func setPermission(_ permission: AppPermission, to state: PermissionState, for app: AppArtifact) async throws
    func clipboardText() async throws -> String?
    func setClipboardText(_ text: String) async throws
    /// Everything on top of the screen, system alerts over the app included,
    /// whichever process owns them. Default: ``snapshot(maxDepth:)``.
    func systemSnapshot(maxDepth: Int) async throws -> ElementSnapshot
    /// The app's log since `date`, for failure reports. Default: `nil`.
    func logs(for process: LaunchedProcess, since date: Date) async throws -> String?
    /// Crash reports the app left since `date`. Default: none.
    func crashReports(for process: LaunchedProcess, since date: Date) async throws -> [CrashReport]
    /// Starts recording the screen to a video.
    func startRecording() async throws -> any ScreenRecording
    /// A fresh place for the next launch's idle beacon to serve, and how to
    /// reach it (see ``IdleSync``). Default: `nil`, no idle synchronization.
    func idleEndpoint() async throws -> IdleEndpoint?
}

public extension Device {

    func activate(_ process: LaunchedProcess, artifact: AppArtifact) async throws {
        throw UIDriverError(.unsupported, "\(name) can't activate an existing app process")
    }

    func element(at point: CGPoint) async throws -> ElementSnapshot? {
        nil
    }

    func doubleTap(at point: CGPoint) async throws {
        try await tap(at: point, holdFor: .milliseconds(30))
        try await Task.sleep(for: .milliseconds(60))
        try await tap(at: point, holdFor: .milliseconds(30))
    }

    func deleteBackward(count: Int) async throws {
        for _ in 0 ..< count {
            try await press(.delete)
        }
    }

    func accessibilityActivate(at point: CGPoint) async throws {
        throw UIDriverError(.unsupported, "\(name) can't activate elements through accessibility")
    }

    func uninstall(_ artifact: AppArtifact) async throws {
        throw UIDriverError(.unsupported, "\(name) can't uninstall apps")
    }

    func clearData(_ artifact: AppArtifact) async throws {
        throw UIDriverError(.unsupported, "\(name) can't clear app data")
    }

    func perform(_ gesture: TouchGesture) async throws {
        guard gesture.fingers.count == 1, let path = gesture.fingers.first, let start = path.first, let end = path.last else {
            throw UIDriverError(.unsupported, "\(name) can't perform \(gesture.fingers.count)-finger gestures")
        }
        if start == end {
            try await tap(at: start, holdFor: gesture.duration)
        } else {
            try await drag(from: start, to: end, duration: gesture.duration)
        }
    }

    func press(_ key: KeyboardKey, modifiers: KeyModifiers) async throws {
        guard modifiers.isEmpty else {
            throw UIDriverError(.unsupported, "\(name) can't press keys with modifiers")
        }
        try await press(key)
    }

    func adjust(elementAt point: CGPoint, toNormalizedPosition position: Double) async throws -> Bool {
        false
    }

    func accessibilityAdjust(at point: CGPoint, by steps: Int) async throws {
        throw UIDriverError(.unsupported, "\(name) can't adjust elements through accessibility")
    }

    func open(_ url: URL, in app: AppArtifact?) async throws {
        throw UIDriverError(.unsupported, "\(name) can't open URLs")
    }

    func appearance() async throws -> DeviceAppearance {
        throw UIDriverError(.unsupported, "\(name) can't read its appearance")
    }

    func setAppearance(_ appearance: DeviceAppearance) async throws {
        throw UIDriverError(.unsupported, "\(name) can't change its appearance")
    }

    func orientation() async throws -> DeviceOrientation {
        throw UIDriverError(.unsupported, "\(name) can't read its orientation")
    }

    func setOrientation(_ orientation: DeviceOrientation) async throws {
        throw UIDriverError(.unsupported, "\(name) can't rotate")
    }

    func setLocation(_ location: DeviceLocation?) async throws {
        throw UIDriverError(.unsupported, "\(name) can't simulate a location")
    }

    func setPermission(_ permission: AppPermission, to state: PermissionState, for app: AppArtifact) async throws {
        throw UIDriverError(.unsupported, "\(name) can't change app permissions")
    }

    func clipboardText() async throws -> String? {
        throw UIDriverError(.unsupported, "\(name) can't read its clipboard")
    }

    func setClipboardText(_ text: String) async throws {
        throw UIDriverError(.unsupported, "\(name) can't set its clipboard")
    }

    func systemSnapshot(maxDepth: Int) async throws -> ElementSnapshot {
        try await snapshot(maxDepth: maxDepth)
    }

    func logs(for process: LaunchedProcess, since date: Date) async throws -> String? {
        nil
    }

    func crashReports(for process: LaunchedProcess, since date: Date) async throws -> [CrashReport] {
        []
    }

    func startRecording() async throws -> any ScreenRecording {
        throw UIDriverError(.unsupported, "\(name) can't record its screen")
    }

    func idleEndpoint() async throws -> IdleEndpoint? {
        nil
    }
}

// MARK: Device settings

public enum DeviceAppearance: String, Sendable, Hashable, CaseIterable {

    case light
    case dark
}

public enum DeviceOrientation: String, Sendable, Hashable, CaseIterable {

    case portrait
    /// Rotated so the top of the device is on the left (home button or bottom edge on the right).
    case landscapeLeft
    case landscapeRight
    case portraitUpsideDown

    public var isLandscape: Bool {
        self == .landscapeLeft || self == .landscapeRight
    }
}

public struct DeviceLocation: Sendable, Hashable, CustomStringConvertible {

    public var latitude: Double
    public var longitude: Double

    public var description: String {
        "\(latitude),\(longitude)"
    }

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}

/// A protected resource an app asks the user for. Backends map each onto
/// their own (`simctl privacy` services on iOS, `android.permission.*` on
/// Android). `.platform` passes a backend's own name through.
public enum AppPermission: Sendable, Hashable, CustomStringConvertible {

    case camera
    case microphone
    case location
    case contacts
    case photos
    case calendar
    case notifications
    case platform(String)

    public var description: String {
        switch self {
        case .camera: "camera"
        case .microphone: "microphone"
        case .location: "location"
        case .contacts: "contacts"
        case .photos: "photos"
        case .calendar: "calendar"
        case .notifications: "notifications"
        case let .platform(name): name
        }
    }
}

public enum PermissionState: String, Sendable, Hashable {

    case granted
    case denied
    /// Not decided: the app will ask again.
    case reset
}

/// A crash report a device kept for an app.
public struct CrashReport: Sendable, Hashable {

    public var name: String
    public var contents: String

    public init(name: String, contents: String) {
        self.name = name
        self.contents = contents
    }
}

/// A screen recording in progress.
public protocol ScreenRecording: Sendable {

    /// Stops recording and returns the video (an MP4).
    func stop() async throws -> Data
    /// Stops recording and throws the video away.
    func cancel() async
}

// MARK: Gestures

/// A touch gesture: one path per finger, sampled at even intervals over
/// `duration`. Every path has the same number of points. A finger that
/// repeats its last point holds still there before lifting.
public struct TouchGesture: Sendable, Hashable {

    public var fingers: [[CGPoint]]
    public var duration: Duration

    public init(fingers: [[CGPoint]], duration: Duration) {
        let count = fingers.map(\.count).max() ?? 0
        // Pad shorter paths by holding their last point.
        self.fingers = fingers.map { path in path + Array(repeating: path.last ?? .zero, count: count - path.count) }
        self.duration = duration
    }

    /// One finger along a straight line, then held still for `hold`.
    public static func drag(from start: CGPoint, to end: CGPoint, duration: Duration, hold: Duration = .zero) -> Self {
        let moving = max(2, Int(duration / .milliseconds(16)))
        let holding = Int(hold / .milliseconds(16))
        let path = (0 ... moving).map { step in
            let progress = Double(step) / Double(moving)
            return CGPoint(x: start.x + (end.x - start.x) * progress, y: start.y + (end.y - start.y) * progress)
        } + Array(repeating: end, count: holding)
        return Self(fingers: [path], duration: duration + hold)
    }

    /// Two fingers moving apart (`scale` > 1, zoom in) or together (< 1).
    public static func pinch(center: CGPoint, radius: CGFloat, scale: CGFloat, duration: Duration = .milliseconds(500)) -> Self {
        let steps = max(2, Int(duration / .milliseconds(16)))
        func finger(_ direction: CGFloat) -> [CGPoint] {
            (0 ... steps).map { step in
                let progress = CGFloat(step) / CGFloat(steps)
                let distance = radius * (1 + (scale - 1) * progress)
                return CGPoint(x: center.x + direction * distance, y: center.y)
            }
        }
        return Self(fingers: [finger(-1), finger(1)], duration: duration)
    }

    /// The same gesture turned a quarter turn about each path's first point's
    /// center: a horizontal pinch becomes a vertical one.
    public func rotated() -> Self {
        let points = fingers.flatMap(\.self)
        guard !points.isEmpty else {
            return self
        }
        let center = CGPoint(
            x: points.map(\.x).reduce(0, +) / CGFloat(points.count),
            y: points.map(\.y).reduce(0, +) / CGFloat(points.count)
        )
        return Self(
            fingers: fingers.map { path in path.map { CGPoint(x: center.x - ($0.y - center.y), y: center.y + ($0.x - center.x)) } },
            duration: duration
        )
    }

    /// Two fingers turning around `center` by `angle` radians (positive is clockwise on screen).
    public static func rotate(center: CGPoint, radius: CGFloat, angle: CGFloat, duration: Duration = .milliseconds(500)) -> Self {
        let steps = max(2, Int(duration / .milliseconds(16)))
        func finger(_ start: CGFloat) -> [CGPoint] {
            (0 ... steps).map { step in
                let theta = start + angle * CGFloat(step) / CGFloat(steps)
                return CGPoint(x: center.x + radius * cos(theta), y: center.y + radius * sin(theta))
            }
        }
        return Self(fingers: [finger(.pi), finger(0)], duration: duration)
    }

    /// Two fingers down and up together.
    public static func twoFingerTap(center: CGPoint, spacing: CGFloat) -> Self {
        let left = CGPoint(x: center.x - spacing / 2, y: center.y)
        let right = CGPoint(x: center.x + spacing / 2, y: center.y)
        return Self(fingers: [[left, left, left], [right, right, right]], duration: .milliseconds(60))
    }
}

/// Keys held while another key is pressed.
public struct KeyModifiers: OptionSet, Sendable, Hashable {

    public let rawValue: Int

    public static let shift = Self(rawValue: 1 << 0)
    public static let control = Self(rawValue: 1 << 1)
    /// Option on Apple keyboards, Alt elsewhere.
    public static let option = Self(rawValue: 1 << 2)
    /// Command on Apple keyboards, Meta elsewhere.
    public static let command = Self(rawValue: 1 << 3)

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }
}

/// A device that can type by tapping its on-screen keyboard, for when typed
/// keys don't arrive (see ``DeviceCapabilities/verifiesTyping``).
public protocol OnScreenKeyboardTyping: Device {

    func typeOnScreen(_ text: String, in app: RunningApp) async throws
    func deleteOnScreen(count: Int, in app: RunningApp) async throws
}

/// What to pass the app when it launches.
public struct LaunchOptions: Sendable {

    /// Command-line arguments. On Android, which has none, they become the
    /// string-array intent extra `arguments`.
    public var arguments: [String]
    /// Environment variables. On Android they become string intent extras.
    public var environment: [String: String]
    /// Start the app suspended until a debugger attaches.
    public var waitForDebugger: Bool
    /// A BCP 47 language tag, like `de-DE`, for the app's language and region.
    /// iOS passes `-AppleLanguages`/`-AppleLocale`. Android sets the app's locale
    /// (Android 13 and later).
    public var locale: String?
    /// Before each action and read, wait until the app's idle beacon says it's
    /// idle (see ``IdleSync``). The app must link the beacon.
    public var waitsForIdle: Bool

    public init(
        arguments: [String] = [],
        environment: [String: String] = [:],
        waitForDebugger: Bool = false,
        locale: String? = nil,
        waitsForIdle: Bool = false
    ) {
        self.arguments = arguments
        self.environment = environment
        self.waitForDebugger = waitForDebugger
        self.locale = locale
        self.waitsForIdle = waitsForIdle
    }

    /// `other` layered over these options: arguments append, environment
    /// entries and the locale override, and the app waits for a debugger if
    /// either asks for it.
    public func merging(_ other: LaunchOptions) -> LaunchOptions {
        LaunchOptions(
            arguments: arguments + other.arguments,
            environment: environment.merging(other.environment) { $1 },
            waitForDebugger: other.waitForDebugger || waitForDebugger,
            locale: other.locale ?? locale,
            waitsForIdle: other.waitsForIdle || waitsForIdle
        )
    }
}

/// How to attach a debugger to an app that's waiting for one.
public struct DebuggerAttach: Sendable, Codable, Hashable {

    /// For people: printed while the app waits.
    public var instructions: String
    /// For tools: a command that attaches, like `["xcrun", "lldb", "-p", "1234"]` or
    /// `["jdb", "-attach", "localhost:51234"]`.
    public var command: [String]

    public init(instructions: String, command: [String]) {
        self.instructions = instructions
        self.command = command
    }
}

/// A running copy of an app.
public struct LaunchedProcess: Sendable {

    /// The bundle ID or package name.
    public var appIdentifier: String
    public var processIdentifier: Int32?
    /// Whether it's running, and whether a debugger has it stopped.
    public var state: any TargetStateProvider
    /// For an app launched waiting for a debugger: how to attach.
    public var debuggerAttach: DebuggerAttach?

    public init(appIdentifier: String, processIdentifier: Int32?, state: any TargetStateProvider, debuggerAttach: DebuggerAttach? = nil) {
        self.appIdentifier = appIdentifier
        self.processIdentifier = processIdentifier
        self.state = state
        self.debuggerAttach = debuggerAttach
    }

    /// Whether a snapshot's root is this app.
    public func owns(_ root: ElementSnapshot) -> Bool {
        if let pid = root.processIdentifier, let processIdentifier {
            return pid == processIdentifier
        }
        return root.appIdentifier == appIdentifier
    }
}

/// Keys without a character of their own.
public enum KeyboardKey: Sendable, Hashable {

    case returnKey
    case delete
    case escape
    case tab
    case space
    case moveToEnd
    case leftArrow
    case rightArrow
    case upArrow
    case downArrow
    /// Select all (⌘A on iOS, Ctrl+A on Android).
    case selectAll
    case forwardDelete
    case home
    case end
    case pageUp
    case pageDown
    /// The key that types `character` (a letter, digit, or punctuation), for
    /// shortcuts with modifiers, like ⌘C.
    case character(Character)
}

public enum HardwareButton: Sendable, Hashable {

    case home
    /// The side (power) button on iPhones without a Home button.
    case side
    case back
    case lock
    case volumeUp
    case volumeDown
    case siri
    case applePay
}

public enum SwipeDirection: Sendable {

    case up
    case down
    case left
    case right
}

// MARK: Apps

/// A build of the app under test for one platform.
public struct AppArtifact: Sendable, Hashable {

    /// The ``DevicePlatform/id`` it runs on.
    public var platformID: String
    /// The bundle ID or package name.
    public var identifier: String
    /// The `.app` or `.apk` to install, or `nil` if it's already installed.
    public var location: URL?
    /// Where it starts, for platforms that need one (an Android activity).
    public var entryPoint: String?

    public init(platformID: String, identifier: String, location: URL? = nil, entryPoint: String? = nil) {
        self.platformID = platformID
        self.identifier = identifier
        self.location = location
        self.entryPoint = entryPoint
    }
}

/// The app under test, with a build per platform. Backends add constructors
/// for their artifacts, like `.iOS(app:)` and `.android(apk:package:activity:)`.
public struct TestApp: Sendable {

    public var name: String
    public var artifacts: [AppArtifact]

    public init(_ name: String, _ artifacts: [AppArtifact]) {
        self.name = name
        self.artifacts = artifacts
    }

    public func artifact(for platformID: String) throws -> AppArtifact {
        guard let artifact = artifacts.first(where: { $0.platformID == platformID }) else {
            let platforms = artifacts.map(\.platformID).joined(separator: ", ")
            throw UIDriverError(.launchFailed, "\(name) has no build for \(platformID) (it has: \(platforms))")
        }
        return artifact
    }
}

/// Remembers which build of an app is installed on which device, so a lease
/// skips reinstalling it. The record sits in the lock directory. Only the
/// lease holder installs, so it's reliable across runners.
public enum InstallRecords {

    public static func isInstalled(_ artifact: AppArtifact, on deviceID: String, in directory: URL) -> Bool {
        guard let stamp = try? buildStamp(of: artifact) else {
            return false
        }
        return records(for: deviceID, in: directory)[artifact.identifier] == stamp
    }

    public static func recordInstalled(_ artifact: AppArtifact, on deviceID: String, in directory: URL) throws {
        var records = records(for: deviceID, in: directory)
        records[artifact.identifier] = try buildStamp(of: artifact)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(records).write(to: file(for: deviceID, in: directory))
    }

    public static func forget(deviceID: String, in directory: URL) {
        try? FileManager.default.removeItem(at: file(for: deviceID, in: directory))
    }

    /// Path plus the newest modification date of anything in the build.
    static func buildStamp(of artifact: AppArtifact) throws -> String {
        guard let location = artifact.location else {
            return "preinstalled"
        }
        let keys: [URLResourceKey] = [.contentModificationDateKey]
        var newest = try location.resourceValues(forKeys: Set(keys)).contentModificationDate ?? .distantPast
        let contents = FileManager.default.enumerator(at: location, includingPropertiesForKeys: keys)
        while let file = contents?.nextObject() as? URL {
            if let date = try file.resourceValues(forKeys: Set(keys)).contentModificationDate, date > newest {
                newest = date
            }
        }
        return "\(location.standardizedFileURL.path)@\(newest.timeIntervalSince1970)"
    }

    private static func file(for deviceID: String, in directory: URL) -> URL {
        directory.appendingPathComponent("\(deviceID).installed.json")
    }

    private static func records(for deviceID: String, in directory: URL) -> [String: String] {
        (try? JSONDecoder().decode([String: String].self, from: Data(contentsOf: file(for: deviceID, in: directory)))) ?? [:]
    }
}
