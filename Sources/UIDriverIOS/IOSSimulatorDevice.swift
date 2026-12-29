import BridgeCore
import CoreGraphics
import CSimBridge
import Foundation
import UIDriver

/// One iOS simulator. Lifecycle goes through `simctl`. Reading the screen and
/// sending input go through the private-framework bridge in-process, which
/// needs no test runner in the simulator and no Simulator.app window.
public final class IOSSimulatorDevice: Device, Sendable {

    public let id: String
    public let name: String
    public let deviceSet: DeviceSet
    public let capabilities: DeviceCapabilities
    let connection: DeviceConnection
    let screen = Locked<CGSize?>(nil)

    public var platformID: String {
        "ios"
    }

    public init(udid: String, name: String, in deviceSet: DeviceSet) {
        self.id = udid
        self.name = name
        self.deviceSet = deviceSet
        self.connection = DeviceConnection(udid: udid, deviceSet: deviceSet)
        self.capabilities = DeviceCapabilities(
            needsStableFrames: true,
            hasNativeHitTest: true,
            // Keys can be lost in the default device set while Device Hub is attached.
            verifiesTyping: deviceSet == .default,
            defaultTimeout: .seconds(5),
            pollInterval: .milliseconds(100),
            launchTimeout: .seconds(30)
        )
    }

    /// Boots the simulator if needed and waits until it's ready.
    public func boot() async throws {
        // A first boot of a new simulator can take minutes.
        _ = try await Simctl.run(["bootstatus", id, "-b"], in: deviceSet, timeout: .seconds(600))
    }

    public func shutdown() async throws {
        _ = try await Simctl.run(["shutdown", id], in: deviceSet, allowFailure: true)
    }

    /// "Booted", "Shutdown", …, read in-process from CoreSimulator (much faster
    /// than `simctl list`).
    public func state() async throws -> String {
        try await connection.perform { $0.stateString }
    }

    public func install(_ artifact: AppArtifact) async throws {
        guard let app = artifact.location else {
            return
        }
        _ = try await Simctl.run(["install", id, app.path], in: deviceSet, timeout: .seconds(300))
    }

