import Foundation

/// A running log of the commands a test sent to an external target and what
/// came back, with timing. Attached to failing tests, it shows what happened
/// before the failure: the last actions, how long each took, and which one
/// errored.
public final class Transcript: Sendable {

    public struct Entry: Sendable {

        public var offset: Duration
        public var action: String
        public var detail: String?
        public var duration: Duration?
        public var error: String?
        /// How many times in a row it happened, if repeats are combined (see
        /// ``Transcript/measure(_:_:combiningRepeats:_:)``). `duration` is their total.
        public var count = 1
    }

    private let clock = ContinuousClock()
    private let start: ContinuousClock.Instant
    private let entries = Locked<[Entry]>([])
    private let limit: Int

    public var allEntries: [Entry] {
        entries.value
    }

    /// One line per entry: `+1.234s  tap  incrementButton (12ms)`. Repeats read
    /// `+1.300s  snapshot ×41 (902ms)`, at the time of the first.
    public var text: String {
        entries.value
            .map { entry in
                var line = String(
                    format: "+%.3fs  ",
                    Double(entry.offset.components.seconds) + Double(entry.offset.components.attoseconds) / 1e18
                )
                line += entry.action
                if let detail = entry.detail {
                    line += "  \(detail)"
                }
                if entry.count > 1 {
                    line += " ×\(entry.count)"
                }
                if let duration = entry.duration {
                    line += " (\(Int(duration / .milliseconds(1)))ms)"
                }
                if let error = entry.error {
                    line += "  ✗ \(error)"
                }
                return line
            }
            .joined(separator: "\n")
    }

    /// Keeps the last `limit` entries.
    public init(limit: Int = 500) {
        self.start = clock.now
        self.limit = limit
    }

    public func record(_ action: String, _ detail: String? = nil) {
        append(Entry(offset: clock.now - start, action: action, detail: detail))
    }

    /// Runs `body` and records it with its duration, and its error if it throws.
    ///
    /// - Parameter combiningRepeats: Count it in the previous entry if that was
    ///   the same action with the same outcome. For what waits do over and over,
    ///   which would otherwise push everything else out of the transcript.
    public func measure<Result>(
        _ action: String,
        _ detail: String? = nil,
        combiningRepeats: Bool = false,
        _ body: () async throws -> Result
    ) async rethrows -> Result {
        let began = clock.now
        do {
            let result = try await body()
            append(Entry(offset: began - start, action: action, detail: detail, duration: clock.now - began), combiningRepeats: combiningRepeats)
            return result
        } catch {
            append(Entry(offset: began - start, action: action, detail: detail, duration: clock.now - began, error: "\(error)"), combiningRepeats: combiningRepeats)
            throw error
        }
    }

    private func append(_ entry: Entry, combiningRepeats: Bool = false) {
        entries.withLock {
            if combiningRepeats, let last = $0.last, last.action == entry.action, last.detail == entry.detail, last.error == entry.error,
               let total = last.duration, let duration = entry.duration
            {
                $0[$0.count - 1].duration = total + duration
                $0[$0.count - 1].count += 1
                return
            }
            $0.append(entry)
            if $0.count > limit {
                $0.removeFirst($0.count - limit)
            }
        }
    }
}
