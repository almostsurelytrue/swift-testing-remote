import BridgeCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#endif
import UIDriver

/// UIDriver's on-device agent: an instrumentation (`Agent/` in this package's
/// resources) that holds one UiAutomation connection for as long as it runs,
/// and serves snapshots and input over an abstract local socket the host
/// reaches through `adb forward`.
///
/// `uiautomator dump` connects UiAutomation afresh and waits for a full second
/// of idle on every call, about 2 s each. The agent answers a snapshot in a few
/// milliseconds once the app has been idle for a short window, and types any
/// text (key presses for ASCII, the accessibility set-text action for the rest).
///
/// It's started detached on the device (`setsid nohup am instrument -w`), so it
/// outlives the adb connection and the test process: the next run finds it
/// already serving. It exits on its own after `idleExit` without requests.
final class AndroidAgent: @unchecked Sendable {

    /// The agent reported a failure performing a command (nothing has focus, say).
    struct CommandError: Error, CustomStringConvertible {

        var description: String
    }

    /// The agent couldn't be reached, or the connection broke.
    struct TransportError: Error, CustomStringConvertible {

        var description: String
        /// Whether the agent had been sent the request, and so may have
        /// performed it.
        var wasSent = false
    }

    static let package = "dev.uidriver.agent"
    static let socketName = "uidriver-agent"
    static let instrumentation = "\(package)/.AgentInstrumentation"
    static let deviceLog = "/data/local/tmp/uidriver-agent.log"

    let serial: String
    let deviceName: String
    let sdk: AndroidSDK
    let build: AndroidAgentBuild.Product
    let idleExit: Duration
    /// The local port adb forwards to the agent's socket.
    private let forwardedPort = Locked<UInt16?>(nil)
    private let queue: DispatchQueue
    /// Only touched on `queue`.
    private var socket: Int32 = -1

    /// - Parameter forwardedPort: A port already forwarded to the agent's
    ///   socket. By default, one is forwarded on first use.
    init(
        serial: String,
        deviceName: String,
        sdk: AndroidSDK,
        build: AndroidAgentBuild.Product,
        idleExit: Duration = .seconds(600),
        forwardedPort: UInt16? = nil
    ) {
        self.serial = serial
        self.deviceName = deviceName
        self.sdk = sdk
        self.build = build
        self.idleExit = idleExit
        self.forwardedPort.value = forwardedPort
        self.queue = DispatchQueue(label: "UIDriverAndroid.agent.\(serial)")
    }

    deinit {
        if socket >= 0 {
            Sockets.close(socket)
        }
    }

    /// The local port of a forward to the agent's socket on `serial`, from
    /// `adb forward --list` (`<serial> tcp:<port> localabstract:<name>` lines).
    static func existingForward(in list: String, serial: String) -> UInt16? {
        list.split(whereSeparator: \.isNewline)
            .lazy
            .compactMap { line -> UInt16? in
                let fields = line.split(separator: " ")
                guard fields.count == 3, fields[0] == serial, fields[2] == "localabstract:\(socketName)", fields[1].hasPrefix("tcp:") else {
                    return nil
                }
                return UInt16(fields[1].dropFirst(4))
            }
            .first
    }

    private static func setTimeout(_ timeout: Duration, on descriptor: Int32) {
        Sockets.setReadTimeout(descriptor, timeout)
    }

    private static func readLine(from descriptor: Int32) throws -> String {
        var bytes: [UInt8] = []
        while bytes.count < 256 {
            let byte = try read(1, from: descriptor)[0]
            if byte == UInt8(ascii: "\n") {
                return String(decoding: bytes, as: UTF8.self)
            }
            bytes.append(byte)
        }
        throw TransportError(description: "The agent sent an overlong response header")
    }

    private static func read(_ count: Int, from descriptor: Int32) throws -> Data {
        var data = Data(capacity: count)
        while data.count < count {
            guard let chunk = Sockets.read(descriptor, upTo: min(count - data.count, 256 * 1024)) else {
                throw TransportError(description: errno == EAGAIN ? "The agent didn't answer in time" :
                    "Couldn't read from the agent: \(String(cString: strerror(errno)))")
            }
            guard !chunk.isEmpty else {
                throw TransportError(description: "The agent closed the connection")
            }
            data.append(contentsOf: chunk)
        }
        return data
    }

    private static func milliseconds(_ duration: Duration) -> Int {
        Int(duration / .milliseconds(1))
    }

