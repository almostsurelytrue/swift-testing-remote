import Foundation

/// A value guarded by a lock, for state shared across tasks and threads.
public final class Locked<Value>: @unchecked Sendable {

    private let lock = NSLock()
    private var storage: Value

    public var value: Value {
        get { lock.withLock { storage } }
        set { lock.withLock { storage = newValue } }
    }

    public init(_ value: Value) {
        storage = value
    }

    public func withLock<Result>(_ body: (inout Value) throws -> Result) rethrows -> Result {
        try lock.withLock { try body(&storage) }
    }
}

/// Where a call into a bridge was made, so a test integration can report a
/// failure at the test's own line. Captured with `#fileID` and friends, so
/// it needs no test framework.
public struct CallSite: Sendable, Hashable, CustomStringConvertible {

    public var fileID: String
    public var filePath: String
    public var line: Int
    public var column: Int

    public var description: String {
        "\(fileID):\(line):\(column)"
    }

    public init(fileID: String = #fileID, filePath: String = #filePath, line: Int = #line, column: Int = #column) {
        self.fileID = fileID
        self.filePath = filePath
        self.line = line
        self.column = column
    }
}

/// An error that knows which line of a test caused it. `TestingBridge`
/// records these as issues at that line, like `#require`, instead of as
/// errors thrown out of the test.
public protocol CallSiteError: Error, CustomStringConvertible {

    var callSite: CallSite? { get }
}

/// Short messages for whoever is watching a test run (stderr, so a runner's
/// event stream on stdout stays clean).
public enum Notices {

    public static func post(_ message: String, from source: String = "UIDriver") {
        FileHandle.standardError.write(Data("\(source): \(message)\n".utf8))
    }
}

/// Settings read from the environment, so they work the same under
/// `swift test`, xcodebuild, fastlane, and custom runners.
///
/// `EnvironmentSettings(prefix: "UIDRIVER", scope: "IOS").string("POOL_SIZE")`
/// looks for `UIDRIVER_IOS_POOL_SIZE`, then `UIDRIVER_POOL_SIZE`. Each name is
/// also accepted with a `TEST_RUNNER_` prefix, the form xcodebuild and
/// fastlane forward to tests.
public struct EnvironmentSettings: Sendable {

    public let prefix: String
    public let scope: String?
    /// Values that were present but unusable, for the caller to report.
    public private(set) var warnings: [String] = []
    private let environment: [String: String]

    public init(prefix: String, scope: String? = nil, environment: [String: String] = ProcessInfo.processInfo.environment) {
        self.prefix = prefix
        self.scope = scope
        self.environment = environment
    }

    /// The names checked for `key`, most specific first.
    public func names(_ key: String) -> [String] {
        let scoped = scope.map { ["\(prefix)_\($0)_\(key)"] } ?? []
        return (scoped + ["\(prefix)_\(key)"]).flatMap { [$0, "TEST_RUNNER_\($0)"] }
    }

    /// The most specific name, for messages.
    public func name(_ key: String) -> String {
        names(key)[0]
    }

    public func string(_ key: String) -> String? {
        for name in names(key) {
            if let value = environment[name]?.trimmingCharacters(in: .whitespaces), !value.isEmpty {
                return value
            }
        }
        return nil
    }

    public func flag(_ key: String) -> Bool {
        ["1", "true", "yes"].contains(string(key)?.lowercased() ?? "")
    }

    /// Comma-separated values.
    public func list(_ key: String) -> [String]? {
        string(key).map { $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    }

    public mutating func positiveInt(_ key: String) -> Int? {
        guard let text = string(key) else {
            return nil
        }
        guard let number = Int(text), number > 0 else {
            warnings.append("\(name(key))=\(text) isn't a positive whole number. Ignoring it.")
            return nil
        }
        return number
    }

    public mutating func seconds(_ key: String) -> Duration? {
        guard let text = string(key) else {
            return nil
        }
        // Up to a year, so arithmetic on it can't overflow ("inf" parses too).
        guard let seconds = Double(text), (0 ... 31_536_000).contains(seconds) else {
            warnings.append("\(name(key))=\(text) isn't a usable number of seconds. Ignoring it.")
            return nil
        }
        return .milliseconds(Int(seconds * 1000))
    }

    public mutating func choice<Choice: RawRepresentable & CaseIterable>(_ key: String, as type: Choice.Type) -> Choice?
    where Choice.RawValue == String {
        guard let text = string(key) else {
            return nil
        }
        guard let choice = Choice(rawValue: text.lowercased()) else {
            let choices = Choice.allCases.map(\.rawValue).joined(separator: ", ")
            warnings.append("\(name(key))=\(text) isn't one of \(choices). Ignoring it.")
            return nil
        }
        return choice
    }
}
