import BridgeCore
import FakeDevices
import Foundation
import Testing
@testable import UIDriver

/// UIDriver's platform-neutral behavior, against the in-memory backend.
struct RunningAppTests {

    func launch(
        _ capabilities: DeviceCapabilities = .fake(),
        dropsKeys: Bool = false,
        options: LaunchOptions = LaunchOptions()
    ) async throws -> (RunningApp, FakeDevice) {
        let platform = FakePlatform(id: "fake", capabilities: capabilities, devices: 1, dropsKeys: dropsKeys)
        let device = try await platform.lease(owner: "test").device as! FakeDevice
        return try await (RunningApp.launch(.fake("fake"), on: device, options: options), device)
    }

    @Test(arguments: [false, true])
    func `taps and waits`(needsStableFrames: Bool) async throws {
        let (app, _) = try await launch(.fake(needsStableFrames: needsStableFrames))
        try await app.buttons["Increment"].tap()
        try await app.staticTexts[id: "countLabel"].wait(until: .label("Count: 1"))
        #expect(app.transcript.allEntries.contains { $0.action == "tap" })
    }

    @Test
    func `passes launch environment`() async throws {
        let (app, _) = try await launch(options: LaunchOptions(environment: ["START_COUNT": "41"]))
        #expect(try await app[id: "countLabel"].read(\.label) == "Count: 41")
    }

    @Test
    func `types and replaces text`() async throws {
        let (app, device) = try await launch()
        try await app.textFields[id: "nameField"].typeText("Ann")
        try await app[id: "greetingLabel"].wait(until: .label("Hello, Ann!"))
        try await app.textFields[id: "nameField"].replaceText("Bo")
        try await app[id: "greetingLabel"].wait(until: .label("Hello, Bo!"))
        #expect(device.onScreenTyping == 0)
    }

    @Test
    func `descendant queries preserve indexed parents and nested scopes`() async throws {
        let (app, _) = try await launch()
        var root = try await app.snapshot()
        root.children = ["First", "Second"].map { value in
            ElementSnapshot(elementType: .group, identifier: "editor", children: [
                ElementSnapshot(elementType: .group, identifier: "notes", children: [
                    ElementSnapshot(elementType: .textField, identifier: "entry", value: value),
                    ElementSnapshot(elementType: .textField, identifier: "other", value: value + " other"),
                ]),
            ])
        }
        let parent = app.descendants(matching: .group).matching(.identifier("editor")).element(boundBy: 1)
        let notes = parent.descendants(matching: .group)["notes"]
        let field = notes.descendants(matching: .textField).matching(.identifier("entry")).first
        let located = try #require(field.locate(in: root))
        #expect(located.element.value == "Second")
        #expect(located.ancestors.map(\.identifier) == [root.identifier, "editor", "notes"])
        #expect(notes.descendants(matching: .textField).element(boundBy: 1).locate(in: root)?.element.value == "Second other")

        root.children[1].children[0].children[0].value = "Updated"
        #expect(field.locate(in: root)?.element.value == "Updated")
        root.children.removeLast()
        #expect(field.locate(in: root) == nil)
    }

    @Test
    func `descendants exclude the parent and missing scopes do not escape`() async throws {
        let (app, _) = try await launch()
        #expect(try await app.textFields["nameField"].descendants(matching: .textField).count() == 0)
        #expect(try await app[id: "absent"].descendants(matching: .textField).count() == 0)
        #expect(try await !app[id: "absent"].descendants(matching: .textField).first.exists)

        let root = try await app.snapshot()
        var foreign = root
        foreign.processIdentifier = 999
        #expect(app.textFields["nameField"].descendants(matching: .textField).first.locate(in: foreign) == nil)
    }

    @Test
    func `falls back to the on screen keyboard when keys are dropped`() async throws {
        let (app, device) = try await launch(.fake(verifiesTyping: true), dropsKeys: true)
        try await app.textFields[id: "nameField"].typeText("Ann")
        try await app[id: "greetingLabel"].wait(until: .label("Hello, Ann!"))
        #expect(device.onScreenTyping == 1)
    }

