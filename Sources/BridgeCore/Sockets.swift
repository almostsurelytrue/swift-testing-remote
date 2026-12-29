#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

/// The few socket calls a driver makes to talk to something on this machine,
/// the same on macOS and Linux.
public enum Sockets {

    #if canImport(Glibc)
    static let stream = Int32(SOCK_STREAM.rawValue)
    #else
    static let stream = SOCK_STREAM
    #endif

    /// A TCP socket that processes started meanwhile don't inherit (they would
    /// keep the connection open), and that fails writes to a peer that hung up
    /// instead of raising SIGPIPE.
    public static func makeTCP() -> Int32 {
        let descriptor = socket(AF_INET, stream, 0)
        if descriptor >= 0 {
            configure(descriptor)
        }
        return descriptor
    }

    /// `127.0.0.1:port`.
    public static func loopback(port: UInt16) -> sockaddr_in {
        var address = sockaddr_in()
        #if canImport(Darwin)
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr = in_addr(s_addr: UInt32(0x7F00_0001).bigEndian)
        return address
    }

    /// Connects to `127.0.0.1:port`, or returns `nil` with `errno` set if
    /// nothing accepts there.
    public static func connect(toPort port: UInt16) -> Int32? {
        let descriptor = makeTCP()
        guard descriptor >= 0 else {
            return nil
        }
        var address = loopback(port: port)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                systemConnect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard connected == 0 else {
            let error = errno
            close(descriptor)
            errno = error
            return nil
        }
        return descriptor
    }

    /// Connects to the Unix socket at `path`, or returns `nil` with `errno` set
    /// (`ENAMETOOLONG` if the path is longer than the system allows: about 100 bytes).
    public static func connect(toUnixPath path: String) -> Int32? {
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else {
            errno = ENAMETOOLONG
            return nil
        }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8) }
        let descriptor = socket(AF_UNIX, stream, 0)
        guard descriptor >= 0 else {
            return nil
        }
        configure(descriptor)
        let connected = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                systemConnect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard connected == 0 else {
            let error = errno
            close(descriptor)
            errno = error
            return nil
        }
        return descriptor
    }

    /// Makes reads that get nothing for `timeout` fail with `EAGAIN`. Zero waits forever.
    public static func setReadTimeout(_ descriptor: Int32, _ timeout: Duration) {
        let (seconds, attoseconds) = timeout.components
        var value = timeval()
        value.tv_sec = .init(seconds)
        value.tv_usec = .init(attoseconds / 1_000_000_000_000)
        setsockopt(descriptor, SOL_SOCKET, SO_RCVTIMEO, &value, socklen_t(MemoryLayout<timeval>.size))
    }

    /// Reads up to `count` bytes: none at the end of the stream, or `nil` with
    /// `errno` set if reading failed.
    public static func read(_ descriptor: Int32, upTo count: Int) -> [UInt8]? {
        var bytes = [UInt8](repeating: 0, count: count)
        while true {
            let received = recv(descriptor, &bytes, count, 0)
            if received >= 0 {
                bytes.removeLast(count - received)
                return bytes
            }
            guard errno == EINTR else {
                return nil
            }
        }
    }

    /// Whether the other end has closed the connection, with nothing left to
    /// read. Doesn't wait, and consumes nothing.
    public static func hasHungUp(_ descriptor: Int32) -> Bool {
        var byte: UInt8 = 0
        let count = recv(descriptor, &byte, 1, Int32(MSG_PEEK) | Int32(MSG_DONTWAIT))
        return count == 0 || (count < 0 && errno != EAGAIN && errno != EWOULDBLOCK && errno != EINTR)
    }

    /// Sends small writes at once instead of gathering them, for back-and-forth protocols.
    public static func setNoDelay(_ descriptor: Int32) {
        var yes: Int32 = 1
        setsockopt(descriptor, Int32(IPPROTO_TCP), TCP_NODELAY, &yes, socklen_t(MemoryLayout<Int32>.size))
    }

    public static func close(_ descriptor: Int32) {
        systemClose(descriptor)
    }

    /// Writes all of `bytes`, however many calls it takes. Returns whether it
    /// could. If not, `errno` says why.
    public static func sendAll(_ descriptor: Int32, _ bytes: some Collection<UInt8>) -> Bool {
        let sent = bytes.withContiguousStorageIfAvailable { sendAll(descriptor, UnsafeRawBufferPointer($0)) }
        return sent ?? Array(bytes).withUnsafeBytes { sendAll(descriptor, $0) }
    }

    private static func sendAll(_ descriptor: Int32, _ bytes: UnsafeRawBufferPointer) -> Bool {
        var sent = 0
        while sent < bytes.count {
            let count = systemSend(descriptor, bytes.baseAddress! + sent, bytes.count - sent)
            if count > 0 {
                sent += count
            } else if count == 0 || errno != EINTR {
                return false
            }
        }
        return true
    }

    static func listen(_ descriptor: Int32, backlog: Int32) -> Int32 {
        systemListen(descriptor, backlog)
    }

    static func shutdown(_ descriptor: Int32) {
        _ = systemShutdown(descriptor)
    }

    /// For sockets from `accept`, which don't all inherit the listener's settings.
    static func configure(_ descriptor: Int32) {
        _ = fcntl(descriptor, F_SETFD, FD_CLOEXEC)
        #if canImport(Darwin)
        var yes: Int32 = 1
        setsockopt(descriptor, SOL_SOCKET, SO_NOSIGPIPE, &yes, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }
}

// Outside the enum, where these names mean the C library's functions, whichever
// library that is.

private func systemConnect(_ descriptor: Int32, _ address: UnsafePointer<sockaddr>, _ length: socklen_t) -> Int32 {
    connect(descriptor, address, length)
}

private func systemClose(_ descriptor: Int32) {
    close(descriptor)
}

private func systemListen(_ descriptor: Int32, _ backlog: Int32) -> Int32 {
    listen(descriptor, backlog)
}

private func systemShutdown(_ descriptor: Int32) -> Int32 {
    shutdown(descriptor, Int32(SHUT_RDWR))
}

private func systemSend(_ descriptor: Int32, _ bytes: UnsafeRawPointer, _ count: Int) -> Int {
    #if canImport(Darwin)
    send(descriptor, bytes, count, 0)
    #else
    // Linux has no SO_NOSIGPIPE. It asks per call.
    send(descriptor, bytes, count, Int32(MSG_NOSIGNAL))
    #endif
}
