#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

/// Both ends of a pipe to a child process.
struct PipeEnds {

    var read: Int32
    var write: Int32

    /// Neither end is inherited by processes started meanwhile (the child gets
    /// its end through `dup2`), and neither takes a standard stream's number,
    /// which `dup2` would then overwrite.
    init() throws {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else {
            throw HoldError("Couldn't create a pipe: \(String(cString: strerror(errno)))")
        }
        for index in ends.indices {
            if ends[index] < 3 {
                let moved = fcntl(ends[index], F_DUPFD_CLOEXEC, 3)
                let error = errno
                close(ends[index])
                ends[index] = moved
                guard moved >= 0 else {
                    ends.filter { $0 >= 0 }.forEach { close($0) }
                    throw HoldError("Couldn't create a pipe: \(String(cString: strerror(error)))")
                }
            } else {
                _ = fcntl(ends[index], F_SETFD, FD_CLOEXEC)
            }
        }
        (read, write) = (ends[0], ends[1])
    }

    func closeBoth() {
        close(read)
        close(write)
    }

    /// Makes `count` pipes, or none.
    static func make(_ count: Int) throws -> [PipeEnds] {
        var pipes: [PipeEnds] = []
        do {
            for _ in 0 ..< count {
                try pipes.append(PipeEnds())
            }
        } catch {
            pipes.forEach { $0.closeBoth() }
            throw error
        }
        return pipes
    }

    static func setNonBlocking(_ descriptor: Int32) {
        _ = fcntl(descriptor, F_SETFL, fcntl(descriptor, F_GETFL) | O_NONBLOCK)
    }

    /// Makes writing to a process that exited fail instead of raising SIGPIPE.
    static func disableSigPipe(_ descriptor: Int32) {
        #if canImport(Darwin)
        _ = fcntl(descriptor, F_SETNOSIGPIPE, 1)
        #else
        // Linux has no per-pipe setting. SIGPIPE is ignored process-wide
        // (children still start with it at its default).
        signal(SIGPIPE, SIG_IGN)
        #endif
    }
}

/// Reads a descriptor to its end as data arrives, without holding a thread.
/// Owns the descriptor.
final class PipeReader: Sendable {

    /// Until it's cancelled. (In a box because dispatch sources are `Sendable`,
    /// and can be captured weakly, only on Apple platforms.)
    private let source = Locked<(any DispatchSourceRead)?>(nil)

    /// `onData` and `onEnd` run on `queue`. `onEnd` runs once, after the last
    /// `onData`, at the end of the data or after ``cancel()``.
    init(_ descriptor: Int32, queue: DispatchQueue, onData: @escaping @Sendable (ArraySlice<UInt8>) -> Void, onEnd: @escaping @Sendable () -> Void) {
        PipeEnds.setNonBlocking(descriptor)
        let source = DispatchSource.makeReadSource(fileDescriptor: descriptor, queue: queue)
        self.source.value = source
        source.setEventHandler { [box = self.source] in
            var chunk = [UInt8](repeating: 0, count: 64 * 1024)
            let count = read(descriptor, &chunk, chunk.count)
            if count > 0 {
                onData(chunk[..<count])
            } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
                box.value?.cancel()
            }
        }
        source.setCancelHandler { [box = self.source] in
            box.value = nil
            close(descriptor)
            onEnd()
        }
        source.resume()
    }

    func cancel() {
        source.value?.cancel()
    }
}

/// Writes data to a descriptor as its reader takes it, without holding a
/// thread, then closes it. Owns the descriptor.
final class PipeWriter: Sendable {

    /// Until it's cancelled. (In a box because dispatch sources are `Sendable`,
    /// and can be captured weakly, only on Apple platforms.)
    private let source = Locked<(any DispatchSourceWrite)?>(nil)

    init(_ descriptor: Int32, data: Data, queue: DispatchQueue) {
        PipeEnds.setNonBlocking(descriptor)
        PipeEnds.disableSigPipe(descriptor)
        let source = DispatchSource.makeWriteSource(fileDescriptor: descriptor, queue: queue)
        self.source.value = source
        let remaining = Locked(data[...])
        source.setEventHandler { [box = self.source] in
            let isDone = remaining.withLock { remaining -> Bool in
                guard !remaining.isEmpty else {
                    return true
                }
                let count = remaining.withUnsafeBytes { write(descriptor, $0.baseAddress, min($0.count, 64 * 1024)) }
                if count > 0 {
                    remaining = remaining.dropFirst(count)
                }
                // Any other error means the process stopped reading. It has what it wanted.
                return remaining.isEmpty || (count < 0 && errno != EAGAIN && errno != EINTR)
            }
            if isDone {
                box.value?.cancel()
            }
        }
        source.setCancelHandler { [box = self.source] in
            box.value = nil
            close(descriptor)
        }
        source.resume()
    }

    func cancel() {
        source.value?.cancel()
    }
}

/// Turns a stream of bytes into valid UTF-8 as it arrives. A character split
/// between two reads waits for its other half. Bytes that aren't UTF-8 become
/// U+FFFD, once, so offsets into the result stay put.
struct UTF8Stream {

    private(set) var bytes: [UInt8] = []
    private var pending: [UInt8] = []

    mutating func append(_ chunk: some Sequence<UInt8>) {
        pending += chunk
        let held = Self.incompleteSuffix(of: pending)
        let ready = pending.dropLast(held)
        bytes += String(decoding: ready, as: UTF8.self).utf8
        pending.removeFirst(ready.count)
    }

    /// No more is coming: whatever is incomplete stays that way.
    mutating func finish() {
        bytes += String(decoding: pending, as: UTF8.self).utf8
        pending = []
    }

    /// How many bytes at the end start a character that isn't all there yet.
    static func incompleteSuffix(of bytes: [UInt8]) -> Int {
        for (index, byte) in bytes.reversed().prefix(3).enumerated() {
            switch byte {
            case 0x80 ... 0xBF: continue
            case 0xC2 ... 0xDF: return index + 1 < 2 ? index + 1 : 0
            case 0xE0 ... 0xEF: return index + 1 < 3 ? index + 1 : 0
            case 0xF0 ... 0xF4: return index + 1 < 4 ? index + 1 : 0
            default: return 0
            }
        }
        return 0
    }
}
