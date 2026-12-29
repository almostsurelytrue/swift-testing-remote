#if canImport(UIKit)
import CoreLocation
import Foundation
import Testing
import UIKit
import XCUIAutomation

/// The device the tests run on: its hardware buttons, orientation, appearance,
/// and simulated location.
///
///     try await Device.current.press(.home)
///     try await Device.current.rotate(to: .landscapeLeft)
///     Device.current.appearance = .dark
///
/// Orientation, appearance, and location changed during a `.launchesApp` test
/// case are put back when it ends, so the next test starts from the same
/// device state. To start a test in a given state, use the trait's
/// `orientation:` and `appearance:` parameters instead.
@MainActor
public struct Device {

    // MARK: Buttons

    public enum Button: Sendable, Hashable, CaseIterable, CustomStringConvertible {

        case home
        case volumeUp
        case volumeDown
        case action
        case camera

        public var description: String {
            switch self {
            case .home: "Home"
            case .volumeUp: "Volume Up"
            case .volumeDown: "Volume Down"
            case .action: "Action"
            case .camera: "Camera"
            }
        }

        var xcui: XCUIDevice.Button {
            switch self {
            case .home: .home
            // Marked unavailable in the Simulator, so named by raw value.
            // `hasButton` reports them missing there.
            case .volumeUp: XCUIDevice.Button(rawValue: 2)!
            case .volumeDown: XCUIDevice.Button(rawValue: 3)!
            case .action: .action
            case .camera: .camera
            }
        }
    }

    // MARK: Orientation

    public enum Orientation: Sendable, Hashable, CustomStringConvertible {

        case unknown
        case portrait
        case portraitUpsideDown
        case landscapeLeft
        case landscapeRight
        case faceUp
        case faceDown

        public var isLandscape: Bool {
            self == .landscapeLeft || self == .landscapeRight
        }

        public var isPortrait: Bool {
            self == .portrait || self == .portraitUpsideDown
        }

        public var description: String {
            switch self {
            case .unknown: "unknown"
            case .portrait: "portrait"
            case .portraitUpsideDown: "portrait upside down"
            case .landscapeLeft: "landscape left"
            case .landscapeRight: "landscape right"
            case .faceUp: "face up"
            case .faceDown: "face down"
            }
        }

        var uiKit: UIDeviceOrientation {
            switch self {
            case .unknown: .unknown
            case .portrait: .portrait
            case .portraitUpsideDown: .portraitUpsideDown
            case .landscapeLeft: .landscapeLeft
            case .landscapeRight: .landscapeRight
            case .faceUp: .faceUp
            case .faceDown: .faceDown
            }
        }

        init(_ orientation: UIDeviceOrientation) {
            switch orientation {
            case .portrait: self = .portrait
            case .portraitUpsideDown: self = .portraitUpsideDown
            case .landscapeLeft: self = .landscapeLeft
            case .landscapeRight: self = .landscapeRight
            case .faceUp: self = .faceUp
            case .faceDown: self = .faceDown
            default: self = .unknown
            }
        }
    }

    // MARK: Appearance

    public enum Appearance: Sendable, Hashable, CustomStringConvertible {

        case unspecified
        case light
        case dark

        public var description: String {
            switch self {
            case .unspecified: "unspecified"
            case .light: "light"
            case .dark: "dark"
            }
        }

        var xcui: XCUIDevice.Appearance {
            switch self {
            case .unspecified: .unspecified
            case .light: .light
            case .dark: .dark
            }
        }

        init(_ appearance: XCUIDevice.Appearance) {
            switch appearance {
            case .light: self = .light
            case .dark: self = .dark
            default: self = .unspecified
            }
        }
    }

    // MARK: Location

    public struct Location: Sendable, Hashable, CustomStringConvertible {

        public var latitude: Double
        public var longitude: Double

        public var description: String {
            "\(latitude), \(longitude)"
        }

        public init(latitude: Double, longitude: Double) {
            self.latitude = latitude
            self.longitude = longitude
        }
    }

    public static var current: Device {
        Device()
    }

    public var orientation: Orientation {
        Orientation(device.orientation)
    }