    /// Makes sure the current build of the agent is serving: reuses one that's
    /// already running, and otherwise installs (if needed) and starts it.
    func ensureRunning() async throws {
        if await (try? ping()) == build.version {
            return
        }
        disconnect()
        if try await installedVersion() != build.version {
            let install = try await sdk.adb(["install", "-r", "-t", build.apk.path], serial: serial, timeout: .seconds(300), allowFailure: true)
            if install.status != 0 {
                // An agent signed with another key (another machine's cache, or a
                // cleared one) can't be replaced in place. Remove it first.
                guard (install.output + install.errorOutput).contains("INSTALL_FAILED_UPDATE_INCOMPATIBLE") else {
                    throw CommandError(description: "Couldn't install the agent: \(install.errorOutput) \(install.output)")
                }
                _ = try await sdk.adb(["uninstall", Self.package], serial: serial, allowFailure: true)
                _ = try await sdk.adb(["install", "-t", build.apk.path], serial: serial, timeout: .seconds(300))
            }
        }
        // Ends an older agent, which would otherwise keep the socket name.
        _ = try await sdk.shell(serial, ["am", "force-stop", Self.package], allowFailure: true)
        let arguments = ["-e", "socket", Self.socketName, "-e", "idleExitSeconds", "\(Int(idleExit / .seconds(1)))"]
        let start = (["setsid", "nohup", "am", "instrument", "-w"] + arguments + [Self.instrumentation]).joined(separator: " ")
        _ = try await sdk.adb(["shell", "\(start) >\(Self.deviceLog) 2>&1 </dev/null &"], serial: serial)
        var lastError: (any Error)?
        let version = try await Polling.until(.seconds(20), every: .milliseconds(200)) { () -> String? in
            do {
                return try await ping()
            } catch {
                lastError = error
                return nil
            }
        }
        guard version == build.version else {
            let log = await (try? sdk.shell(serial, ["cat", Self.deviceLog], allowFailure: true))?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let detail = version.map { "it reports version \($0), not \(build.version)" } ?? lastError.map { "\($0)" } ?? "no answer"
            throw TransportError(
                description: "The UIDriver agent didn't start on \(deviceName) (\(detail)).\(log.isEmpty ? "" : " Its output: \(log)")"
            )
        }
    }

    /// Stops the agent on the device, so `uiautomator dump` can connect again.
    func stop() async {
        _ = try? await request("stop", timeout: .seconds(2))
        disconnect()
        _ = try? await sdk.shell(serial, ["am", "force-stop", Self.package], allowFailure: true)
        if let port = forwardedPort.withLock({ port in defer { port = nil }
            return port })
        {
            _ = try? await sdk.adb(["forward", "--remove", "tcp:\(port)"], serial: serial, allowFailure: true)
        }
    }

    func ping() async throws -> String {
        try await String(decoding: request("ping", timeout: .seconds(2)), as: UTF8.self)
    }

    // MARK: Commands

    /// The active window, as the XML `uiautomator dump` writes, once the UI has
    /// gone `idle` without accessibility events (or `idleTimeout` passed).
    func snapshot(maxDepth: Int, idle: Duration, idleTimeout: Duration) async throws -> Data {
        try await request("snapshot", [
            "maxDepth": maxDepth,
            "idleMillis": Self.milliseconds(idle),
            "idleTimeoutMillis": Self.milliseconds(idleTimeout),
        ])
    }

    func tap(x: Double, y: Double, hold: Duration) async throws {
        _ = try await request("tap", ["x": x, "y": y, "holdMillis": Self.milliseconds(hold)], timeout: Self.defaultTimeout + hold)
    }

    func drag(from start: CGPoint, to end: CGPoint, duration: Duration) async throws {
        _ = try await request("drag", [
            "x1": Double(start.x),
            "y1": Double(start.y),
            "x2": Double(end.x),
            "y2": Double(end.y),
            "durationMillis": Self.milliseconds(duration),
        ], timeout: Self.defaultTimeout + duration)
    }

    func type(_ text: String) async throws {
        _ = try await request("type", ["text": text])
    }

    /// Presses an Android key code `repeat` times with `meta` (`KeyEvent.META_*`) held.
    func key(_ code: Int, meta: Int = 0, repeat count: Int = 1) async throws {
        _ = try await request("key", ["code": code, "meta": meta, "repeat": count])
    }

    func activate(x: Double, y: Double) async throws {
        _ = try await request("activate", ["x": x, "y": y])
    }

    func screenshot() async throws -> Data {
        try await request("screenshot")
    }

    /// Every window on screen, bottom first, as one hierarchy document.
    func windows(maxDepth: Int, idle: Duration, idleTimeout: Duration) async throws -> Data {
        try await request("windows", [
            "maxDepth": maxDepth,
            "idleMillis": Self.milliseconds(idle),
            "idleTimeoutMillis": Self.milliseconds(idleTimeout),
        ])
    }