    public func launch(_ artifact: AppArtifact, options: LaunchOptions) async throws -> LaunchedProcess {
        guard !artifact.identifier.isEmpty else {
            throw UIDriverError(
                .launchFailed,
                "No bundle identifier for \(artifact.location?.path ?? "the app"). Build the app first, or pass bundleIdentifier: to AppArtifact.iOS."
            )
        }
        // simctl forwards SIMCTL_CHILD_* variables to the app.
        let environment = Dictionary(uniqueKeysWithValues: options.environment.map { ("SIMCTL_CHILD_\($0.key)", $0.value) })
        let flags = ["--terminate-running-process"] + (options.waitForDebugger ? ["--wait-for-debugger"] : [])
        let result = try await Simctl.run(
            ["launch"] + flags + [id, artifact.identifier] + options.arguments + Self.localeArguments(options.locale),
            in: deviceSet,
            environment: environment
        )
        // Output: "<bundle identifier>: <pid>"
        guard let pid = result.output.split(separator: ":").last.flatMap({ Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) })
        else {
            throw UIDriverError(.launchFailed, "Couldn't read a process identifier from `simctl launch`: \(result.output)")
        }
        return LaunchedProcess(
            appIdentifier: artifact.identifier,
            processIdentifier: pid,
            // A simulator app is a Mac process, so the kernel says whether a
            // debugger has it stopped.
            state: LocalProcessState(processIdentifier: pid),
            // Xcode's LLDB: one earlier on PATH (an open-source toolchain's) can
            // spend tens of seconds stopping the app while it loads symbols.
            debuggerAttach: DebuggerAttach(
                instructions: "  Attach with:  xcrun lldb -p \(pid)   (then `continue`), or Xcode ▸ Debug ▸ Attach to Process.",
                command: ["xcrun", "lldb", "-p", "\(pid)"]
            )
        )
    }

    /// A simulator app is a Mac process, so its idle beacon serves a Unix
    /// socket in the Mac's `/tmp` and the host connects to it directly.
    public func idleEndpoint() async throws -> IdleEndpoint? {
        let path = "/tmp/uidriver-idle-\(UUID().uuidString.prefix(8).lowercased()).sock"
        return IdleEndpoint(address: path) {
            try SocketIdleChannel.connect(unixPath: path)
        } cleanUp: {
            unlink(path)
        }
    }

    /// Sends SIGKILL to the app's process directly: much faster than `simctl
    /// terminate`, and a debugger can't intercept it (it would stop the app on
    /// SIGTERM). Falls back to `simctl terminate` if the process lingers.
    public func terminate(_ process: LaunchedProcess) async throws {
        guard let pid = process.processIdentifier, LocalProcessState.state(of: pid) != .notRunning else {
            return
        }
        kill(pid, SIGKILL)
        let exited = try await Polling.until(.seconds(3), every: .milliseconds(20)) {
            LocalProcessState.state(of: pid) == .notRunning ? true : nil
        }
        if exited == nil {
            _ = try await Simctl.run(["terminate", id, process.appIdentifier], in: deviceSet, allowFailure: true)
        }
    }

    public func screenshot() async throws -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("uidriver-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        _ = try await Simctl.run(["io", id, "screenshot", "--type=png", file.path], in: deviceSet)
        return try Data(contentsOf: file)
    }

    // MARK: Screen contents

    public func snapshot(maxDepth: Int) async throws -> ElementSnapshot {
        var root = try await connection.perform { device in
            try ElementSnapshot(device.frontmostApplication(withMaxDepth: maxDepth))
        }
        try await requireMainDisplay(root)
        if maxDepth > 1, root.allElements.contains(where: Self.hidesSegments) {
            root = try await revealSegments(in: root)
        }
        return root
    }

    /// A segmented control whose segments AccessibilityPlatformTranslation
    /// doesn't list as children (SwiftUI's segmented `Picker`).
    static func hidesSegments(_ element: ElementSnapshot) -> Bool {
        element.children.isEmpty && element.isVisible
            && ["AXTabGroup", "AXRadioGroup", "AXSegmentedControl"].contains(element.platformRole)
    }

    /// Finds hidden segments by hit-testing along the control's middle, and
    /// adds them as its children (typed as radio buttons, selected or not).
    private func revealSegments(in root: ElementSnapshot) async throws -> ElementSnapshot {
        var root = root
        func visit(_ element: inout ElementSnapshot) async throws {
            if Self.hidesSegments(element) {
                element.elementType = .segmentedControl
                let frame = element.frame
                let probes = max(6, Int(frame.width / 30))
                var segments: [ElementSnapshot] = []
                for index in 0 ..< probes {
                    let point = CGPoint(x: frame.minX + frame.width * (CGFloat(index) + 0.5) / CGFloat(probes), y: frame.midY)
                    guard var hit = try? await self.element(at: point), hit.frame != frame, frame.contains(hit.center),
                          !segments.contains(where: { $0.isSameElement(as: hit) })
                    else {
                        continue
                    }
                    if hit.elementType == .button || hit.elementType == .other || hit.elementType == .staticText {
                        hit.elementType = .radioButton
                    }
                    if hit.value == nil {
                        hit.value = hit.isSelected ? "1" : "0"
                    }
                    segments.append(hit)
                }
                element.children = segments
            }
            for index in element.children.indices {
                try await visit(&element.children[index])
            }
        }
        try await visit(&root)
        return root
    }

    public func element(at point: CGPoint) async throws -> ElementSnapshot? {
        try await connection.perform { device in
            do {
                return try ElementSnapshot(device.element(at: point))
            } catch SDBError.noElement {
                return nil
            }
        }
    }

    public func screenSize() async throws -> CGSize {
        if let size = screen.value {
            return size
        }
        let size = try await connection.perform { $0.screenSize }
        screen.value = size
        return size
    }

    // MARK: Input

    public func tap(at point: CGPoint, holdFor duration: Duration) async throws {
        try await touch(.down, at: point)
        try await lifting {
            try await Task.sleep(for: duration)
        } lift: {
            try await self.touch(.up, at: point)
        }
    }

    /// Runs `body`, the middle of a touch or button press, then `lift`, also
    /// if `body` failed or the test was cancelled: whatever is down must come
    /// up, or it stays down for whoever uses the simulator next.
    func lifting(_ body: () async throws -> Void, lift: () async throws -> Void) async throws {
        do {
            try await body()
        } catch {
            try? await lift()
            throw error
        }
        try await lift()
    }

    public func drag(from start: CGPoint, to end: CGPoint, duration: Duration) async throws {
        // SimulatorKit drops moves sent less than 16ms apart.
        let interval = Duration.milliseconds(20)
        let steps = max(2, Int((duration / interval).rounded(.up)))
        var current = start
        try await touch(.down, at: start)
        try await lifting {
            for step in 1 ... steps {
                try await Task.sleep(for: interval)
                let progress = Double(step) / Double(steps)
                current = CGPoint(x: start.x + (end.x - start.x) * progress, y: start.y + (end.y - start.y) * progress)
                try await touch(.move, at: current)
            }
        } lift: {
            try await touch(.up, at: current)
        }
    }

    /// Types on the hardware keyboard (printable ASCII, US layout). Text with
    /// anything else in it (accents, CJK, emoji) is pasted whole: it goes on the
    /// simulator's pasteboard and ⌘V inserts it, after which the pasteboard is
    /// put back. (Pasting only the untypeable pieces would let iOS's smart
    /// paste add spaces around them.) Paste from the hardware keyboard is a
    /// user action, so iOS doesn't ask for permission.
    public func typeText(_ text: String) async throws {
        let runs = KeyStroke.runs(of: text)
        guard runs.allSatisfy({ if case .typed = $0 { true } else { false } }) else {
            try await paste(text)
            return
        }
        for case let .typed(strokes) in runs {
            try await connection.perform { device in
                for stroke in strokes {
                    try stroke.send(to: device)
                }
            }
        }
    }

    private func paste(_ text: String) async throws {
        let previous = try? await clipboardText()
        try await setClipboardText(text)
        // The pasteboard reaches the app asynchronously.
        try await Task.sleep(for: .milliseconds(150))
        let paste = KeyStroke(usage: 0x19, modifiers: [KeyStroke.command])
        try await connection.perform { try paste.send(to: $0) }
        try await Task.sleep(for: .milliseconds(150))
        if let previous {
            try? await setClipboardText(previous)
        }
    }

    public func deleteBackward(count: Int) async throws {
        let stroke = KeyStroke(usage: KeyStroke.delete, modifiers: [])
        try await connection.perform { device in
            for _ in 0 ..< count {
                try stroke.send(to: device)
            }
        }
    }

    public func press(_ key: KeyboardKey) async throws {
        try await press(key, modifiers: [])
    }

    public func press(_ key: KeyboardKey, modifiers: KeyModifiers) async throws {
        var stroke = try KeyStroke.stroke(for: key)
        stroke.modifiers += KeyStroke.usages(for: modifiers).filter { !stroke.modifiers.contains($0) }
        try await connection.perform { [stroke] in try stroke.send(to: $0) }
    }

    public func press(_ button: HardwareButton) async throws {
        let value: SDBHardwareButton = switch button {
        case .home: .home
        case .lock: .lock
        case .side: .side
        case .siri: .siri
        case .applePay: .applePay
        case .back, .volumeUp, .volumeDown:
            throw UIDriverError(.unsupported, "iOS simulators have no \(button) button UIDriver can press")
        }
        try await connection.perform { try $0.send(value, down: true) }
        try await lifting {
            try await Task.sleep(for: .milliseconds(100))
        } lift: {
            try await connection.perform { try $0.send(value, down: false) }
        }
    }

    public func accessibilityActivate(at point: CGPoint) async throws {
        try await connection.perform { try $0.pressElement(at: point) }
    }

    /// Touches go to the main display. On a device with several (a folded
    /// iPhone Duo shows apps on its cover display while the main one is off),
    /// every tap would silently miss, so refuse.
    private func requireMainDisplay(_ root: ElementSnapshot) async throws {
        guard !root.isUnanswered, root.frame.width > 0 else {
            return
        }
        let window = root.frame.size
        let screen = try await screenSize()
        func matches(_ a: CGSize, _ b: CGSize) -> Bool {
            abs(a.width - b.width) < 1 && abs(a.height - b.height) < 1
        }
        guard matches(window, screen) || matches(window, CGSize(width: screen.height, height: screen.width)) else {
            throw UIDriverError(
                .unsupported,
                "The frontmost app is on a \(Int(window.width))x\(Int(window.height)) display, but touches go to the "
                    + "\(Int(screen.width))x\(Int(screen.height)) main display of \(name). Devices with several displays aren't supported."
            )
        }
    }

    private func touch(_ phase: SDBTouchPhase, at point: CGPoint) async throws {
        try await connection.perform { try $0.send(phase, at: point) }
    }
}