    /// Light or Dark Mode, system-wide.
    public var appearance: Appearance {
        get { Appearance(device.appearance) }
        nonmutating set {
            Transcript.current?.record("appearance \(newValue)")
            device.appearance = newValue.xcui
        }
    }

    /// The location the device reports to apps, or `nil` for none simulated.
    public var simulatedLocation: Location? {
        get {
            device.location.map { Location(latitude: $0.location.coordinate.latitude, longitude: $0.location.coordinate.longitude) }
        }
        nonmutating set {
            Transcript.current?.record("simulated location \(newValue.map(\.description) ?? "none")")
            device.location = newValue.map { XCUILocation(location: CLLocation(latitude: $0.latitude, longitude: $0.longitude)) }
        }
    }

    private var device: XCUIDevice {
        .shared
    }

    /// Whether the device has `button`. Home is pressable on every iPhone and
    /// iPad, with or without a physical button.
    public func hasButton(_ button: Button) -> Bool {
        button == .home || device.hasHardwareButton(button.xcui)
    }

    /// Presses a hardware button. Fails at the caller if the device doesn't
    /// have it (the Simulator has no volume buttons, for example).
    public func press(_ button: Button, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        let isAvailable = hasButton(button)
        Transcript.current?.record("press \(button)")
        try #require(isAvailable, Comment(rawValue: "This device has no \(button) button to press."), sourceLocation: sourceLocation)
        device.press(button.xcui)
    }

    /// Rotates the device and waits until it reports the new orientation.
    public func rotate(to orientation: Orientation, sourceLocation: SourceLocation = #_sourceLocation) async throws {
        Transcript.current?.record("rotate to \(orientation)")
        device.orientation = orientation.uiKit
        let rotated = try await poll(for: .seconds(5)) { self.orientation == orientation }
        try #require(
            rotated,
            Comment(rawValue: "The device didn't rotate to \(orientation) within 5 seconds. It's \(self.orientation)."),
            sourceLocation: sourceLocation
        )
    }

    // MARK: System

    /// Opens `url` with its default app, as tapping a link would (a universal
    /// link, say).
    public func open(_ url: URL) {
        Transcript.current?.record("open \(url.absoluteString)")
        device.system.open(url)
    }

    /// Attaches a screenshot of the whole screen, whatever app is in front.
    public func attachScreenshot(named name: String = "screen", sourceLocation: SourceLocation = #_sourceLocation) {
        Attachment.record(XCUIScreen.main.screenshot().image, named: name, sourceLocation: sourceLocation)
    }
}

/// The device settings a test case can change, recorded when it starts so its
/// changes can be undone when it ends.
@MainActor
struct DeviceState {

    var orientation: Device.Orientation
    var appearance: Device.Appearance
    var location: Device.Location?
    /// `nil` where VoiceOver can't be controlled (before iOS 27).
    var voiceOver: Bool?

    static func capture() -> DeviceState {
        let device = Device.current
        return DeviceState(
            orientation: device.orientation,
            appearance: device.appearance,
            location: device.simulatedLocation,
            voiceOver: device.voiceOverIsEnabled
        )
    }

    /// Puts back whatever differs from this state. A simulator reports its
    /// orientation as unknown, and its appearance as unspecified, until
    /// something sets them. Those mean portrait and light.
    func restore() {
        let device = Device.current
        if device.orientation != orientation {
            device.orientationForRestore = orientation.isPortrait || orientation.isLandscape ? orientation : .portrait
        }
        if device.appearance != appearance {
            device.appearance = appearance == .unspecified ? .light : appearance
        }
        if device.simulatedLocation != location {
            device.simulatedLocation = location
        }
        if let voiceOver, device.voiceOverIsEnabled != voiceOver {
            device.setVoiceOver(voiceOver)
        }
    }
}

extension Device {

    /// Sets the orientation without waiting, for teardown.
    fileprivate var orientationForRestore: Orientation {
        get { orientation }
        nonmutating set { device.orientation = newValue.uiKit }
    }

    /// Applies a launch configuration's device settings.
    func apply(orientation: Orientation?, appearance: Appearance?) {
        if let orientation {
            device.orientation = orientation.uiKit
        }
        if let appearance {
            device.appearance = appearance.xcui
        }
    }
}
#endif
