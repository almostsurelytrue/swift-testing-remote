import BridgeCore
import CoreGraphics
import CSimBridge
import Foundation
import UIDriver

/// App data, gestures, device settings, and diagnostics, mostly through
/// `simctl`. Orientation is the exception: simulators have no supported way
/// to rotate from outside (`simctl` has none, and Simulator.app's own path is
/// private), so it's reported as unsupported.
extension IOSSimulatorDevice {

    /// `-AppleLanguages (de-DE) -AppleLocale de_DE` for `de-DE`.
    static func localeArguments(_ locale: String?) -> [String] {
        guard let locale, !locale.isEmpty else {
            return []
        }
        return ["-AppleLanguages", "(\(locale))", "-AppleLocale", locale.replacingOccurrences(of: "-", with: "_")]
    }

    // MARK: Apps

    /// `simctl launch` without `--terminate-running-process` brings a running
    /// app to the front and reports its existing process.
    public func activate(_ process: LaunchedProcess, artifact: AppArtifact) async throws {
        guard let pid = process.processIdentifier, LocalProcessState.state(of: pid) != .notRunning else {
            throw UIDriverError(.appNotReady, "\(process.appIdentifier)'s original process is no longer running on \(name)")
        }
        let result = try await Simctl.run(["launch", id, artifact.identifier], in: deviceSet)
        let reported = result.output.split(separator: ":").last.flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
        guard reported == pid else {
            throw UIDriverError(.appNotReady, "\(artifact.identifier) came to the front as a new process (\(reported.map(String.init) ?? "?")), not \(pid)")
        }
    }

    public func uninstall(_ artifact: AppArtifact) async throws {
        _ = try await Simctl.run(["uninstall", id, artifact.identifier], in: deviceSet)
    }

    /// Reinstalls the app, the only way to clear everything it stored
    /// (`cfprefsd` caches preferences in memory, so deleting files isn't
    /// enough). The keychain survives, as it does on a device.
    public func clearData(_ artifact: AppArtifact) async throws {
        _ = try await Simctl.run(["terminate", id, artifact.identifier], in: deviceSet, allowFailure: true)
        guard artifact.location != nil else {
            throw UIDriverError(.unsupported, "\(artifact.identifier) has no build to reinstall, so its data can't be cleared")
        }
        try await uninstall(artifact)
        try await install(artifact)
    }

    // MARK: Gestures

    /// One or two fingers. Moves are spaced at least 20 ms apart, since
    /// SimulatorKit drops events less than 16 ms after the previous one.
    /// Two-finger pinches and taps work. iOS doesn't recognize two-finger
    /// rotations sent this way.
    public func perform(_ gesture: TouchGesture) async throws {
        guard (1 ... 2).contains(gesture.fingers.count), let count = gesture.fingers.first?.count, count > 0 else {
            throw UIDriverError(.unsupported, "iOS simulators take one- and two-finger gestures, not \(gesture.fingers.count)")
        }
        let minimum = Duration.milliseconds(20)
        let interval = count > 1 ? gesture.duration / (count - 1) : .zero
        let stride = interval < minimum && interval > .zero ? Int((minimum / interval).rounded(.up)) : 1
        var indices = Array(Swift.stride(from: 0, to: count, by: stride))
        if indices.last != count - 1 {
            indices.append(count - 1)
        }
        let step = max(interval * stride, minimum)
        let fingers = gesture.fingers
        func send(_ phase: SDBTouchPhase, _ index: Int) async throws {
            let first = fingers[0][index]
            if fingers.count == 2 {
                let second = fingers[1][index]
                try await connection.perform { try $0.send(phase, at: first, secondPoint: second) }
            } else {
                try await connection.perform { try $0.send(phase, at: first) }
            }
        }
        var current = indices[0]
        try await send(.down, current)
        try await lifting {
            for index in indices.dropFirst().dropLast() {
                try await Task.sleep(for: step)
                current = index
                try await send(.move, index)
            }
            if indices.count > 1 {
                try await Task.sleep(for: step)
                current = indices[indices.count - 1]
            }
        } lift: {
            try await send(.up, current)
            if fingers.count == 2 {
                // One two-finger lift leaves the second touch down in the app, so its
                // next gesture would start with a phantom finger. Lift again.
                try? await Task.sleep(for: minimum)
                try await send(.up, current)
            }
        }
    }

    public func accessibilityAdjust(at point: CGPoint, by steps: Int) async throws {
        try await connection.perform { try $0.adjustElement(at: point, steps: steps) }
    }

    // MARK: System

    public func open(_ url: URL, in app: AppArtifact?) async throws {
        _ = try await Simctl.run(["openurl", id, url.absoluteString], in: deviceSet)
    }

    public func appearance() async throws -> DeviceAppearance {
        let output = try await Simctl.run(["ui", id, "appearance"], in: deviceSet).output.trimmingCharacters(in: .whitespacesAndNewlines)
        return DeviceAppearance(rawValue: output) ?? .light
    }

    public func setAppearance(_ appearance: DeviceAppearance) async throws {
        _ = try await Simctl.run(["ui", id, "appearance", appearance.rawValue], in: deviceSet)
    }

    public func orientation() async throws -> DeviceOrientation {
        throw Self.noRotation
    }

    public func setOrientation(_ orientation: DeviceOrientation) async throws {
        throw Self.noRotation
    }

    static var noRotation: UIDriverError {
        UIDriverError(
            .unsupported,
            "iOS simulators can't be rotated from outside: simctl has no command for it. Use UITesting's Device.rotate(to:) in a UI-test bundle, or a landscape-only layout in the app."
        )
    }

