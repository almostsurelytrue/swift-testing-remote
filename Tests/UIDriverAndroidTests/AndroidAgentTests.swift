import Foundation
import Testing
import UIDriver
@testable import UIDriverAndroid

struct AndroidAgentTests {

    @Test
    func `reads compose test tags without resource ID export`() throws {
        let document = """
        <hierarchy><node class="android.view.View" package="dev.example" bounds="[0,0][500,800]">
          <node resource-id="" test-tag="event-meeting" text="Planning" class="android.widget.TextView" bounds="[0,0][500,100]"/>
          <node resource-id="dev.example:id/nativeTitle" test-tag="extra-title" text="Title" class="android.widget.EditText" bounds="[0,100][500,200]"/>
          <node resource-id="" test-tag="Arabic &amp; 🗓️" class="android.view.View" bounds="[0,200][500,300]"/>
        </node></hierarchy>
        """
        let root = try UIAutomatorHierarchy.parse(document: Data(document.utf8))
        let event = try #require(root.allElements.first { $0.identifier == "event-meeting" })
        #expect(event.label == "Planning")
        #expect(event.elementType == .staticText)
        #expect(root.allElements.contains { $0.identifier == "nativeTitle" })
        #expect(!root.allElements.contains { $0.identifier == "extra-title" })
        #expect(root.allElements.contains { $0.identifier == "Arabic & 🗓️" })
    }

    @Test
    func `parses the agents documents`() throws {
        let empty = try UIAutomatorHierarchy
            .parse(document: Data("<?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation=\"0\" />".utf8))
        #expect(empty.isUnanswered, "No active window reads as an app that didn't answer")

        let document = """
        <?xml version='1.0' encoding='UTF-8' standalone='yes' ?><hierarchy rotation="0">\
        <node index="0" text="" resource-id="" class="android.widget.FrameLayout" package="dev.example" bounds="[0,0][1080,2400]">\
        <node index="0" text="Zoë &#127881;&#10;line 2" resource-id="dev.example:id/note" class="android.widget.EditText" package="dev.example" \
        focused="true" password="false" bounds="[0,100][1080,300]" hint="Note" /></node></hierarchy>
        """
        let root = try UIAutomatorHierarchy.parse(document: Data(document.utf8))
        #expect(root.appIdentifier == "dev.example")
        let note = try #require(root.allElements.first { $0.identifier == "note" })
        #expect(note.elementType == .textField)
        #expect(note.value == "Zoë 🎉\nline 2")
        #expect(note.hasFocus)

        #expect(throws: UIDriverError.self) { try UIAutomatorHierarchy.parse(document: Data("<html/>".utf8)) }
    }

    @Test
    func `reuses the devices forward`() {
        let list = """
        emulator-5600 tcp:51234 jdwp:4321
        emulator-5602 tcp:51000 localabstract:uidriver-agent
        emulator-5600 tcp:51999 localabstract:uidriver-agent
        """
        #expect(AndroidAgent.existingForward(in: list, serial: "emulator-5600") == 51999)
        #expect(AndroidAgent.existingForward(in: list, serial: "emulator-5604") == nil)
    }

    @Test
    func `escapes commas in string array extras`() {
        #expect(AndroidDevice.stringArrayExtra(["-flag", "a,b", "c"]) == "-flag,a\\,b,c")
    }

    @Test
    func `maps keys`() {
        #expect(AndroidDevice.keyCode(for: .returnKey) == (66, 0))
        #expect(AndroidDevice.keyCode(for: .selectAll) == (29, 0x3000), "Ctrl+A")
    }

