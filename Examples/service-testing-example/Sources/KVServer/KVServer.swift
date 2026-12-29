import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif

// kv-server: the process under test. An in-memory key-value store that speaks
// a line protocol on 127.0.0.1, one thread per client. Each request is a
// line of words, and each reply is one line:
//
//   PING                    +PONG
//   SET key value [PX ms]   +OK             PX expires the key after ms
//   GET key                 $value, or _ if there's no such key
//   DEL key                 :1, or :0 if there was no such key
//   INCR key                :n, or -ERR if the value isn't an integer
//   DEBUG SLEEP ms          +OK, after ms   for timeout tests
//   DEBUG CRASH             (aborts)        for crash reporting tests
//
//   kv-server --port 7400 [--data-dir path]
//
// With --data-dir, writes are journaled there and replayed at startup, so
// data survives a restart. Logs go to stderr.
@main
enum ServerMain {

    static func main() {
        _ = started // Log times count from here.
        var port: UInt16?
        var dataDirectory: URL?
        var arguments = CommandLine.arguments.dropFirst().makeIterator()
        while let argument = arguments.next() {
            switch argument {
            case "--port": port = arguments.next().flatMap { UInt16($0) }
            case "--data-dir": dataDirectory = arguments.next().map { URL(fileURLWithPath: $0, isDirectory: true) }
            default: fail("unknown argument \(argument)")
            }
        }
        guard let port else {
            fail("usage: kv-server --port <port> [--data-dir <path>]")
        }
        run(port: port, dataDirectory: dataDirectory)
    }

    /// Not on the main actor (as `main` is): clients are served on plain
    /// threads, and the SIGTERM handler runs on a dispatch queue.
    nonisolated static func run(port: UInt16, dataDirectory: URL?) -> Never {
        signal(SIGPIPE, SIG_IGN)
        // Exit cleanly on SIGTERM, so a test's stop reads "exited with status 0".
        signal(SIGTERM, SIG_IGN)
        let termination = DispatchSource.makeSignalSource(signal: SIGTERM)
        termination.setEventHandler {
            log("stopping")
            exit(0)
        }
        termination.resume()

        let store = Store(journal: dataDirectory?.appendingPathComponent("journal.tsv"))
        let listener = openListener(on: port)
        log("listening on 127.0.0.1:\(port) (pid \(getpid()))")
        while true {
            var peer = sockaddr_in()
            var size = socklen_t(MemoryLayout<sockaddr_in>.size)
            let client = withUnsafeMutablePointer(to: &peer) {
                $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { accept(listener, $0, &size) }
            }
            guard client >= 0 else {
                continue
            }
            // Clients are named by their port, as in the test's transcript.
            let name = ":\(UInt16(bigEndian: peer.sin_port))"
            Thread.detachNewThread { serve(client, name: name, store: store) }
        }
    }