    public func setLocation(_ location: DeviceLocation?) async throws {
        let arguments = location.map { ["set", "\($0.latitude),\($0.longitude)"] } ?? ["clear"]
        _ = try await Simctl.run(["location", id] + arguments, in: deviceSet)
    }

    /// `simctl privacy`. Simulators have no camera, and notification
    /// permission isn't a privacy service, so those two are unsupported.
    /// Changing a permission ends the app if it's running.
    public func setPermission(_ permission: AppPermission, to state: PermissionState, for app: AppArtifact) async throws {
        let service = switch permission {
        case .microphone: "microphone"
        case .location: "location"
        case .contacts: "contacts"
        case .photos: "photos"
        case .calendar: "calendar"
        case let .platform(name): name
        case .camera, .notifications:
            throw UIDriverError(.unsupported, "iOS simulators can't set the \(permission) permission (simctl privacy has no such service)")
        }
        let action = switch state {
        case .granted: "grant"
        case .denied: "revoke"
        case .reset: "reset"
        }
        _ = try await Simctl.run(["privacy", id, action, service, app.identifier], in: deviceSet)
    }

    /// `simctl pbcopy` and `pbpaste` read and write text in the locale's
    /// encoding, which isn't UTF-8 in a test process with no `LANG`.
    static let utf8 = ["LANG": "en_US.UTF-8", "LC_ALL": "en_US.UTF-8"]

    public func clipboardText() async throws -> String? {
        let output = try await Simctl.run(["pbpaste", id], in: deviceSet, environment: Self.utf8).output
        return output.isEmpty ? nil : output
    }

    public func setClipboardText(_ text: String) async throws {
        _ = try await Simctl.run(["pbcopy", id], in: deviceSet, environment: Self.utf8, input: Data(text.utf8))
    }

    // MARK: Diagnostics

    /// The unified log for the app's process since `date`, from inside the simulator.
    public func logs(for process: LaunchedProcess, since date: Date) async throws -> String? {
        guard let pid = process.processIdentifier else {
            return nil
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        let result = try await Simctl.run(
            [
                "spawn", id, "log", "show", "--style", "compact", "--info", "--debug",
                "--start", formatter.string(from: date.addingTimeInterval(-1)),
                "--predicate", "processID == \(pid)",
            ],
            in: deviceSet,
            timeout: .seconds(60),
            allowFailure: true
        )
        let lines = result.output.split(separator: "\n", omittingEmptySubsequences: false).dropFirst() // the header
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Simulator apps' crash reports land in the Mac's DiagnosticReports.
    public func crashReports(for process: LaunchedProcess, since date: Date) async throws -> [CrashReport] {
        let directory = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
        let files = (try? FileManager.default.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey]
        )) ?? []
        return files
            .filter { $0.pathExtension == "ips" }
            .filter { (try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate).map { $0 >= date.addingTimeInterval(-1) } ?? false }
            .compactMap { file -> CrashReport? in
                guard let text = try? String(contentsOf: file, encoding: .utf8),
                      Self.isCrashReport(text, of: process, on: id)
                else {
                    return nil
                }
                return CrashReport(name: file.deletingPathExtension().lastPathComponent, contents: String(text.prefix(512 * 1024)))
            }
    }

    /// Whether an `.ips` report is about this process, or about another run of
    /// the same app on the same simulator (one the test relaunched). Reports
    /// name the simulator in `coalitionName`. The same app on other simulators,
    /// which tests running in parallel have, doesn't count.
    static func isCrashReport(_ text: String, of process: LaunchedProcess, on udid: String) -> Bool {
        if let pid = process.processIdentifier, text.contains("\"pid\" : \(pid),") || text.contains("\"pid\":\(pid),") {
            return true
        }
        let header = text.prefix { $0 != "\n" }
        return header.contains("\"bundleID\":\"\(process.appIdentifier)\"") && text.contains("SimDevice.\(udid)")
    }

    /// `simctl io recordVideo`, stopped with SIGINT as simctl expects.
    public func startRecording() async throws -> any ScreenRecording {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("uidriver-\(UUID().uuidString).mp4")
        let process = try InteractiveProcess.launch(
            URL(fileURLWithPath: "/usr/bin/xcrun"),
            arguments: ["simctl"] + deviceSet.simctlArguments + ["io", id, "recordVideo", "--codec=h264", "--force", file.path],
            name: "simctl recordVideo"
        )
        let recording = IOSScreenRecording(process: process, file: file)
        let ready: Bool?
        do {
            ready = try await Polling.until(.seconds(10), every: .milliseconds(50)) {
                process.errorOutput.contains("Recording started") ? true : process.exit != nil ? false : nil
            }
        } catch {
            await withoutCancellation { await recording.cancel() }
            throw error
        }
        guard ready == true else {
            await recording.cancel()
            let output = process.errorOutput.trimmingCharacters(in: .whitespacesAndNewlines)
            throw UIDriverError(.deviceUnavailable, "simctl couldn't start recording \(name)'s screen\(output.isEmpty ? "" : ": \(output)")")
        }
        return recording
    }
}

/// A `simctl io recordVideo` in progress.
struct IOSScreenRecording: ScreenRecording {

    let process: InteractiveProcess
    let file: URL

    func stop() async throws -> Data {
        await finish()
        defer { try? FileManager.default.removeItem(at: file) }
        return try Data(contentsOf: file)
    }

    func cancel() async {
        await finish()
        try? FileManager.default.removeItem(at: file)
    }

    private func finish() async {
        // simctl writes out the movie after SIGINT. Give it time.
        process.send(signal: SIGINT)
        _ = try? await process.waitForExit(timeout: .seconds(15))
        await process.terminate()
    }
}