    @Test
    func `picks the newest SDK components`() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("uidriver-sdk-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        for name in ["9.0.0", "36.0.0", "35.0.1", "36.0.0-rc4", "37.0.0-rc1", "android-34", "android-36", "android-36.1", ".DS_Store"] {
            try FileManager.default.createDirectory(at: directory.appendingPathComponent(name), withIntermediateDirectories: true)
        }
        #expect(AndroidSDK.newestVersion(in: directory) { $0.first?.isNumber == true } == "36.0.0")
        #expect(AndroidSDK.newestVersion(in: directory) { $0.hasPrefix("android-") && Int($0.dropFirst(8)) != nil } == "android-36")
    }

    @Test
    func `versions the agent by source contents`() throws {
        let sources = try AndroidAgentBuild.sources
        #expect(FileManager.default.fileExists(atPath: sources.appendingPathComponent("AndroidManifest.xml").path))
        #expect(FileManager.default.fileExists(atPath: sources.appendingPathComponent("src/dev/uidriver/agent/Agent.java").path))
        let version = try AndroidAgentBuild.version(of: sources)
        #expect(version.count == 16)
        #expect(try AndroidAgentBuild.version(of: sources) == version)

        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("uidriver-agent-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: copy) }
        try FileManager.default.copyItem(at: sources, to: copy)
        #expect(try AndroidAgentBuild.version(of: copy) == version, "The version doesn't depend on where the sources are")
        try Data("// changed\n".utf8).write(to: copy.appendingPathComponent("src/dev/uidriver/agent/Extra.java"))
        #expect(try AndroidAgentBuild.version(of: copy) != version)
    }

    @Test
    func `reads agent settings`() {
        let defaults = AndroidEmulatorSettings.fromEnvironment([:])
        #expect(defaults.usesAgent)
        #expect(defaults.idleWindow == .milliseconds(150))
        let custom = AndroidEmulatorSettings.fromEnvironment(["UIDRIVER_ANDROID_AGENT": "0", "UIDRIVER_ANDROID_IDLE_WINDOW": "0.4"])
        #expect(!custom.usesAgent)
        #expect(custom.idleWindow == .milliseconds(400))
    }

    // MARK: Transport, against a fake agent

    @Test
    func `exchanges requests with the agent`() async throws {
        let server = try FakeAgent { request in
            switch request["command"] as? String {
            case "ping": ("ok", Data("v1".utf8))
            case "snapshot": ("ok", Data("<hierarchy maxDepth=\"\(request["maxDepth"] ?? "")\"/>".utf8))
            case "type": ("error", Data("Nothing editable has focus to type \"\(request["text"] ?? "")\" into".utf8))
            default: ("error", Data("Unknown command".utf8))
            }
        }
        let agent = server.client()
        #expect(try await agent.ping() == "v1")
        let document = try await agent.snapshot(maxDepth: 3, idle: .milliseconds(150), idleTimeout: .seconds(1))
        #expect(String(decoding: document, as: UTF8.self) == "<hierarchy maxDepth=\"3\"/>")
        await #expect(throws: AndroidAgent.CommandError.self) { try await agent.type("Zoë") }
        // An error reply leaves the connection usable.
        #expect(try await agent.ping() == "v1")
        #expect(server.connections == 1)
        // The first ping is the new connection's own.
        #expect(server.requests.map { $0["command"] as? String } == ["ping", "ping", "snapshot", "type", "ping"])
    }

    @Test
    func `a broken connection is A transport error and the next request reconnects`() async throws {
        let server = try FakeAgent { request in
            request["command"] as? String == "drop" ? nil : ("ok", Data("v1".utf8))
        }
        let agent = server.client()
        #expect(try await agent.ping() == "v1")
        let error = await #expect(throws: AndroidAgent.TransportError.self) { try await agent.request("drop") }
        #expect(error?.wasSent == true)
        #expect(try await agent.ping() == "v1")
        #expect(server.connections == 2)
    }

    /// The agent exits after a while without requests, so this is common.
    @Test
    func `a connection that broke while idle is replaced before sending`() async throws {
        let server = try FakeAgent { _ in ("ok", Data("v1".utf8)) }
        let agent = server.client()
        #expect(try await agent.ping() == "v1")
        server.hangUp()
        try await Task.sleep(for: .milliseconds(50))
        try await agent.tap(x: 1, y: 2, hold: .zero)
        #expect(server.connections == 2)
        #expect(server.requests.filter { $0["command"] as? String == "tap" }.count == 1)
    }

    /// adb accepts connections for an agent that isn't there, then hangs up.
    @Test
    func `a request to an agent that isnt there wasnt sent`() async throws {
        let server = try FakeAgent { _ in nil }
        let error = await #expect(throws: AndroidAgent.TransportError.self) {
            try await server.client().tap(x: 1, y: 2, hold: .zero)
        }
        #expect(error?.wasSent == false)
        #expect(server.requests.allSatisfy { $0["command"] as? String == "ping" })
    }
}

