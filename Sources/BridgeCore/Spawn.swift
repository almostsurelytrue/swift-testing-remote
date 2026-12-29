#if canImport(Darwin)
import Darwin
#elseif canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import Foundation

/// `posix_spawn`'s attribute object: an opaque pointer on Darwin, a struct on Linux.
#if canImport(Darwin)
public typealias SpawnAttributes = posix_spawnattr_t?
typealias SpawnFileActions = posix_spawn_file_actions_t?
#else
public typealias SpawnAttributes = posix_spawnattr_t
typealias SpawnFileActions = posix_spawn_file_actions_t
#endif

/// Starts processes with `posix_spawn` the same way on macOS and Linux: every
/// signal at its default and none blocked, no descriptors inherited beyond
/// the ones asked for, optionally in a session of its own, and optionally
/// stopped before it runs any code (for a debugger to attach first).
enum Spawn {

    enum FileAction {

        case open(Int32, String, Int32, mode_t)
        case dup2(Int32, Int32)
    }

    static func process(
        _ executable: String,
        _ arguments: [String],
        environment: [String: String],
        workingDirectory: String? = nil,
        fileActions: [FileAction],
        newSession: Bool = false,
        startSuspended: Bool = false
    ) throws -> pid_t {
        #if canImport(Darwin)
        let (executable, arguments) = (executable, arguments)
        #else
        // Linux has no POSIX_SPAWN_START_SUSPENDED: a shell stops itself, then
        // execs the program in the same process once something continues it.
        let (executable, arguments) = startSuspended
            ? ("/bin/sh", ["-c", "kill -STOP $$ && exec \"$0\" \"$@\"", executable] + arguments)
            : (executable, arguments)
        #endif

        var attributes = emptyAttributes()
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        Command.resetSignals(&attributes)
        var flags = Int32(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK)
        #if canImport(Darwin)
        // Only the descriptors set up below are inherited, not the test
        // process's sockets or files, which the child would keep open.
        flags |= Int32(POSIX_SPAWN_CLOEXEC_DEFAULT)
        if newSession {
            flags |= Int32(POSIX_SPAWN_SETSID)
        }
        if startSuspended {
            flags |= Int32(POSIX_SPAWN_START_SUSPENDED)
        }
        #else
        if newSession {
            flags |= linuxSetSID
        }
        #endif
        posix_spawnattr_setflags(&attributes, Int16(flags))

        var actions = emptyFileActions()
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for action in fileActions {
            switch action {
            case let .open(descriptor, path, openFlags, mode):
                posix_spawn_file_actions_addopen(&actions, descriptor, path, openFlags, mode)
            case let .dup2(from, to):
                posix_spawn_file_actions_adddup2(&actions, from, to)
            }
        }
        if let workingDirectory {
            #if canImport(Darwin)
            posix_spawn_file_actions_addchdir_np(&actions, workingDirectory)
            #else
            guard let addchdir = linuxAddChdir else {
                throw HoldError("This C library can't set a spawned process's working directory (it needs glibc 2.29 or later).")
            }
            _ = workingDirectory.withCString { addchdir(&actions, $0) }
            #endif
        }
        #if !canImport(Darwin)
        // The Linux counterpart of POSIX_SPAWN_CLOEXEC_DEFAULT (glibc 2.34 and later).
        if let closeFrom = linuxAddCloseFrom {
            _ = closeFrom(&actions, 3)
        }
        #endif

        let merged = ProcessInfo.processInfo.environment.merging(environment) { $1 }
        let argv = ([executable] + arguments).map { strdup($0) } + [nil]
        let envp = merged.map { strdup("\($0.key)=\($0.value)") } + [nil]
        defer {
            argv.forEach { free($0) }
            envp.forEach { free($0) }
        }
        var pid: pid_t = 0
        let status = posix_spawn(&pid, executable, &actions, &attributes, argv, envp)
        guard status == 0 else {
            throw SpawnError(executable: executable, status: status)
        }
        return pid
    }

    #if canImport(Darwin)
    static func emptyAttributes() -> SpawnAttributes {
        nil
    }

    static func emptyFileActions() -> SpawnFileActions {
        nil
    }
    #else
    static func emptyAttributes() -> SpawnAttributes {
        posix_spawnattr_t()
    }

    static func emptyFileActions() -> SpawnFileActions {
        posix_spawn_file_actions_t()
    }

    /// POSIX_SPAWN_SETSID (glibc 2.26), which Glibc's module may not export.
    private static let linuxSetSID: Int32 = 0x80

    private typealias AddChdir = @convention(c) (UnsafeMutablePointer<posix_spawn_file_actions_t>, UnsafePointer<CChar>) -> Int32
    private typealias AddCloseFrom = @convention(c) (UnsafeMutablePointer<posix_spawn_file_actions_t>, Int32) -> Int32

    /// GNU extensions, looked up at run time so an older C library still links.
    private static let linuxAddChdir: AddChdir? = symbol("posix_spawn_file_actions_addchdir_np")
    private static let linuxAddCloseFrom: AddCloseFrom? = symbol("posix_spawn_file_actions_addclosefrom_np")

    private static func symbol<T>(_ name: String) -> T? {
        guard let handle = dlopen(nil, RTLD_NOW), let address = dlsym(handle, name) else {
            return nil
        }
        return unsafeBitCast(address, to: T.self)
    }
    #endif
}

struct SpawnError: Error, CustomStringConvertible {

    var executable: String
    var status: Int32

    var description: String {
        "Couldn't start \(executable): \(String(cString: strerror(status)))"
    }
}
