#if canImport(UIKit)
import Foundation
import os

/// Every action a test case performed on the app and device, with the time
/// since the test case started, attached as `transcript.txt` when it fails
/// (see `.launchesApp(transcript:)`).
///
///     +0.000s  launch com.example.DemoApp (4.12s)
///     +4.130s  tap app.buttons[.save]
///     +9.140s  ✗ tap app.buttons[.save]: it did not appear within 5 seconds.
final class Transcript: Sendable {

    private let clock = ContinuousClock()
    private let start: ContinuousClock.Instant
    private let lines = OSAllocatedUnfairLock<[String]>(initialState: [])

    init() {
        start = clock.now
    }

    /// The transcript of the current test case, if it has a `.launchesApp` trait.
    static var current: Transcript? {
        AppSession.current?.transcript
    }

    func record(_ entry: String) {
        let elapsed = (clock.now - start).timeInterval
        let line = String(format: "+%.3fs  ", elapsed) + entry
        lines.withLock { $0.append(line) }
    }

    func recordFailure(_ entry: String) {
        record("✗ " + entry)
    }

    var text: String {
        lines.withLock { $0.joined(separator: "\n") } + "\n"
    }
}

extension Duration {

    /// Like "4.12s", for transcripts and measurements.
    var shortDescription: String {
        String(format: "%.2fs", timeInterval)
    }
}
#endif
