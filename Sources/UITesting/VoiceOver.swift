#if canImport(UIKit)
import Foundation
import Testing
import XCUIAutomation

// XCUIDevice.voiceOverService needs Xcode 27 (Swift 6.4).
#if compiler(>=6.4)

/// VoiceOver on the device: turn it on, move its cursor, and read what it
/// says, to test what a VoiceOver user hears and in what order.
///
///     let voiceOver = Device.current.voiceOver
///     try voiceOver.enable()
///     #expect(try voiceOver.moveForward() == "Increment Button")
///     #expect(try voiceOver.moveBackward() == "Count: 0")
///
/// VoiceOver starts on the screen's first element. The first time it's used on
/// a simulator, it downloads assets before it takes commands. The first
/// command waits for that, which can take a few minutes.
///
/// VoiceOver a test turns on is turned off when its test case ends, as is
/// the trait's `.launchesApp(voiceOver: true)`.
@available(iOS 27.0, *)
@MainActor
public struct VoiceOver {

    /// How long a command waits for VoiceOver to start, downloads included.
    private static let startTimeout: Duration = .seconds(300)

    private var service: XCUIVoiceOverService {
        XCUIDevice.shared.voiceOverService
    }

    public var isEnabled: Bool {
        service.isEnabled
    }

    /// Turns VoiceOver on and waits for it to start.
    public func enable(sourceLocation: SourceLocation = #_sourceLocation) throws {
        Transcript.current?.record("VoiceOver on")
        try check("turn VoiceOver on", sourceLocation: sourceLocation) { try service.enable() }
    }

    /// Turns VoiceOver off and waits for it to stop.
    public func disable(sourceLocation: SourceLocation = #_sourceLocation) throws {
        Transcript.current?.record("VoiceOver off")
        try check("turn VoiceOver off", sourceLocation: sourceLocation) { try service.disable() }
    }

    /// Moves to the next element, as a swipe right would, and returns what
    /// VoiceOver says for it ("Increment Button").
    @discardableResult
    public func moveForward(sourceLocation: SourceLocation = #_sourceLocation) throws -> String {
        try speech("move VoiceOver forward", sourceLocation: sourceLocation) { try whenStarted { try service.moveForward() } }
    }

    /// Moves to the previous element, as a swipe left would, and returns what
    /// VoiceOver says for it.
    @discardableResult
    public func moveBackward(sourceLocation: SourceLocation = #_sourceLocation) throws -> String {
        try speech("move VoiceOver backward", sourceLocation: sourceLocation) { try whenStarted { try service.moveBackward() } }
    }

    /// The last thing VoiceOver said, usually for the element it's on. Right
    /// after it starts, that can be something else ("VoiceOver on") or nothing,
    /// which is a failure.
    public func currentSpeech(sourceLocation: SourceLocation = #_sourceLocation) throws -> String {
        try speech("read VoiceOver's current speech", sourceLocation: sourceLocation) { try service.currentSpeech() }
    }

    #if os(iOS)
    /// Moves into the current container and returns what VoiceOver says.
    @discardableResult
    public func moveIn(sourceLocation: SourceLocation = #_sourceLocation) throws -> String {
        try speech("move VoiceOver in", sourceLocation: sourceLocation) { try whenStarted { try service.moveIn() } }
    }

    /// Moves out of the current container and returns what VoiceOver says.
    @discardableResult
    public func moveOut(sourceLocation: SourceLocation = #_sourceLocation) throws -> String {
        try speech("move VoiceOver out", sourceLocation: sourceLocation) { try whenStarted { try service.moveOut() } }
    }
    #endif

