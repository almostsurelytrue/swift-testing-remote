import AVFAudio
import SwiftUI
import UIDriverApp

@main
struct DemoApp: App {

    init() {
        // Serves idle state to UIDriver tests that ask for it (`waitsForIdle`).
        // Otherwise it does nothing.
        UIDriverIdle.startIfRequested()
        Self.exitIfAskedToFailLaunching()
    }

    /// `FAIL_LAUNCHES=<n>` exits during the first n launches, for tests of
    /// `launchAttempts`. The launch after those works, and starts the count over.
    private static func exitIfAskedToFailLaunching() {
        guard let failures = ProcessInfo.processInfo.environment["FAIL_LAUNCHES"].flatMap(Int.init) else {
            return
        }
        let key = "failedLaunches"
        let failed = UserDefaults.standard.integer(forKey: key)
        UserDefaults.standard.set(failed < failures ? failed + 1 : 0, forKey: key)
        UserDefaults.standard.synchronize()
        if failed < failures {
            exit(1)
        }
    }

    var body: some Scene {
        WindowGroup {
            // `-TasksDemo` shows a to-do app for UI tests with longer flows (App/Tasks).
            if ProcessInfo.processInfo.arguments.contains("-CoordinateDragDemo") {
                CoordinateDragDemo()
            } else if ProcessInfo.processInfo.arguments.contains("-TextFocusDemo") {
                TextFocusDemo()
            } else if ProcessInfo.processInfo.arguments.contains("-TasksDemo") {
                TasksRootView()
            } else if ProcessInfo.processInfo.arguments.contains("-Showcase") {
                ShowcaseDemo()
            } else {
                ContentView()
            }
        }
    }
}

struct ContentView: View {

    /// Extra controls for device and permission tests, off by default so the
    /// screen stays the same as the Android twin's.
    private let showsSystemDemo = ProcessInfo.processInfo.arguments.contains("-SystemDemo")

    @State
    private var count = Int(ProcessInfo.processInfo.environment["START_COUNT"] ?? "") ?? 0
    @State
    private var showsMessage = false
    @State
    private var name = ""
    @State
    private var microphone = "not requested"
    @Environment(\.colorScheme)
    private var colorScheme

    var body: some View {
        VStack(spacing: 20) {
            Text("Count: \(count)").accessibilityIdentifier("countLabel")
            Button("Increment") { count += 1 }.accessibilityIdentifier("incrementButton")

            Button("Show Message") {
                Task {
                    try? await Task.sleep(for: .seconds(1))
                    showsMessage = true
                }
            }
            .accessibilityIdentifier("showMessageButton")
            if showsMessage {
                Text("Hello from the app").accessibilityIdentifier("delayedMessage")
            }

            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("nameField")
                .padding(.horizontal)
            Text(name.isEmpty ? "Hello!" : "Hello, \(name)!").accessibilityIdentifier("greetingLabel")

            if showsSystemDemo {
                Text("Appearance: \(colorScheme == .dark ? "dark" : "light")").accessibilityIdentifier("appearanceLabel")
                Button("Request Microphone") {
                    Task {
                        microphone = await AVAudioApplication.requestRecordPermission() ? "granted" : "denied"
                    }
                }
                .accessibilityIdentifier("requestMicrophoneButton")
                Text("Microphone: \(microphone)").accessibilityIdentifier("microphoneLabel")
            }
        }
    }
}