/// What the driver makes of the tools' output.
struct AndroidToolOutputTests {

    @Test
    func `activity manager errors start a line`() {
        #expect(AndroidSDK.activityManagerError(in: "Starting: Intent { cmp=dev.example/.ErrorActivity (has extras) }\nStatus: ok\nComplete") == nil)
        let missing = "Starting: Intent { cmp=dev.example/.Missing }\nError type 3\nError: Activity class {dev.example/.Missing} does not exist.\n"
        #expect(AndroidSDK.activityManagerError(in: missing)?.hasSuffix("does not exist.") == true)
        #expect(AndroidSDK.activityManagerError(in: "\njava.lang.SecurityException: Permission Denial: starting Intent") != nil)
    }

    @Test
    func `reads device states`() {
        let list = "List of devices attached\nemulator-5600\tdevice\nemulator-5602\toffline\nR5CT\tunauthorized\n\n"
        #expect(AndroidEmulatorProvider.deviceStates(in: list) == ["emulator-5600": "device", "emulator-5602": "offline", "R5CT": "unauthorized"])
    }

    @Test
    func `error dialogs stay on while debugging`() {
        #expect(AndroidEmulatorProvider.errorDialogCommands(isDebugging: false).contains("settings put global hide_error_dialogs 1"))
        #expect(AndroidEmulatorProvider.errorDialogCommands(isDebugging: true).contains("settings put global hide_error_dialogs 0"))
    }

    @Test
    func `logs start at a time the device works out`() {
        let now = Date()
        #expect(AndroidDevice.logcat("--pid=7", since: now.addingTimeInterval(-30), now: now)
            == "logcat -d -v threadtime -T \"$(($(date +%s) - 31)).000\" --pid=7")
    }

    @Test
    func `crash logs are the apps own, and of those who write about it`() {
        let log = """
        --------- beginning of crash
        12-24 10:00:00.000  1234  1256 E AndroidRuntime: FATAL EXCEPTION: main
        12-24 10:00:00.000  1234  1256 E AndroidRuntime: Process: dev.example, PID: 1234
        12-24 10:00:01.000  2222  2222 E AndroidRuntime: Process: dev.other, PID: 2222
        12-24 10:00:02.000  3333  3333 F DEBUG   : pid: 1300, tid: 1300, name: example  >>> dev.example <<<
        12-24 10:00:02.000  3333  3333 F DEBUG   : backtrace:
        """
        let lines = AndroidDevice.crashLines(in: log, package: "dev.example", pid: 1234)
        #expect(lines.count == 4)
        #expect(lines.contains { $0.hasSuffix("backtrace:") })
        #expect(!lines.contains { $0.contains("dev.other") })
        #expect(AndroidDevice.crashLines(in: log, package: "dev.absent", pid: 9).isEmpty)
    }

    @Test
    func `an app counts as ended only when the device says so`() async {
        struct NoAnswer: Error {}
        let answer = Locked<Result<Bool, NoAnswer>>(.failure(NoAnswer()))
        let state = AndroidProcessState { try answer.value.get() }
        #expect(await state.currentState() == .running, "adb not answering is no news of the app")
        answer.value = .success(false)
        #expect(await state.currentState() == .notRunning)
        answer.value = .success(true)
        #expect(await state.currentState() == .notRunning, "a process that ended stays ended")
    }

    @Test
    func `tells an apps process by its command line`() {
        #expect(AndroidDevice.isCommandLine("dev.example\0\0\0", of: "dev.example"))
        #expect(AndroidDevice.isCommandLine("dev.example:remote\0", of: "dev.example"))
        #expect(AndroidDevice.isCommandLine("<pre-initialized>\0\0", of: "dev.example"), "its name while the app starts")
        #expect(!AndroidDevice.isCommandLine("", of: "dev.example"), "no such process")
        #expect(!AndroidDevice.isCommandLine("dev.example.other\0", of: "dev.example"), "the number went to another process")
    }

    @Test
    func `picks phone images this machine can run`() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("uidriver-sdk-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        for image in [
            "android-34/google_apis/arm64-v8a", "android-36/google_apis/arm64-v8a", "android-36.1/google_apis_playstore/x86_64",
            "android-35-ext15/google_apis/arm64-v8a", "android-37/android-tv/arm64-v8a", "android-37/android-wear/arm64-v8a",
        ] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent("system-images/\(image)"), withIntermediateDirectories: true)
        }
        let images = AndroidSDK(root: root).systemImages()
        #expect(images.map { $0.split(separator: ";")[1] } == ["android-37", "android-37", "android-36.1", "android-36", "android-35-ext15", "android-34"])
        #expect(images.first { AndroidSDK.isPhoneImage($0, abi: "arm64-v8a") } == "system-images;android-36;google_apis;arm64-v8a")
        #expect(images.first { AndroidSDK.isPhoneImage($0, abi: "x86_64") } == "system-images;android-36.1;google_apis_playstore;x86_64")
    }

    @Test
    func `finds the JDK behind a link on the path`() throws {
        let root = URL(fileURLWithPath: NSTemporaryDirectory()).resolvingSymlinksInPath().appendingPathComponent("uidriver-jdk-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: root) }
        let files = FileManager.default
        try files.createDirectory(at: root.appendingPathComponent("jvm/21/bin"), withIntermediateDirectories: true)
        try files.createDirectory(at: root.appendingPathComponent("links"), withIntermediateDirectories: true)
        let javac = root.appendingPathComponent("jvm/21/bin/javac").path
        files.createFile(atPath: javac, contents: nil, attributes: [.posixPermissions: 0o755])
        try files.createSymbolicLink(atPath: root.appendingPathComponent("links/javac").path, withDestinationPath: javac)
        let homes = AndroidAgentBuild.javaHomes(onPath: "/nonexistent:\(root.path)/links:/usr/bin")
        #expect(homes.map { URL(fileURLWithPath: $0).resolvingSymlinksInPath().path } == [root.appendingPathComponent("jvm/21").resolvingSymlinksInPath().path])
    }
}