    /// What VoiceOver says for the element it's on, then for each element as
    /// it moves forward, up to `limit` elements in all: the screen's reading
    /// order. Stops early when VoiceOver comes back to where it started or
    /// stops moving (at the last element).
    public func readingOrder(limit: Int = 50, sourceLocation: SourceLocation = #_sourceLocation) throws -> [String] {
        guard limit > 0 else {
            return []
        }
        // What VoiceOver said last isn't always about the element it's on, so
        // step off the element and back to hear it.
        let last = try? service.currentSpeech().utterance
        guard let next = try nextUtterance(sourceLocation: sourceLocation), next != last else {
            return last.map { [$0] } ?? [] // On the last element: there was nowhere to go.
        }
        var utterances = try [moveBackward(sourceLocation: sourceLocation)]
        while utterances.count < limit, let utterance = try nextUtterance(sourceLocation: sourceLocation) {
            if utterance == utterances.first || utterance == utterances.last {
                break
            }
            utterances.append(utterance)
        }
        return utterances
    }

    /// Moves forward. At the last element, VoiceOver either repeats itself or
    /// says nothing (`nil`).
    private func nextUtterance(sourceLocation: SourceLocation) throws -> String? {
        let utterance = try speech("move VoiceOver forward", sourceLocation: sourceLocation) {
            do {
                return try whenStarted { try service.moveForward() }
            } catch let error as XCUIVoiceOverService.Error where error.code == .noSpeech {
                return nil
            }
        }
        return utterance.isEmpty ? nil : utterance
    }

    /// Sends a command again while VoiceOver can't take it: `enable()` returns
    /// before VoiceOver has started. A command it didn't take had no effect.
    private func whenStarted(_ command: () throws -> XCUIVoiceOverService.Output) throws -> XCUIVoiceOverService.Output {
        let deadline = ContinuousClock.now + Self.startTimeout
        var announced = false
        while true {
            do {
                return try command()
            } catch let error as NSError {
                let wasNotSent = error.domain == "AXVoiceOverAutomationErrorDomain" && error.code == 3
                guard wasNotSent, ContinuousClock.now < deadline, !Task.isCancelled else {
                    throw error
                }
                if !announced {
                    let message = "Waiting for VoiceOver to start. The first time on a simulator, it downloads assets, which can take a few minutes."
                    Transcript.current?.record(message)
                    // Standard error isn't buffered, so this shows during the wait.
                    FileHandle.standardError.write(Data("UITesting: \(message)\n".utf8))
                    announced = true
                }
                Thread.sleep(forTimeInterval: 0.25)
            }
        }
    }

    private func check(_ action: String, sourceLocation: SourceLocation, _ body: () throws -> Void) throws {
        do {
            try body()
        } catch {
            Transcript.current?.recordFailure("couldn't \(action): \(error.localizedDescription)")
            try #require(Bool(false), Comment(rawValue: "Couldn't \(action): \(error.localizedDescription)"), sourceLocation: sourceLocation)
        }
    }

    private func speech(_ action: String, sourceLocation: SourceLocation, _ body: () throws -> XCUIVoiceOverService.Output?) throws -> String {
        var utterance: String?
        try check(action, sourceLocation: sourceLocation) { utterance = try body()?.utterance }
        Transcript.current?.record("VoiceOver: \"\(utterance ?? "")\"")
        return utterance ?? ""
    }
}

public extension Device {

    /// VoiceOver, for tests of what it says.
    @available(iOS 27.0, *)
    var voiceOver: VoiceOver {
        VoiceOver()
    }
}

extension Device {

    var voiceOverIsEnabled: Bool? {
        if #available(iOS 27.0, *) {
            return XCUIDevice.shared.voiceOverService.isEnabled
        }
        return nil
    }

    /// For teardown: no issue if it fails.
    func setVoiceOver(_ enabled: Bool) {
        if #available(iOS 27.0, *) {
            let service = XCUIDevice.shared.voiceOverService
            _ = try? enabled ? service.enable() : service.disable()
        }
    }

    func enableVoiceOverForLaunch(transcript: Transcript) throws {
        guard #available(iOS 27.0, *) else {
            throw UITestingError.voiceOverUnavailable
        }
        transcript.record("VoiceOver on")
        try XCUIDevice.shared.voiceOverService.enable()
    }
}

#else

extension Device {

    var voiceOverIsEnabled: Bool? {
        nil
    }

    func setVoiceOver(_ enabled: Bool) {}

    func enableVoiceOverForLaunch(transcript: Transcript) throws {
        throw UITestingError.voiceOverUnavailable
    }
}

#endif
#endif