/// Owns the bridge object for one device and serializes calls to it on a
/// dedicated queue: bridge calls block on XPC round trips, so they stay off
/// Swift's cooperative pool.
final class DeviceConnection: @unchecked Sendable {

    private let udid: String
    private let deviceSet: DeviceSet
    private let queue: DispatchQueue
    /// Only touched on `queue`.
    private var device: SDBDevice?

    init(udid: String, deviceSet: DeviceSet) {
        self.udid = udid
        self.deviceSet = deviceSet
        self.queue = DispatchQueue(label: "UIDriverIOS.device.\(udid)")
    }

    func perform<Value: Sendable>(_ body: @escaping @Sendable (SDBDevice) throws -> Value) async throws -> Value {
        let developerDirectory = try await Simctl.developerDirectory()
        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                continuation.resume(with: Result {
                    if self.device == nil {
                        self.device = try SDBDevice(
                            udid: self.udid,
                            developerDirectory: developerDirectory,
                            deviceSetPath: self.deviceSet.path
                        )
                    }
                    return try body(self.device!)
                }.mapError { error in
                    let bridgeError = error as NSError
                    if bridgeError.domain == SDBError.errorDomain, bridgeError.code == SDBError.Code.interruptedByDebugger.rawValue {
                        return UIDriverError(.appPausedInDebugger, bridgeError.localizedDescription)
                    }
                    return error is UIDriverError ? error : UIDriverError(.deviceUnavailable, bridgeError.localizedDescription)
                })
            }
        }
    }
}