    @Test(arguments: [false, true])
    func `a covered element isnt tapped`(hasNativeHitTest: Bool) async throws {
        let (app, device) = try await launch(.fake(hasNativeHitTest: hasNativeHitTest))
        device.cover(true)
        let error = await #expect(throws: UIDriverError.self) {
            try await app.buttons["Increment"].timeout(.milliseconds(100)).tap()
        }
        #expect(error?.message.contains("is covered by other(Overlay)") == true || hasNativeHitTest)
        #expect(try await app[id: "countLabel"].read(\.label) == "Count: 0")
    }

    @Test
    func `failures carry the call site and whats on screen`() async throws {
        let (app, _) = try await launch()
        // Not inside a macro: magic literals in a macro's arguments point into
        // its expansion.
        let line = #line + 2
        do {
            try await app[id: "missing"].timeout(.milliseconds(50)).tap()
            Issue.record("Expected a failure")
        } catch let error as UIDriverError {
            #expect(error.kind == .elementNotFound)
            #expect(error.callSite?.line == line)
            #expect(error.message.contains("id=\"incrementButton\""))
        }
    }

    @Test
    func `reports when another app is in front`() async throws {
        let (app, _) = try await launch()
        try await app.press(.home)
        let error = await #expect(throws: UIDriverError.self) {
            try await app[id: "countLabel"].wait(until: .exists, timeout: .milliseconds(50))
        }
        #expect(error?.message.contains("The frontmost app is Home") == true)
    }

    @Test
    func `activation preserves process and unsaved input`() async throws {
        let (app, device) = try await launch()
        try await app.buttons["Increment"].tap()
        try await app.textFields[id: "nameField"].typeText("Unsaved")
        try await app.press(.home)
        #expect(try await !app.process.owns(app.snapshot()))
        try await app.activate()
        #expect(try await app[id: "countLabel"].read(\.label) == "Count: 1")
        #expect(try await app.textFields[id: "nameField"].read(\.value) == "Unsaved")
        #expect(try await app.snapshot().processIdentifier == app.process.processIdentifier)
        #expect(device.launches == 1)
        #expect(app.transcript.allEntries.contains { $0.action == "activate" })
    }

    @Test
    func `activation rejects terminated and replaced processes`() async throws {
        let (app, device) = try await launch()
        try await app.terminate()
        let stopped = await #expect(throws: UIDriverError.self) { try await app.activate() }
        #expect(stopped?.kind == .appNotReady)
        #expect(device.launches == 1)

        let replacement = try await app.relaunch()
        #expect(replacement.process.processIdentifier != app.process.processIdentifier)
        let stale = await #expect(throws: UIDriverError.self) { try await app.activate() }
        #expect(stale?.kind == .appNotReady)
        #expect(device.launches == 2)
        try await replacement.activate()
    }

    @Test
    func `waits hold while the app is paused in A debugger`() async throws {
        let (app, device) = try await launch()
        device.pause(true)
        _ = Task {
            try await Task.sleep(for: .milliseconds(300))
            device.pause(false)
        }
        // Far shorter than the pause: it only passes because the pause doesn't count.
        try await app[id: "countLabel"].wait(until: .label("Count: 0"), timeout: .milliseconds(100))
        #expect(app.holds.heldTime >= .milliseconds(200))
    }

    @Test
    func `launch waits for A debugger`() async throws {
        let (app, _) = try await launch(options: LaunchOptions(waitForDebugger: true))
        #expect(await app.processState == .runningUnderDebugger)
        #expect(app.transcript.allEntries.contains { $0.action == "debugger attached" })
    }
}

struct ElementModelTests {