    static func openListener(on port: UInt16) -> Int32 {
        #if canImport(Glibc)
        let stream = Int32(SOCK_STREAM.rawValue)
        #else
        let stream = SOCK_STREAM
        #endif
        let listener = socket(AF_INET, stream, 0)
        var yes: Int32 = 1
        setsockopt(listener, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        address.sin_addr.s_addr = inet_addr("127.0.0.1")
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(listener, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(listener, 32) == 0 else {
            fail("can't listen on port \(port): \(String(cString: strerror(errno)))")
        }
        return listener
    }

    static func serve(_ client: Int32, name: String, store: Store) {
        defer { close(client) }
        var pending: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = read(client, &chunk, chunk.count)
            guard count > 0 else {
                return
            }
            pending += chunk[..<count]
            while let newline = pending.firstIndex(of: UInt8(ascii: "\n")) {
                let request = String(decoding: pending[..<newline], as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
                pending.removeSubrange(...newline)
                let reply = respond(to: request, store: store)
                log("\(name) \(request) → \(reply)")
                let bytes = Array((reply + "\n").utf8)
                guard bytes.withUnsafeBytes({ write(client, $0.baseAddress, $0.count) }) == bytes.count else {
                    return
                }
            }
        }
    }

    static func respond(to request: String, store: Store) -> String {
        let words = request.split(separator: " ").map(String.init)
        switch (words.first?.uppercased() ?? "", words.count) {
        case ("PING", 1):
            return "+PONG"
        case ("SET", 3):
            store.set(words[1], words[2], expires: nil)
            return "+OK"
        case ("SET", 5) where words[3].uppercased() == "PX":
            guard let milliseconds = Int(words[4]), milliseconds > 0 else {
                return "-ERR PX needs a positive number of milliseconds"
            }
            store.set(words[1], words[2], expires: Date(timeIntervalSinceNow: Double(milliseconds) / 1000))
            return "+OK"
        case ("GET", 2):
            return store.get(words[1]).map { "$\($0)" } ?? "_"
        case ("DEL", 2):
            return store.delete(words[1]) ? ":1" : ":0"
        case ("INCR", 2):
            guard let count = store.increment(words[1]) else {
                return "-ERR value is not an integer"
            }
            return ":\(count)"
        case ("DEBUG", 3) where words[1].uppercased() == "SLEEP":
            Thread.sleep(forTimeInterval: Double(words[2]).map { $0 / 1000 } ?? 0)
            return "+OK"
        case ("DEBUG", 2) where words[1].uppercased() == "CRASH":
            log("crashing, as requested")
            abort()
        default:
            return "-ERR unknown command or wrong number of words: \(request)"
        }
    }

    static func fail(_ message: String) -> Never {
        log(message)
        exit(64)
    }
}

/// The data, guarded by a lock. Each write is appended to the journal, if
/// there is one, as a tab-separated line: `S key value [expiry]` or `D key`.
final class Store: @unchecked Sendable {

    private struct Entry {

        var value: String
        var expires: Date?
    }

    private let lock = NSLock()
    private var entries: [String: Entry] = [:]
    private let journal: FileHandle?

    init(journal url: URL?) {
        guard let url else {
            journal = nil
            return
        }
        if let text = try? String(contentsOf: url, encoding: .utf8) {
            let lines = text.split(separator: "\n")
            for fields in lines.map({ $0.split(separator: "\t", omittingEmptySubsequences: false).map(String.init) }) {
                switch (fields.first, fields.count) {
                case ("S", 3): entries[fields[1]] = Entry(value: fields[2])
                case ("S", 4): entries[fields[1]] = Entry(
                        value: fields[2],
                        expires: Double(fields[3]).map(Date.init(timeIntervalSince1970:))
                    )
                case ("D", 2): entries[fields[1]] = nil
                default: log("skipping a bad journal line: \(fields)")
                }
            }
            log("replayed \(lines.count) journal entries")
        } else {
            FileManager.default.createFile(atPath: url.path, contents: nil)
        }
        journal = FileHandle(forWritingAtPath: url.path)
        _ = try? journal?.seekToEnd()
    }

    func get(_ key: String) -> String? {
        lock.withLock { live(key)?.value }
    }

    func set(_ key: String, _ value: String, expires: Date?) {
        lock.withLock { store(key, Entry(value: value, expires: expires)) }
    }

    func delete(_ key: String) -> Bool {
        lock.withLock {
            guard live(key) != nil else {
                return false
            }
            entries[key] = nil
            record(["D", key])
            return true
        }
    }

    /// The new count, or `nil` if the value isn't an integer. A missing key counts from 0.
    func increment(_ key: String) -> Int? {
        lock.withLock {
            let entry = live(key)
            guard let count = Int(entry?.value ?? "0") else {
                return nil
            }
            store(key, Entry(value: "\(count + 1)", expires: entry?.expires)) // debug-demo breakpoint
            return count + 1
        }
    }

    /// The entry for `key`, unless it's expired. Called with the lock held.
    private func live(_ key: String) -> Entry? {
        guard let entry = entries[key] else {
            return nil
        }
        if let expires = entry.expires, expires <= Date() {
            entries[key] = nil
            return nil
        }
        return entry
    }

    private func store(_ key: String, _ entry: Entry) {
        entries[key] = entry
        record(["S", key, entry.value] + (entry.expires.map { ["\($0.timeIntervalSince1970)"] } ?? []))
    }

    private func record(_ fields: [String]) {
        journal?.write(Data((fields.joined(separator: "\t") + "\n").utf8))
    }
}

let started = Date()

func log(_ message: String) {
    FileHandle.standardError.write(Data((String(format: "[%8.3f] ", Date().timeIntervalSince(started)) + message + "\n").utf8))
}