    func gesture(_ gesture: TouchGesture) async throws {
        let fingers = gesture.fingers.map { path in path.map { [Double($0.x), Double($0.y)] } }
        _ = try await request(
            "gesture",
            ["fingers": fingers, "durationMillis": Self.milliseconds(gesture.duration)],
            timeout: Self.defaultTimeout + gesture.duration
        )
    }

    /// Sets a slider's value exactly. Returns `false` if it doesn't take one.
    func setProgress(x: Double, y: Double, position: Double) async throws -> Bool {
        try await String(decoding: request("setProgress", ["x": x, "y": y, "position": position]), as: UTF8.self) == "true"
    }

    func adjust(x: Double, y: Double, steps: Int) async throws {
        _ = try await request("adjust", ["x": x, "y": y, "steps": steps])
    }

    func clipboard() async throws -> String {
        try await String(decoding: request("getClipboard"), as: UTF8.self)
    }

    func setClipboard(_ text: String) async throws {
        _ = try await request("setClipboard", ["text": text])
    }

    /// `Surface.ROTATION_*`: 0 to 3, quarter turns.
    func rotation() async throws -> Int {
        try await Int(String(decoding: request("rotation"), as: UTF8.self)) ?? 0
    }

    func setRotation(_ rotation: Int) async throws {
        _ = try await request("setRotation", ["rotation": rotation])
    }

    // MARK: Transport

    /// How long the agent may take to answer, on top of a gesture's own duration.
    static let defaultTimeout = Duration.seconds(60)

    /// Sends one request and returns the response's payload.
    func request(_ command: String, _ arguments: [String: any Sendable] = [:], timeout: Duration = defaultTimeout) async throws -> Data {
        var object: [String: Any] = arguments
        object["command"] = command
        var line = try JSONSerialization.data(withJSONObject: object)
        line.append(UInt8(ascii: "\n"))
        let port = try await forwardedPortForAgent()
        let response = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<
            (ok: Bool, payload: Data),
            any Error
        >) in
            queue.async { [line] in
                continuation.resume(with: Result { try self.exchange(line, port: port, timeout: timeout) })
            }
        }
        guard response.ok else {
            throw CommandError(description: String(decoding: response.payload, as: UTF8.self))
        }
        return response.payload
    }

    /// The installed agent's version name, or `nil` if it isn't installed.
    private func installedVersion() async throws -> String? {
        let output = try await sdk.shell(serial, ["dumpsys", "package", Self.package], allowFailure: true)
        return output.split(whereSeparator: \.isNewline)
            .lazy
            .compactMap { line in
                line.range(of: "versionName=").map { String(line[$0.upperBound...]).trimmingCharacters(in: .whitespaces) }
            }
            .first
    }

    private func forwardedPortForAgent() async throws -> UInt16 {
        if let port = forwardedPort.value {
            return port
        }
        // Forwards outlive the process that made them, so reuse this device's
        // rather than adding one per run.
        let list = try await sdk.adb(["forward", "--list"], allowFailure: true).output
        if let port = Self.existingForward(in: list, serial: serial) {
            forwardedPort.value = port
            return port
        }
        let output = try await sdk.adb(["forward", "tcp:0", "localabstract:\(Self.socketName)"], serial: serial).output
        guard let port = UInt16(output.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw TransportError(description: "`adb forward … localabstract:\(Self.socketName)` didn't return a port: \(output)")
        }
        forwardedPort.value = port
        return port
    }

    private func disconnect() {
        queue.sync {
            if socket >= 0 {
                Sockets.close(socket)
                socket = -1
            }
        }
    }

    /// On `queue`. Any I/O failure closes the connection, so the next request
    /// starts a fresh one.
    private func exchange(_ line: Data, port: UInt16, timeout: Duration) throws -> (ok: Bool, payload: Data) {
        if socket >= 0, Sockets.hasHungUp(socket) {
            // The agent ended since the last request. Finding out before sending
            // this one makes it safe to send to the next agent.
            Sockets.close(socket)
            socket = -1
        }
        var wasSent = false
        do {
            if socket < 0 {
                guard let descriptor = Sockets.connect(toPort: port) else {
                    throw TransportError(description: "Couldn't connect to localhost:\(port): \(String(cString: strerror(errno)))")
                }
                Sockets.setNoDelay(descriptor)
                socket = descriptor
                // adb accepts connections whether or not an agent is there, and
                // hangs up a moment later if not. Only a reply says it is.
                Self.setTimeout(.seconds(2), on: descriptor)
                _ = try send(Self.ping)
            }
            Self.setTimeout(timeout, on: socket)
            wasSent = true
            return try send(line)
        } catch {
            if socket >= 0 {
                Sockets.close(socket)
                socket = -1
            }
            guard var error = error as? TransportError else {
                throw error
            }
            error.wasSent = wasSent
            throw error
        }
    }

    private static let ping = Data("{\"command\":\"ping\"}\n".utf8)

    /// On `queue`: one request and its response, over the open connection.
    private func send(_ line: Data) throws -> (ok: Bool, payload: Data) {
        guard Sockets.sendAll(socket, line) else {
            throw TransportError(description: "Couldn't send to the agent: \(String(cString: strerror(errno)))")
        }
        let header = try Self.readLine(from: socket).split(separator: " ")
        guard header.count == 2, let length = Int(header[1]), length >= 0, header[0] == "ok" || header[0] == "error" else {
            throw TransportError(description: "The agent sent an unexpected response: \(header.joined(separator: " "))")
        }
        return try (header[0] == "ok", Self.read(length, from: socket))
    }
}