extension ElementSnapshot {

    /// Maps the accessibility tree AccessibilityPlatformTranslation reports
    /// (macOS-style roles) onto UIDriver's model.
    init(_ node: SDBAXNode) {
        let role = node.role ?? "AXUnknown"
        var attributes: [String: String] = [:]
        attributes["subrole"] = node.subrole
        attributes["help"] = node.help
        if !node.customActions.isEmpty {
            attributes["customActions"] = node.customActions.joined(separator: ", ")
        }
        self.init(
            elementType: Self.elementType(role: role, subrole: node.subrole),
            identifier: node.identifier,
            label: node.label,
            value: node.value,
            title: node.title,
            placeholder: node.placeholder,
            frame: node.frame,
            isEnabled: node.enabled,
            isSelected: node.selected,
            hasFocus: node.focused,
            processIdentifier: role == "AXApplication" ? node.pid : nil,
            platformRole: role,
            platformAttributes: attributes,
            children: node.children.map(ElementSnapshot.init)
        )
    }

    static func elementType(role: String, subrole: String?) -> ElementType {
        switch (role, subrole) {
        case ("AXApplication", _): .application
        case ("AXWindow", _): .window
        case (_, "AXDialog"), (_, "AXSystemDialog"), ("AXSheet", _), ("AXAlert", _): .alert
        case ("AXButton", _), ("AXMenuButton", _): .button
        case ("AXPopUpButton", _): .picker
        case ("AXStaticText", _): .staticText
        case ("AXTextField", "AXSecureTextField"): .secureTextField
        case ("AXTextField", "AXSearchField"): .searchField
        case ("AXTextField", _), ("AXComboBox", _): .textField
        case ("AXTextArea", _): .textView
        case ("AXImage", _): .image
        case ("AXLink", _): .link
        case ("AXCheckBox", _), ("AXToggle", _), ("AXSwitch", _): .switch
        case ("AXRadioButton", _): .radioButton
        case ("AXRadioGroup", _), ("AXSegmentedControl", _): .segmentedControl
        // SwiftUI's segmented Picker reports as a tab group, which revealSegments retypes.
        case ("AXSlider", _): .slider
        case ("AXIncrementor", _), ("AXStepper", _): .stepper
        case ("AXDateTimeArea", _), ("AXDatePicker", _): .datePicker
        case ("AXPicker", _), ("AXPickerWheel", _): .picker
        case ("AXProgressIndicator", _), ("AXBusyIndicator", _), ("AXLevelIndicator", _): .progressIndicator
        case ("AXCell", _), ("AXRow", _): .cell
        case ("AXCollection", _), ("AXGrid", _): .collectionView
        case ("AXTable", _), ("AXList", _), ("AXOutline", _): .table
        case ("AXScrollArea", _): .scrollView
        case ("AXTabGroup", _), ("AXGroup", "AXTabBar"): .tabBar
        case ("AXToolbar", _), ("AXGroup", "AXToolbar"): .toolbar
        case (_, "AXNavigationBar"): .navigationBar
        case ("AXMenu", _), ("AXMenuBar", _): .menu
        case ("AXMenuItem", _): .menuItem
        case ("AXWebArea", _): .webView
        case (_, "AXKeyboard"), ("AXKeyboard", _): .keyboard
        case ("AXHeading", _): .heading
        case ("AXGroup", _): .group
        default: .other
        }
    }
}