/// A local TCP server that speaks the agent's protocol: a JSON line in,
/// `<status> <length>\n<payload>` out. A `nil` reply closes the connection.
final class FakeAgent: @unchecked Sendable {

    typealias Reply = (status: String, payload: Data)?
    let port: UInt16
    private let listener: Int32
    private let open = Locked<Int32>(-1)
    private let state = Locked<(connections: Int, requests: [[String: Any]])>((0, []))

    var connections: Int {
        state.value.connections
    }

    var requests: [[String: Any]] {
        state.value.requests
    }

    init(_ respond: @escaping @Sendable ([String: Any]) -> Reply) throws {
        let listener = Sockets.makeTCP()
        var address = Sockets.loopback(port: 0)
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ready = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(listener, $0, length) == 0 && listen(listener, 4) == 0 && getsockname(listener, $0, &length) == 0
            }
        }
        guard ready else {
            throw AndroidAgent.TransportError(description: "Couldn't listen: \(String(cString: strerror(errno)))")
        }
        self.listener = listener
        port = UInt16(bigEndian: address.sin_port)
        Thread.detachNewThread { [state, open] in
            while true {
                let connection = accept(listener, nil, nil)
                guard connection >= 0 else { return }
                state.withLock { $0.connections += 1 }
                open.value = connection
                Thread.detachNewThread {
                    defer { close(connection) }
                    var line = Data()
                    var byte: UInt8 = 0
                    while read(connection, &byte, 1) == 1 {
                        guard byte == UInt8(ascii: "\n") else {
                            line.append(byte)
                            continue
                        }
                        let request = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any] ?? [:]
                        line.removeAll()
                        state.withLock { $0.requests.append(request) }
                        guard let reply = respond(request) else { return }
                        let response = Data("\(reply.status) \(reply.payload.count)\n".utf8) + reply.payload
                        _ = response.withUnsafeBytes { write(connection, $0.baseAddress!, $0.count) }
                    }
                }
            }
        }
    }

    deinit {
        close(listener)
    }

    /// Ends the latest connection from the agent's side.
    func hangUp() {
        shutdown(open.value, Int32(SHUT_RDWR))
    }

    func client() -> AndroidAgent {
        AndroidAgent(
            serial: "fake",
            deviceName: "Fake",
            sdk: AndroidSDK(root: URL(fileURLWithPath: "/nonexistent")),
            build: AndroidAgentBuild.Product(apk: URL(fileURLWithPath: "/nonexistent.apk"), version: "v1"),
            forwardedPort: port
        )
    }
}