/// Builds the agent's APK from the sources in this package's resources with
/// the Android SDK's tools and a JDK (aapt2, javac, d8, zipalign, apksigner,
/// but no Gradle and no network), once per version of the sources, into
/// `~/Library/Caches/UIDriver/android-agent/<version>/`.
enum AndroidAgentBuild {

    struct Product: Sendable {

        var apk: URL
        /// A hash of the sources, which is also the APK's version name.
        var version: String
    }

    static var sources: URL {
        get throws {
            guard let url = Bundle.module.url(forResource: "Agent", withExtension: nil) else {
                throw UIDriverError(.deviceUnavailable, "UIDriverAndroid's resources don't include the agent's sources")
            }
            return url
        }
    }

    static var cacheDirectory: URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("UIDriver/android-agent", isDirectory: true)
    }

    /// A hash of every file under `directory`, by relative path and contents
    /// (FNV-1a: it tells versions apart, and needs no crypto library). Hidden
    /// files, like Finder's, don't count.
    static func version(of directory: URL) throws -> String {
        let files = FileManager.default
            .enumerator(at: directory, includingPropertiesForKeys: [.isRegularFileKey], options: .skipsHiddenFiles)?
            .compactMap { $0 as? URL }
            .filter { (try? $0.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true }
            .map { (path: String($0.standardizedFileURL.path.dropFirst(directory.standardizedFileURL.path.count)), url: $0) }
            .sorted { $0.path < $1.path } ?? []
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        func add(_ bytes: some Sequence<UInt8>) {
            for byte in bytes {
                hash = (hash ^ UInt64(byte)) &* 0x100_0000_01B3
            }
        }
        for file in files {
            let contents = try Data(contentsOf: file.url)
            // The length keeps a path and its contents from running together.
            add("\(file.path)\n\(contents.count)\n".utf8)
            add(contents)
        }
        return String(format: "%016llx", hash)
    }

    /// The APK for the current sources, building it if this machine hasn't yet.
    /// Builds are serialized across processes.
    static func product(sdk: AndroidSDK) async throws -> Product {
        let sources = try sources
        let version = try version(of: sources)
        let directory = cacheDirectory.appendingPathComponent(version, isDirectory: true)
        let apk = directory.appendingPathComponent("uidriver-agent.apk")
        if FileManager.default.fileExists(atPath: apk.path) {
            return Product(apk: apk, version: version)
        }
        let lock = try await FileLock.acquire("build", in: cacheDirectory, owner: "agent \(version)")
        defer { lock.release() }
        if !FileManager.default.fileExists(atPath: apk.path) {
            try await build(sources: sources, version: version, into: directory, apk: apk, sdk: sdk)
        }
        return Product(apk: apk, version: version)
    }

    /// A JDK: `JAVA_HOME`, Android Studio's bundled runtime, the system
    /// default (macOS), or the `javac` on `PATH`.
    static func javaHome(_ environment: [String: String] = ProcessInfo.processInfo.environment) throws -> URL {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #if os(macOS)
        let studios = ["", home].map { "\($0)/Applications/Android Studio.app/Contents/jbr/Contents/Home" }
        #else
        let studios = ["/opt", "/usr/local", home].map { "\($0)/android-studio/jbr" } + ["/snap/android-studio/current/jbr"]
        #endif
        var candidates = [environment["JAVA_HOME"]].compactMap(\.self) + studios
        #if os(macOS)
        if let result = try? Command.runSynchronously("/usr/libexec/java_home", []), result.status == 0 {
            candidates.append(result.output.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        #endif
        candidates += javaHomes(onPath: environment["PATH"] ?? "")
        guard let home = candidates.first(where: { FileManager.default.isExecutableFile(atPath: "\($0)/bin/javac") }) else {
            throw UIDriverError(
                .deviceUnavailable,
                "No JDK found to build UIDriver's Android agent. Set JAVA_HOME (checked: \(candidates.joined(separator: ", ")))."
            )
        }
        return URL(fileURLWithPath: home, isDirectory: true)
    }

    /// The JDKs whose `javac` is on `path`, following links to where each is
    /// installed. Not `/usr/bin/javac` itself: on macOS, that's a placeholder
    /// that offers to install Java.
    static func javaHomes(onPath path: String) -> [String] {
        path.split(separator: ":").compactMap { directory in
            let javac = "\(directory)/javac"
            guard FileManager.default.isExecutableFile(atPath: javac) else {
                return nil
            }
            let bin = URL(fileURLWithPath: javac).resolvingSymlinksInPath().deletingLastPathComponent()
            return bin.path == "/usr/bin" || bin.lastPathComponent != "bin" ? nil : bin.deletingLastPathComponent().path
        }
    }

    private static func build(sources: URL, version: String, into directory: URL, apk: URL, sdk: AndroidSDK) async throws {
        let tools = try sdk.buildTools()
        let platform = try sdk.platformJar()
        let jdk = try javaHome()
        let environment = [
            "JAVA_HOME": jdk.path,
            "PATH": jdk.appendingPathComponent("bin").path + ":" + (ProcessInfo.processInfo.environment["PATH"] ?? "/usr/bin:/bin"),
        ]
        let work = directory.appendingPathComponent("work-\(getpid())", isDirectory: true)
        try? FileManager.default.removeItem(at: work)
        let classes = work.appendingPathComponent("classes", isDirectory: true)
        let dex = work.appendingPathComponent("dex", isDirectory: true)
        try FileManager.default.createDirectory(at: classes, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: dex, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }

        let unsigned = work.appendingPathComponent("unsigned.apk")
        _ = try await Command.run(tools.appendingPathComponent("aapt2").path, [
            "link",
            "-o",
            unsigned.path,
            "-I",
            platform.path,
            "--manifest",
            sources.appendingPathComponent("AndroidManifest.xml").path,
            "--version-name",
            version,
            "--version-code",
            "1",
        ])
        let javaFiles = FileManager.default
            .enumerator(at: sources.appendingPathComponent("src"), includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "java" }
            .map(\.path) ?? []
        _ = try await Command.run(
            jdk.appendingPathComponent("bin/javac").path,
            ["-nowarn", "--release", "11", "-classpath", platform.path, "-d", classes.path] + javaFiles,
            environment: environment
        )
        let classFiles = FileManager.default
            .enumerator(at: classes, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }
            .filter { $0.pathExtension == "class" }
            .map(\.path) ?? []
        _ = try await Command.run(
            tools.appendingPathComponent("d8").path,
            ["--lib", platform.path, "--min-api", "26", "--release", "--output", dex.path] + classFiles,
            environment: environment
        )
        // Adds classes.dex at the archive's root (u: update, M: no manifest).
        _ = try await Command.run(
            jdk.appendingPathComponent("bin/jar").path,
            ["ufM", unsigned.path, "-C", dex.path, "classes.dex"],
            environment: environment
        )
        let aligned = work.appendingPathComponent("aligned.apk")
        _ = try await Command.run(tools.appendingPathComponent("zipalign").path, ["-f", "4", unsigned.path, aligned.path])

        let keystore = cacheDirectory.appendingPathComponent("agent-debug.keystore")
        if !FileManager.default.fileExists(atPath: keystore.path) {
            _ = try await Command.run(jdk.appendingPathComponent("bin/keytool").path, [
                "-genkeypair",
                "-keystore",
                keystore.path,
                "-storepass",
                "android",
                "-keypass",
                "android",
                "-alias",
                "debug",
                "-keyalg",
                "RSA",
                "-keysize",
                "2048",
                "-validity",
                "10000",
                "-dname",
                "CN=UIDriver Agent",
            ], environment: environment)
        }
        let signed = work.appendingPathComponent("signed.apk")
        _ = try await Command.run(tools.appendingPathComponent("apksigner").path, [
            "sign",
            "--ks",
            keystore.path,
            "--ks-pass",
            "pass:android",
            "--out",
            signed.path,
            aligned.path,
        ], environment: environment)
        try FileManager.default.moveItem(at: signed, to: apk)
    }
}