/// A key press on the simulator's hardware keyboard, with modifiers held
/// around it. Values are USB HID keyboard usages.
struct KeyStroke: Sendable, Equatable {

    /// A stretch of text: typed key by key, or pasted when the US layout
    /// can't type it.
    enum Run: Equatable {

        case typed([KeyStroke])
        case pasted(String)
    }

    static let delete: UInt32 = 0x2A
    static let control: UInt32 = 0xE0
    static let shift: UInt32 = 0xE1
    static let option: UInt32 = 0xE2
    static let command: UInt32 = 0xE3

    static let usLayout: [Character: KeyStroke] = {
        var map: [Character: KeyStroke] = [:]
        for (offset, letter) in "abcdefghijklmnopqrstuvwxyz".enumerated() {
            map[letter] = KeyStroke(usage: 0x04 + UInt32(offset), modifiers: [])
            map[Character(letter.uppercased())] = KeyStroke(usage: 0x04 + UInt32(offset), modifiers: [shift])
        }
        for (offset, (plain, shifted)) in zip("1234567890", "!@#$%^&*()").enumerated() {
            map[plain] = KeyStroke(usage: 0x1E + UInt32(offset), modifiers: [])
            map[shifted] = KeyStroke(usage: 0x1E + UInt32(offset), modifiers: [shift])
        }
        let punctuation: [(Character, Character, UInt32)] = [
            ("-", "_", 0x2D),
            ("=", "+", 0x2E),
            ("[", "{", 0x2F),
            ("]", "}", 0x30),
            ("\\", "|", 0x31),
            (";", ":", 0x33),
            ("'", "\"", 0x34),
            ("`", "~", 0x35),
            (",", "<", 0x36),
            (".", ">", 0x37),
            ("/", "?", 0x38),
        ]
        for (plain, shifted, usage) in punctuation {
            map[plain] = KeyStroke(usage: usage, modifiers: [])
            map[shifted] = KeyStroke(usage: usage, modifiers: [shift])
        }
        map["\n"] = KeyStroke(usage: 0x28, modifiers: [])
        map["\t"] = KeyStroke(usage: 0x2B, modifiers: [])
        map[" "] = KeyStroke(usage: 0x2C, modifiers: [])
        return map
    }()

