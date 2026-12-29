import DemoApp
import Foundation

let usage = """
usage: uidriver <command>

  config      Which devices each platform uses, and how many at once
  devices     Each platform's pool devices and whether they're running
  sessions    Apps waiting for a debugger, with their attach commands
  shutdown    Stop pool devices nobody is leasing
  clean       Delete managed pool devices nobody is leasing

Settings come from UIDRIVER_* (shared) and UIDRIVER_IOS_* / UIDRIVER_ANDROID_*.
UIDRIVER_TARGETS=ios (or android) covers just that platform.
"""

@main
struct UIDriverCLI {

    /// What the commands do, for one platform.
    private struct Platform: Sendable {

        var target: DeviceTarget
        var devices: @Sendable () async throws -> [String]
        var cleanUp: @Sendable (CleanupPolicy) async throws -> [String]
    }

    private static let platforms = [
        Platform(
            target: .iOS,
            devices: { try await IOSSimulatorPlatform.shared.devices().map { "\($0.name)  \($0.udid)  \($0.state)" } },
            cleanUp: { try await IOSSimulatorPlatform.shared.cleanUpIdleDevices($0) }
        ),
        Platform(
            target: .android,
            devices: {
                try await AndroidEmulatorPlatform.shared.devices().map { "\($0.name)  \($0.serial)  \($0.running ? "running" : "stopped")" }
            },
            cleanUp: { try await AndroidEmulatorPlatform.shared.cleanUpIdleDevices($0) }
        ),
    ]

    static func main() async {
        switch CommandLine.arguments.dropFirst().first {
        case "config":
            await forEachPlatform { platform in
                try await print(platform.target.platform.summary())
            }
        case "devices":
            await forEachPlatform { platform in
                for device in try await platform.devices() {
                    print(platform.target.id.padding(toLength: 9, withPad: " ", startingAt: 0) + device)
                }
            }
        case "sessions":
            let sessions = DebugSessions.waiting()
            if sessions.isEmpty {
                print("No apps are waiting for a debugger.")
            }
            for session in sessions {
                let pid = session.pid.map(String.init) ?? "?"
                print("\(session.platform)  \(session.app) on \(session.device)  pid \(pid)  \(session.command.joined(separator: " "))")
            }
        case "shutdown":
            await cleanUp(.shutdown)
        case "clean":
            await cleanUp(.delete)
        case nil, "help", "--help", "-h":
            print(usage)
        case let command?:
            fail("unknown command \(command)\n\(usage)")
            exit(2)
        }
    }

    private static func cleanUp(_ policy: CleanupPolicy) async {
        await forEachPlatform { platform in
            let done = try await platform.cleanUp(policy)
            print(done.isEmpty ? "\(platform.target): nothing to do." : done.joined(separator: "\n"))
        }
    }

    /// Runs `body` for each platform `UIDRIVER_TARGETS` covers. One that isn't
    /// set up here (there's no Android SDK, say) is reported without keeping
    /// the others from their turn. The command then exits with status 1.
    private static func forEachPlatform(_ body: @Sendable (Platform) async throws -> Void) async {
        let enabled = Set(DeviceTarget.enabled(platforms.map(\.target)))
        var failed = false
        for platform in platforms where enabled.contains(platform.target) {
            do {
                try await body(platform)
            } catch {
                fail("\(platform.target): \(error)")
                failed = true
            }
        }
        if failed {
            exit(1)
        }
    }

    private static func fail(_ message: String) {
        FileHandle.standardError.write(Data("uidriver: \(message)\n".utf8))
    }
}
