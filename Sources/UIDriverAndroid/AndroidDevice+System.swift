import BridgeCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
import UIDriver

/// App data, gestures, device settings, system dialogs, and diagnostics.
/// Gestures, sliders, the clipboard, rotation, and system dialogs go through
/// the agent. The rest goes through `adb`, `am`, `pm`, `cmd`, and the emulator console.
extension AndroidDevice {

    // MARK: Apps

    public func uninstall(_ artifact: AppArtifact) async throws {
        _ = try await sdk.adb(["uninstall", artifact.identifier], serial: serial, allowFailure: true)
    }

    /// `pm clear`: deletes the app's data and ends it, as a fresh install would.
    public func clearData(_ artifact: AppArtifact) async throws {
        let output = try await sdk.shell(serial, ["pm", "clear", artifact.identifier])
        guard output.contains("Success") else {
            throw UIDriverError(.inputFailed, "`pm clear \(artifact.identifier)` failed: \(output.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
    }

    /// Whether `package` is debuggable (`run-as` works only for debuggable apps).
    func isDebuggable(_ package: String) async throws -> Bool {
        let result = try await sdk.adb(["shell", "run-as \(package) true"], serial: serial, timeout: .seconds(20), allowFailure: true)
        return result.status == 0 && !result.output.contains("not debuggable") && !result.errorOutput.contains("not debuggable")
    }

    /// Sets the app's locale before launch (Android 13 and later), or resets
    /// one an earlier launch set.
    func applyLocale(_ locale: String?, to package: String) async throws {
        if let locale {
            let command = ["cmd", "locale", "set-app-locales", package, "--locales", locale].map(AndroidSDK.quote).joined(separator: " ")
            let result = try await sdk.adb(["shell", command], serial: serial, allowFailure: true)
            let output = (result.output + result.errorOutput).trimmingCharacters(in: .whitespacesAndNewlines)
            let failed = output.lowercased().split(whereSeparator: \.isNewline).contains { $0.hasPrefix("error") || $0.hasPrefix("unknown") }
            guard result.status == 0, !failed else {
                throw UIDriverError(.unsupported, "\(name) couldn't set \(package)'s locale (per-app locales need Android 13): \(output)")
            }
            localizedPackages.withLock { _ = $0.insert(package) }
        } else if localizedPackages.withLock({ $0.remove(package) }) != nil {
            _ = try await sdk.shell(serial, ["cmd", "locale", "set-app-locales", package, "--locales", ""], allowFailure: true)
        }
    }

    // MARK: Gestures

    public func perform(_ gesture: TouchGesture) async throws {
        if try await withAgent(.inputFailed, { try await $0.gesture(gesture) }) != nil {
            return
        }
        guard gesture.fingers.count == 1, let path = gesture.fingers.first, let start = path.first, let end = path.last else {
            throw UIDriverError(.unsupported, "\(name) performs multi-finger gestures only with UIDriver's agent")
        }
        try await drag(from: start, to: end, duration: gesture.duration)
    }

    public func adjust(elementAt point: CGPoint, toNormalizedPosition position: Double) async throws -> Bool {
        try await withAgent(.inputFailed, repeatable: true) { try await $0.setProgress(x: point.x, y: point.y, position: position) } ?? false
    }

    public func accessibilityAdjust(at point: CGPoint, by steps: Int) async throws {
        if try await withAgent(.inputFailed, { try await $0.adjust(x: point.x, y: point.y, steps: steps) }) != nil {
            return
        }
        throw UIDriverError(.unsupported, "\(name) adjusts elements through accessibility only with UIDriver's agent")
    }

    // MARK: System

    /// `am start -a VIEW -d <url>`, limited to the app's package when given.
    public func open(_ url: URL, in app: AppArtifact?) async throws {
        let output = try await sdk.shell(
            serial,
            ["am", "start", "-W", "-a", "android.intent.action.VIEW", "-d", url.absoluteString] + (app.map { [$0.identifier] } ?? [])
        )
        if let error = AndroidSDK.activityManagerError(in: output) {
            throw UIDriverError(.inputFailed, "Couldn't open \(url) on \(name): \(error)")
        }
    }

    /// `cmd uimode night`.
    public func appearance() async throws -> DeviceAppearance {
        let output = try await sdk.shell(serial, ["cmd", "uimode", "night"])
        return output.lowercased().contains("yes") ? .dark : .light
    }

    public func setAppearance(_ appearance: DeviceAppearance) async throws {
        _ = try await sdk.shell(serial, ["cmd", "uimode", "night", appearance == .dark ? "yes" : "no"])
    }

    /// Portrait is the natural orientation. Landscape left has the top of the
    /// device on the left (`Surface.ROTATION_90`).
    public func orientation() async throws -> DeviceOrientation {
        let rotation: Int
        if let value = try await withAgent(.deviceUnavailable, repeatable: true, { try await $0.rotation() }) {
            rotation = value
        } else {
            rotation = try await Int(sdk.shell(serial, ["settings", "get", "system", "user_rotation"]).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        }
        return Self.orientation(rotation: rotation)
    }

    /// Locks the display at `orientation`, through the agent's UiAutomation
    /// (and the stored settings, for when it isn't running).
    ///
    /// Set it while an app that can rotate is in front: while a portrait-only
    /// app (like the launcher) is, Android saves the rotation it found and puts
    /// it back when that app leaves (`DisplayRotationReversionController`).
    public func setOrientation(_ orientation: DeviceOrientation) async throws {
        let rotation = Self.rotation(for: orientation)
        _ = try await sdk.adb(
            ["shell", "settings put system accelerometer_rotation 0; settings put system user_rotation \(rotation)"],
            serial: serial
        )
        _ = try await withAgent(.inputFailed, repeatable: true) { try await $0.setRotation(rotation) }
    }

    static func rotation(for orientation: DeviceOrientation) -> Int {
        switch orientation {
        case .portrait: 0
        case .landscapeLeft: 1
        case .portraitUpsideDown: 2
        case .landscapeRight: 3
        }
    }

    static func orientation(rotation: Int) -> DeviceOrientation {
        switch rotation {
        case 1: .landscapeLeft
        case 2: .portraitUpsideDown
        case 3: .landscapeRight
        default: .portrait
        }
    }

    /// The emulator console's `geo fix`. Emulators keep the last fix, so
    /// clearing it does nothing. Real devices can't simulate a location.
    public func setLocation(_ location: DeviceLocation?) async throws {
        guard let location else {
            return
        }
        guard serial.hasPrefix("emulator-") else {
            throw UIDriverError(.unsupported, "\(name) isn't an emulator, so it can't simulate a location")
        }
        let result = try await sdk.adb(["emu", "geo", "fix", "\(location.longitude)", "\(location.latitude)"], serial: serial, allowFailure: true)
        guard result.status == 0, !result.output.contains("KO") else {
            throw UIDriverError(.inputFailed, "The emulator refused the location: \(result.output) \(result.errorOutput)")
        }
    }

    /// Android runtime permissions for each `AppPermission`.
    static func permissions(for permission: AppPermission) -> [String] {
        switch permission {
        case .camera: ["android.permission.CAMERA"]
        case .microphone: ["android.permission.RECORD_AUDIO"]
        case .location: ["android.permission.ACCESS_FINE_LOCATION", "android.permission.ACCESS_COARSE_LOCATION"]
        case .contacts: ["android.permission.READ_CONTACTS"]
        case .photos: ["android.permission.READ_MEDIA_IMAGES"]
        case .calendar: ["android.permission.READ_CALENDAR"]
        case .notifications: ["android.permission.POST_NOTIFICATIONS"]
        case let .platform(name): [name.contains(".") ? name : "android.permission.\(name)"]
        }
    }

    /// `pm grant` and `pm revoke`. A reset also clears the user's choice, so
    /// the app asks again.
    public func setPermission(_ permission: AppPermission, to state: PermissionState, for app: AppArtifact) async throws {
        for name in Self.permissions(for: permission) {
            switch state {
            case .granted:
                try await pm(["grant", app.identifier, name])
            case .denied:
                try await pm(["revoke", app.identifier, name])
                _ = try await sdk.shell(serial, ["pm", "set-permission-flags", app.identifier, name, "user-set", "user-fixed"], allowFailure: true)
            case .reset:
                let target = "\(AndroidSDK.quote(app.identifier)) \(AndroidSDK.quote(name))"
                _ = try await sdk.adb(
                    ["shell", "pm revoke \(target); pm clear-permission-flags \(target) user-set user-fixed"],
                    serial: serial,
                    allowFailure: true
                )
            }
        }
    }

    private func pm(_ arguments: [String]) async throws {
        let result = try await sdk.adb(["shell", (["pm"] + arguments).map(AndroidSDK.quote).joined(separator: " ")], serial: serial, allowFailure: true)
        let output = (result.output + result.errorOutput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard result.status == 0, !output.contains("Exception") else {
            throw UIDriverError(.inputFailed, "`pm \(arguments.joined(separator: " "))` failed on \(name): \(output)")
        }
    }

    public func clipboardText() async throws -> String? {
        guard let text = try await withAgent(.deviceUnavailable, repeatable: true, { try await $0.clipboard() }) else {
            throw UIDriverError(.unsupported, "\(name) reads its clipboard only with UIDriver's agent")
        }
        return text.isEmpty ? nil : text
    }

    public func setClipboardText(_ text: String) async throws {
        if try await withAgent(.inputFailed, repeatable: true, { try await $0.setClipboard(text) }) == nil {
            throw UIDriverError(.unsupported, "\(name) sets its clipboard only with UIDriver's agent")
        }
    }

    /// Every window, system dialogs included, through the agent.
    public func systemSnapshot(maxDepth: Int) async throws -> ElementSnapshot {
        if let document = try await withAgent(.deviceUnavailable, repeatable: true, {
            try await $0.windows(maxDepth: maxDepth, idle: idleWindow, idleTimeout: .seconds(3))
        }) {
            return try UIAutomatorHierarchy.parse(document: document)
        }
        return try await snapshot(maxDepth: maxDepth)
    }

    // MARK: Diagnostics

    /// The device command for `logcat` since `date`. The device works out the
    /// time itself, from how long ago that was: its clock can be off by hours
    /// (an emulator's stops while the computer sleeps).
    static func logcat(_ arguments: String, since date: Date, now: Date = Date()) -> String {
        let elapsed = max(0, Int(now.timeIntervalSince(date).rounded(.up))) + 1
        return "logcat -d -v threadtime -T \"$(($(date +%s) - \(elapsed))).000\" \(arguments)"
    }

    /// `logcat` lines from the app's process since `date`.
    public func logs(for process: LaunchedProcess, since date: Date) async throws -> String? {
        guard let pid = process.processIdentifier else {
            return nil
        }
        let output = try await sdk.adb(["shell", Self.logcat("--pid=\(pid)", since: date)], serial: serial, timeout: .seconds(30), allowFailure: true).output
        let text = output.trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Java and native crashes since `date`, from logcat's crash buffer, for
    /// the app's process or package.
    public func crashReports(for process: LaunchedProcess, since date: Date) async throws -> [CrashReport] {
        let output = try await sdk.adb(["shell", Self.logcat("-b crash", since: date)], serial: serial, timeout: .seconds(30), allowFailure: true).output
        let lines = Self.crashLines(in: output, package: process.appIdentifier, pid: process.processIdentifier)
        guard !lines.isEmpty else {
            return []
        }
        return [CrashReport(name: "logcat-crash", contents: lines.joined(separator: "\n"))]
    }

    /// The lines of a `threadtime` log that belong to crashes of `package`:
    /// everything written by the app itself, and by any process that names it
    /// (a native crash is written up by another one, which names it once).
    static func crashLines(in log: String, package: String, pid: Int32?) -> [Substring] {
        // "12-24 10:00:00.000  1234  1256 E AndroidRuntime: …"
        func writer(_ line: Substring) -> Int32? {
            let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            return fields.count == 4 ? Int32(fields[2]) : nil
        }
        let lines = log.split(whereSeparator: \.isNewline)
        var writers = Set(lines.filter { $0.contains(package) }.compactMap(writer))
        if let pid {
            writers.insert(pid)
        }
        return lines.filter { line in writer(line).map(writers.contains) == true }
    }

    /// The app's idle beacon serves an abstract socket (no permission needed),
    /// which the host reaches through one `adb forward`.
    public func idleEndpoint() async throws -> IdleEndpoint? {
        let name = "uidriver-idle-\(UUID().uuidString.prefix(8).lowercased())"
        let port = Locked<UInt16?>(nil)
        return IdleEndpoint(address: name) { [sdk, serial] in
            let forwarded: UInt16
            if let existing = port.value {
                forwarded = existing
            } else {
                let output = try await sdk.adb(["forward", "tcp:0", "localabstract:\(name)"], serial: serial, timeout: .seconds(10)).output
                guard let value = UInt16(output.trimmingCharacters(in: .whitespacesAndNewlines)) else {
                    throw IdleChannelError("`adb forward … localabstract:\(name)` didn't return a port: \(output)")
                }
                port.value = value
                forwarded = value
            }
            return try SocketIdleChannel.connect(localPort: forwarded)
        } cleanUp: { [sdk, serial] in
            if let forwarded = port.withLock({ port in defer { port = nil }
                return port
            }) {
                _ = try? await sdk.adb(["forward", "--remove", "tcp:\(forwarded)"], serial: serial, timeout: .seconds(10), allowFailure: true)
            }
        }
    }

    /// `screenrecord` on the device, stopped with SIGINT and pulled off. It
    /// records up to three minutes.
    public func startRecording() async throws -> any ScreenRecording {
        let remote = "/data/local/tmp/uidriver-\(UUID().uuidString.prefix(8)).mp4"
        let process = try InteractiveProcess.launch(
            URL(fileURLWithPath: sdk.adb),
            arguments: ["-s", serial, "shell", "screenrecord", "--time-limit", "180", remote],
            name: "screenrecord"
        )
        let recording = AndroidScreenRecording(device: self, process: process, remote: remote)
        let started: Bool?
        do {
            // screenrecord creates the file once it's recording.
            started = try await Polling.until(.seconds(10), every: .milliseconds(100)) { () -> Bool? in
                if process.exit != nil {
                    return false
                }
                let listing = try await sdk.shell(serial, ["ls", remote], allowFailure: true)
                return listing.contains("No such file") || listing.isEmpty ? nil : true
            }
        } catch {
            await withoutCancellation { await recording.cancel() }
            throw error
        }
        guard started == true else {
            await recording.cancel()
            let output = (process.output + process.errorOutput).trimmingCharacters(in: .whitespacesAndNewlines)
            throw UIDriverError(.deviceUnavailable, "screenrecord didn't start on \(name)\(output.isEmpty ? "" : ": \(output)")")
        }
        return recording
    }
}

/// A `screenrecord` in progress on a device.
struct AndroidScreenRecording: ScreenRecording {

    let device: AndroidDevice
    let process: InteractiveProcess
    let remote: String

    func stop() async throws -> Data {
        await finish()
        let local = FileManager.default.temporaryDirectory.appendingPathComponent("uidriver-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: local) }
        _ = try await device.sdk.adb(["pull", remote, local.path], serial: device.serial, timeout: .seconds(60))
        _ = try? await device.sdk.shell(device.serial, ["rm", "-f", remote], allowFailure: true)
        return try Data(contentsOf: local)
    }

    func cancel() async {
        await finish()
        _ = try? await device.sdk.shell(device.serial, ["rm", "-f", remote], allowFailure: true)
    }

    private func finish() async {
        // SIGINT makes screenrecord finish the file properly.
        _ = try? await device.sdk.shell(device.serial, ["pkill", "-INT", "screenrecord"], allowFailure: true)
        _ = try? await process.waitForExit(timeout: .seconds(10))
        await process.terminate()
    }
}