    var usage: UInt32
    var modifiers: [UInt32]

    static func usages(for modifiers: KeyModifiers) -> [UInt32] {
        [(KeyModifiers.control, control), (.shift, shift), (.option, option), (.command, command)]
            .filter { modifiers.contains($0.0) }
            .map(\.1)
    }

    /// Splits text into what the US layout types and what must be pasted.
    static func runs(of text: String) -> [Run] {
        var runs: [Run] = []
        for character in text {
            if let stroke = usLayout[character] {
                if case var .typed(strokes) = runs.last {
                    strokes.append(stroke)
                    runs[runs.count - 1] = .typed(strokes)
                } else {
                    runs.append(.typed([stroke]))
                }
            } else if case let .pasted(pasted) = runs.last {
                runs[runs.count - 1] = .pasted(pasted + String(character))
            } else {
                runs.append(.pasted(String(character)))
            }
        }
        return runs
    }

    static func stroke(for key: KeyboardKey) throws -> KeyStroke {
        switch key {
        case .returnKey: KeyStroke(usage: 0x28, modifiers: [])
        case .escape: KeyStroke(usage: 0x29, modifiers: [])
        case .delete: KeyStroke(usage: delete, modifiers: [])
        case .tab: KeyStroke(usage: 0x2B, modifiers: [])
        case .space: KeyStroke(usage: 0x2C, modifiers: [])
        case .rightArrow: KeyStroke(usage: 0x4F, modifiers: [])
        case .leftArrow: KeyStroke(usage: 0x50, modifiers: [])
        case .downArrow: KeyStroke(usage: 0x51, modifiers: [])
        case .upArrow: KeyStroke(usage: 0x52, modifiers: [])
        case .moveToEnd: KeyStroke(usage: 0x4F, modifiers: [command])
        case .selectAll: KeyStroke(usage: 0x04, modifiers: [command])
        case .forwardDelete: KeyStroke(usage: 0x4C, modifiers: [])
        case .home: KeyStroke(usage: 0x4A, modifiers: [])
        case .end: KeyStroke(usage: 0x4D, modifiers: [])
        case .pageUp: KeyStroke(usage: 0x4B, modifiers: [])
        case .pageDown: KeyStroke(usage: 0x4E, modifiers: [])
        case let .character(character):
            // The key itself, without the shift a capital or symbol would add.
            if let stroke = usLayout[Character(character.lowercased())] ?? usLayout[character] {
                KeyStroke(usage: stroke.usage, modifiers: [])
            } else {
                throw UIDriverError(.unsupported, "\"\(character)\" isn't a key on a US keyboard")
            }
        }
    }

    static func strokes(for text: String) throws -> [KeyStroke] {
        try text.map { character in
            guard let stroke = usLayout[character] else {
                throw UIDriverError(
                    .unsupported,
                    "Can't type \"\(character)\": the hardware keyboard covers printable ASCII on a US layout"
                )
            }
            return stroke
        }
    }

    func send(to device: SDBDevice) throws {
        for modifier in modifiers {
            try device.sendKeyUsage(modifier, down: true)
        }
        try device.sendKeyUsage(usage, down: true)
        try device.sendKeyUsage(usage, down: false)
        for modifier in modifiers.reversed() {
            try device.sendKeyUsage(modifier, down: false)
        }
    }
}
