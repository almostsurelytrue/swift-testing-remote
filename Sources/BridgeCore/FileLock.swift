#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

/// An exclusive claim on a named resource, shared by every process that uses
/// the same lock directory.
///
/// It's a `flock` on `<directory>/<name>.lock`. Locks belong to the open file,
/// so a second claim fails even from the same process, and the kernel drops
/// the lock when the owning process exits: a crashed runner never strands a
/// resource.
public final class FileLock: Sendable {

    public let name: String
    private let descriptor: Locked<Int32?>

    public var isHeld: Bool {
        descriptor.value != nil
    }

    deinit {
        release()
    }

    private init(name: String, descriptor: Int32) {
        self.name = name
        self.descriptor = Locked(descriptor)
    }

    /// Claims `name` if nobody holds it, recording `owner` in the lock file for
    /// diagnostics. Returns `nil` if it's held elsewhere.
    public static func tryAcquire(_ name: String, in directory: URL, owner: String) throws -> FileLock? {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let path = directory.appendingPathComponent("\(name).lock").path
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o644)
        guard descriptor >= 0 else {
            throw HoldError("Couldn't open \(path): \(String(cString: strerror(errno)))")
        }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            close(descriptor)
            if error == EWOULDBLOCK {
                return nil
            }
            throw HoldError("Couldn't lock \(path): \(String(cString: strerror(error)))")
        }
        let record = "pid \(getpid()) \(ProcessInfo.processInfo.processName) \(owner)\n"
        ftruncate(descriptor, 0)
        _ = record.withCString { write(descriptor, $0, strlen($0)) }
        return FileLock(name: name, descriptor: descriptor)
    }

    /// Claims `name`, polling until whoever holds it lets go.
    public static func acquire(
        _ name: String,
        in directory: URL,
        owner: String,
        pollingEvery interval: Duration = .milliseconds(100)
    ) async throws -> FileLock {
        while true {
            if let lock = try tryAcquire(name, in: directory, owner: owner) {
                return lock
            }
            try await Task.sleep(for: interval)
        }
    }

    /// Who last held `name`, as recorded in its lock file.
    public static func lastOwner(of name: String, in directory: URL) -> String? {
        let path = directory.appendingPathComponent("\(name).lock")
        return (try? String(contentsOf: path, encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Moves the claim to a new `FileLock`, without letting go of it in between.
    /// Releasing this one then does nothing. `nil` if it isn't held any more.
    func takeOver() -> FileLock? {
        descriptor.withLock { descriptor in
            defer { descriptor = nil }
            return descriptor.map { FileLock(name: name, descriptor: $0) }
        }
    }

    /// Gives up the claim. Safe to call more than once.
    @discardableResult
    public func release() -> Bool {
        descriptor.withLock { descriptor in
            guard let fd = descriptor else {
                return false
            }
            flock(fd, LOCK_UN)
            close(fd)
            descriptor = nil
            return true
        }
    }
}
