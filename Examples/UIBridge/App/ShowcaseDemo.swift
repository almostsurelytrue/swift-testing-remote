import AVFAudio
import OSLog
import SwiftUI
import UIDriverApp

/// `-Showcase`: one screen of everything UIDriver's newer actions reach —
/// a row-wide toggle, a slider, a stepper, a segmented picker, free text,
/// pinch and rotate, a permission prompt, a deep link, a long list, and one
/// deliberately unlabeled button for accessibility audits. Its Android twin
/// (`ui-driver-example/AndroidDemoApp`, launched with `-Showcase`) uses the
/// same identifiers and text.
struct ShowcaseDemo: View {

    @State
    private var notifications = false
    @State
    private var volume = 0.5
    @State
    private var quantity = 1
    @State
    private var size = "M"
    @State
    private var text = ""
    @State
    private var zoom = "none"
    @State
    private var rotation = "none"
    @State
    private var deepLink = "none"
    @State
    private var microphone = ShowcaseDemo.microphoneStatus
    @State
    private var load = "idle"
    @Environment(\.colorScheme)
    private var colorScheme

    private static var microphoneStatus: String {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: "granted"
        case .denied: "denied"
        default: "undetermined"
        }
    }

    var body: some View {
        VStack(spacing: 6) {
            Text("Appearance: \(colorScheme == .dark ? "dark" : "light")").accessibilityIdentifier("appearanceLabel")
            // The preferred language, which `-AppleLanguages` sets. (`Locale.current`
            // only follows languages the app is localized for, and it's English-only.)
            Text("Language: \(Locale(identifier: Locale.preferredLanguages.first ?? "").language.languageCode?.identifier ?? "?")")
                .accessibilityIdentifier("localeLabel")
            Toggle("Notifications", isOn: $notifications).accessibilityIdentifier("notificationsToggle")
            HStack {
                Text("Volume")
                Slider(value: $volume).accessibilityIdentifier("volumeSlider").accessibilityLabel("Volume")
            }
            Stepper("Quantity: \(quantity)", value: $quantity, in: 0 ... 10).accessibilityIdentifier("quantityStepper")
            Picker("Size", selection: $size) {
                ForEach(["S", "M", "L"], id: \.self) { Text($0) }
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("sizePicker")
            Text("Size: \(size)").accessibilityIdentifier("sizeLabel")
            TextField("Type anything", text: $text)
                .textFieldStyle(.roundedBorder)
                .accessibilityIdentifier("unicodeField")
            Text("Echo: \(text)").accessibilityIdentifier("unicodeEcho")
            RoundedRectangle(cornerRadius: 12)
                .fill(.blue.opacity(0.2))
                .frame(height: 70)
                .overlay(Text("Pinch or rotate"))
                // Separate gestures, each reporting only a clear change, as the
                // Android twin does.
                .simultaneousGesture(MagnifyGesture().onEnded { value in
                    if abs(value.magnification - 1) > 0.2 {
                        zoom = value.magnification > 1 ? "in" : "out"
                    }
                })
                .simultaneousGesture(RotateGesture().onEnded { value in
                    if abs(value.rotation.degrees) > 15 {
                        rotation = value.rotation.degrees > 0 ? "clockwise" : "counterclockwise"
                    }
                })
                .accessibilityElement()
                .accessibilityLabel("Gesture area")
                .accessibilityIdentifier("gestureArea")
            HStack {
                Text("Zoom: \(zoom)").accessibilityIdentifier("zoomLabel")
                Text("Rotation: \(rotation)").accessibilityIdentifier("rotationLabel")
            }
            HStack {
                Button("Use Microphone") {
                    Task { microphone = await AVAudioApplication.requestRecordPermission() ? "granted" : "denied" }
                }
                .accessibilityIdentifier("microphoneButton")
                Text("Microphone: \(microphone)").accessibilityIdentifier("microphoneStatus")
            }
            HStack {
                Text("Deep link: \(deepLink)").lineLimit(1).accessibilityIdentifier("deepLinkLabel")
                // Deliberately unlabeled and small, for accessibility audits.
                Button {} label: { Circle().frame(width: 18, height: 18) }.accessibilityIdentifier("tinyButton")
                // Busy for 1.5 s, which UIDriver's idle synchronization waits out.
                // In this row so the list below keeps its height.
                Button {
                    load = "loading"
                    // Marked busy before the action returns, so a test never sees a gap.
                    let loading = UIDriverIdle.begin("loading")
                    Task {
                        try? await Task.sleep(for: .milliseconds(1500))
                        load = "done"
                        loading.end()
                    }
                } label: {
                    // Wide enough for the audit's 44×44-point minimum area.
                    Text("Load").frame(minWidth: 100)
                }
                .accessibilityIdentifier("loadButton")
                Text("Load: \(load)").lineLimit(1).accessibilityIdentifier("loadStatus")
            }
            List(1 ... 40, id: \.self) { index in
                Text("Item \(index)").accessibilityIdentifier("row-\(index)")
            }
            .listStyle(.plain)
            .accessibilityIdentifier("itemsList")
        }
        .padding(.horizontal)
        .onAppear { Logger(subsystem: "dev.experiment.DemoApp", category: "showcase").info("Showcase appeared") }
        .onOpenURL { url in
            // showcase-demo://open?message=Hello
            deepLink = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "message" }?.value ?? url.absoluteString
        }
    }
}