    static let tree = ElementSnapshot(
        elementType: .application,
        frame: CGRect(x: 0, y: 0, width: 400, height: 800),
        processIdentifier: 42,
        children: [
            ElementSnapshot(elementType: .group, frame: CGRect(x: 0, y: 0, width: 400, height: 400), platformRole: "Group", children: [
                ElementSnapshot(
                    elementType: .button,
                    identifier: "save",
                    label: "Save",
                    frame: CGRect(x: 10, y: 10, width: 80, height: 40)
                ),
            ]),
            ElementSnapshot(
                elementType: .other,
                identifier: "overlay",
                frame: CGRect(x: 0, y: 0, width: 50, height: 50),
                platformRole: "Overlay"
            ),
        ]
    )

    @Test
    func `hit tests prefer the deepest topmost element`() {
        #expect(Self.tree.hitTest(CGPoint(x: 60, y: 30))?.identifier == "save")
        #expect(Self.tree.hitTest(CGPoint(x: 20, y: 20))?.identifier == "overlay", "Later siblings are on top")
        #expect(Self.tree.hitTest(CGPoint(x: 200, y: 600))?.elementType == .application)
    }

    @Test
    func `empty strings become nil`() {
        let element = ElementSnapshot(elementType: .staticText, identifier: "", label: "Hi", value: "")
        #expect(element.identifier == nil)
        #expect(element.value == nil)
        #expect(element.summary == "staticText label=\"Hi\" {0,0 0x0}")
    }

    @Test
    func `apps are matched by pid or identifier`() {
        let byPid = LaunchedProcess(appIdentifier: "a", processIdentifier: 42, state: FakeState())
        let byIdentifier = LaunchedProcess(appIdentifier: "dev.example", processIdentifier: nil, state: FakeState())
        #expect(byPid.owns(Self.tree))
        #expect(byIdentifier.owns(ElementSnapshot(elementType: .application, appIdentifier: "dev.example")))
        #expect(!byIdentifier.owns(Self.tree))
    }
}

struct SettingsTests {

    @Test
    func `platform settings override shared ones`() {
        let settings = DevicePoolSettings(scope: "ANDROID", environment: [
            "UIDRIVER_POOL_SIZE": "3",
            "UIDRIVER_ANDROID_POOL_SIZE": "1",
            "UIDRIVER_CLEANUP": "shutdown",
            "UIDRIVER_ANDROID_DEVICES": "emulator-5554",
        ])
        #expect(settings.capacity == 1)
        #expect(settings.cleanup == .shutdown)
        #expect(settings.devices == ["emulator-5554"])
        #expect(settings.effectiveCapacity == 1)
    }

    @Test
    func `debugging one platform`() {
        let environment = ["UIDRIVER_ANDROID_DEBUG_APP": "1"]
        #expect(DebugSettings.waitsForDebugger(platformID: "android", environment: environment))
        #expect(!DebugSettings.waitsForDebugger(platformID: "ios", environment: environment))
        #expect(DevicePoolSettings(scope: "ANDROID", environment: environment).capacity == 1)
        #expect(DevicePoolSettings(scope: "IOS", environment: environment).capacity == 2)
    }

    @Test
    func `targets follow the environment`() {
        let ios = DeviceTarget(FakePlatform(id: "ios"))
        let android = DeviceTarget(FakePlatform(id: "android"))
        #expect(DeviceTarget.enabled([ios, android], environment: [:]) == [ios, android])
        #expect(DeviceTarget.enabled([ios, android], environment: ["UIDRIVER_TARGETS": "Android"]) == [android])
    }
}

struct DebugSessionTests {

    @Test
    func `waiting apps are published for tools`() {
        let session = DebugSessions.Session(
            platform: "fake",
            app: "dev.example",
            device: "Fake",
            pid: 99,
            command: ["fake-debugger", "99"],
            instructions: ""
        )
        let file = DebugSessions.publish(session)
        #expect(DebugSessions.waiting().contains(session))
        DebugSessions.withdraw(file)
        #expect(!DebugSessions.waiting().contains(session))
    }
}
