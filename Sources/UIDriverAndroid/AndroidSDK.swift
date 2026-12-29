import BridgeCore
#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif
import UIDriver

/// The Android SDK's command-line tools.
public struct AndroidSDK: Sendable {

    public let root: URL

    public var adb: String {
        root.appendingPathComponent("platform-tools/adb").path
    }

    public var emulator: String {
        root.appendingPathComponent("emulator/emulator").path
    }

    /// From `cmdline-tools/latest`, or else the newest version installed beside it.
    public var avdmanager: String {
        let base = root.appendingPathComponent("cmdline-tools")
        let latest = base.appendingPathComponent("latest/bin/avdmanager").path
        guard !FileManager.default.fileExists(atPath: latest),
              let newest = Self.newestVersion(in: base, matching: { $0.first?.isNumber == true })
        else {
            return latest
        }
        return base.appendingPathComponent("\(newest)/bin/avdmanager").path
    }

    /// `ANDROID_HOME`, `ANDROID_SDK_ROOT`, or where Android Studio installs it:
    /// `~/Library/Android/sdk` on macOS, `~/Android/Sdk` on Linux.
    public static func locate(_ environment: [String: String] = ProcessInfo.processInfo.environment) throws -> AndroidSDK {
        let candidates = [environment["ANDROID_HOME"], environment["ANDROID_SDK_ROOT"]].compactMap(\.self)
            + ["Library/Android/sdk", "Android/Sdk"].map { FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent($0).path }
        guard let root = candidates.first(where: { FileManager.default.fileExists(atPath: "\($0)/platform-tools/adb") }) else {
            throw UIDriverError(
                .deviceUnavailable,
                "No Android SDK found. Set ANDROID_HOME (checked: \(candidates.joined(separator: ", ")))."
            )
        }
        return AndroidSDK(root: URL(fileURLWithPath: root))
    }

    /// The entry of `directory` with the highest dotted version number, like
    /// `36.0.0` or `android-36`. A preview (`37.0.0-rc1`) only if there's nothing else.
    static func newestVersion(in directory: URL, matching include: (String) -> Bool) -> String? {
        let entries = ((try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []).filter(include)
        func rank(_ name: String) -> [Int] {
            let isPreview = ["rc", "alpha", "beta"].contains { name.contains($0) }
            return [isPreview ? 0 : 1] + name.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }
        }
        return entries.max { rank($0).lexicographicallyPrecedes(rank($1)) }
    }

    /// What went wrong, if `am` reported it: it prints a line starting with
    /// "Error" or an exception, and usually succeeds all the same. (Just
    /// containing "Error" isn't enough. It also prints the intent, with the
    /// activity's name and the test's arguments.)
    static func activityManagerError(in output: String) -> String? {
        let failed = output.split(whereSeparator: \.isNewline).contains { line in
            let line = line.trimmingCharacters(in: .whitespaces)
            return line.hasPrefix("Error") || line.hasPrefix("Exception occurred")
                || line.prefix { !$0.isWhitespace && $0 != ":" }.hasSuffix("Exception")
        }
        return failed ? output.trimmingCharacters(in: .whitespacesAndNewlines) : nil
    }

    /// Quotes for the device's `sh`.
    static func quote(_ argument: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_./:=,%@+"))
        guard argument.unicodeScalars.contains(where: { !safe.contains($0) }) || argument.isEmpty else {
            return argument
        }
        return "'" + argument.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    /// Installed system images, newest API first, as `avdmanager` names them:
    /// `system-images;android-36;google_apis;arm64-v8a`.
    public func systemImages() -> [String] {
        let base = root.appendingPathComponent("system-images")
        let files = FileManager.default
        // "android-36.1" → [36, 1], and "android-36-ext19" (an extension) → [36].
        func api(_ platform: String) -> [Int] {
            platform.split(separator: "-").dropFirst().first?.split(separator: ".").compactMap { Int($0) } ?? []
        }
        var images: [(api: [Int], name: String)] = []
        for platform in (try? files.contentsOfDirectory(atPath: base.path)) ?? [] {
            for tag in (try? files.contentsOfDirectory(atPath: base.appendingPathComponent(platform).path)) ?? [] {
                for abi in (try? files.contentsOfDirectory(atPath: base.appendingPathComponent("\(platform)/\(tag)").path)) ?? []
                    where !abi.hasPrefix(".")
                {
                    images.append((api(platform), "system-images;\(platform);\(tag);\(abi)"))
                }
            }
        }
        return images
            .sorted { $0.api == $1.api ? $0.name > $1.name : $1.api.lexicographicallyPrecedes($0.api) }
            .map(\.name)
    }

    /// Whether a phone emulator on this machine can run `image`: its
    /// processor is the host's, and it isn't for a TV, watch, or car.
    static func isPhoneImage(_ image: String, abi: String = hostABI) -> Bool {
        let parts = image.split(separator: ";")
        guard parts.count == 4 else {
            return false
        }
        return parts[3] == abi && ["default", "google_apis", "google_atd", "aosp"].contains { parts[2].hasPrefix($0) }
    }

    /// The processor type emulators need here to run at full speed.
    static var hostABI: String {
        #if arch(arm64)
        "arm64-v8a"
        #else
        "x86_64"
        #endif
    }

    /// The newest installed build-tools directory (aapt2, d8, zipalign, apksigner).
    public func buildTools() throws -> URL {
        let base = root.appendingPathComponent("build-tools")
        guard let newest = Self.newestVersion(in: base, matching: { $0.first?.isNumber == true }) else {
            throw UIDriverError(
                .deviceUnavailable,
                "No Android build-tools are installed in \(base.path). Install them with sdkmanager \"build-tools;36.0.0\"."
            )
        }
        return base.appendingPathComponent(newest)
    }

    /// `android.jar` of the newest installed platform (`android-<API>`).
    public func platformJar() throws -> URL {
        let base = root.appendingPathComponent("platforms")
        guard let newest = Self.newestVersion(in: base, matching: { $0.hasPrefix("android-") && Int($0.dropFirst(8)) != nil }) else {
            throw UIDriverError(
                .deviceUnavailable,
                "No Android platforms are installed in \(base.path). Install one with sdkmanager \"platforms;android-36\"."
            )
        }
        return base.appendingPathComponent("\(newest)/android.jar")
    }

    /// Runs `adb`. A call that hangs (an unresponsive device or adb server) is
    /// stopped after `timeout` instead of blocking the test forever.
    public func adb(
        _ arguments: [String],
        serial: String? = nil,
        timeout: Duration = .seconds(120),
        allowFailure: Bool = false
    ) async throws -> CommandResult {
        try await Command.run(adb, (serial.map { ["-s", $0] } ?? []) + arguments, timeout: timeout, allowFailure: allowFailure)
    }

    /// Runs `command` in the device's shell. adb joins arguments into one shell
    /// command line, so arguments are quoted here.
    public func shell(_ serial: String, _ command: [String], timeout: Duration = .seconds(120), allowFailure: Bool = false) async throws -> String {
        try await adb(["shell", command.map(Self.quote).joined(separator: " ")], serial: serial, timeout: timeout, allowFailure: allowFailure).output
    }

    func adbSynchronously(_ arguments: [String], serial: String?) {
        _ = try? Command.runSynchronously(adb, (serial.map { ["-s", $0] } ?? []) + arguments, timeout: .seconds(60))
    }
}

/// Turns a `uiautomator dump` into UIDriver's element model.
enum UIAutomatorHierarchy {

    /// Parses the XML `uiautomator dump /dev/tty` prints (ignoring the trailing
    /// "UI hierchary dumped to" line).
    static func parse(_ output: String) throws -> ElementSnapshot {
        guard let start = output.range(of: "<?xml"), let end = output.range(of: "</hierarchy>", options: .backwards) else {
            let message = output.trimmingCharacters(in: .whitespacesAndNewlines)
            throw UIDriverError(.deviceUnavailable, "uiautomator didn't return a hierarchy: \(message.isEmpty ? "no output" : message)")
        }
        return try parse(document: Data(output[start.lowerBound ..< end.upperBound].utf8))
    }

    /// Parses a hierarchy document on its own, as the agent sends it. With no
    /// active window (in a transition, say) it's an empty `<hierarchy/>`.
    static func parse(document: Data) throws -> ElementSnapshot {
        let parser = HierarchyParser()
        let xml = XMLParser(data: document)
        xml.delegate = parser
        guard xml.parse(), parser.sawHierarchy else {
            let reason = xml.parserError.map { "\($0)" } ?? "no <hierarchy> element"
            throw UIDriverError(.deviceUnavailable, "Couldn't parse the UI hierarchy: \(reason)")
        }
        let windows = parser.roots
        let frame = windows.reduce(CGRect.null) { $0.union($1.frame) }
        // A document of every window lists them bottom first. Whoever owns the
        // top one is in front.
        let front = parser.listsAllWindows ? windows.last : windows.first
        return ElementSnapshot(
            elementType: .application,
            label: front?.platformAttributes["package"],
            frame: frame.isNull ? .zero : frame,
            appIdentifier: front?.platformAttributes["package"],
            platformRole: "hierarchy",
            children: windows
        )
    }

    static func element(_ attributes: [String: String], children: [ElementSnapshot]) -> ElementSnapshot {
        var attributes = attributes
        if let minimum = attributes["range-min"], let maximum = attributes["range-max"] {
            attributes["range"] = "\(minimum),\(maximum)"
        }
        let className = attributes["class"] ?? ""
        let isTrue = { (key: String) in attributes[key] == "true" }
        let resourceID = attributes["resource-id"] ?? ""
        // "dev.example.app:id/countLabel" → "countLabel". Compose test tags
        // exported as resource IDs have no package part.
        let identifier = resourceID.isEmpty ? (attributes["test-tag"] ?? "")
            : resourceID.range(of: ":id/").map { String(resourceID[$0.upperBound...]) } ?? resourceID
        let type = elementType(className: className, attributes: attributes, hasChildren: !children.isEmpty)
        let editable = type == .textField || type == .secureTextField || type == .searchField || type == .textView
        let text = attributes["text"]
        let description = attributes["content-desc"]
        let value: String? = if editable {
            text
        } else if let current = attributes["range-current"] {
            current
        } else if isTrue("checkable") {
            isTrue("checked") ? "1" : "0"
        } else {
            nil
        }
        return ElementSnapshot(
            elementType: type,
            identifier: identifier,
            label: description?.isEmpty == false ? description : (editable ? nil : text),
            value: value,
            placeholder: attributes["hint"],
            frame: bounds(attributes["bounds"] ?? ""),
            isEnabled: attributes["enabled"] != "false",
            isSelected: isTrue("selected"),
            hasFocus: isTrue("focused"),
            platformRole: className,
            platformAttributes: attributes,
            children: children
        )
    }

    static func elementType(className: String, attributes: [String: String], hasChildren: Bool) -> ElementType {
        let name = className.split(separator: ".").last.map(String.init) ?? className
        switch name {
        case "Button", "ImageButton", "MaterialButton", "FloatingActionButton": return .button
        case "EditText", "AutoCompleteTextView", "TextInputEditText", "AppCompatEditText":
            return attributes["password"] == "true" ? .secureTextField : .textField
        case "SearchView": return .searchField
        case "TextView", "AppCompatTextView", "MaterialTextView", "CheckedTextView": return .staticText
        case "ImageView", "AppCompatImageView": return .image
        case "Switch", "SwitchCompat", "SwitchMaterial", "ToggleButton": return .switch
        case "CheckBox", "AppCompatCheckBox", "MaterialCheckBox": return .checkBox
        case "RadioButton", "AppCompatRadioButton", "MaterialRadioButton": return .radioButton
        case "RadioGroup", "MaterialButtonToggleGroup": return .segmentedControl
        case "SeekBar", "AppCompatSeekBar", "RatingBar", "Slider": return .slider
        case "ProgressBar", "ContentLoadingProgressBar", "LinearProgressIndicator", "CircularProgressIndicator": return .progressIndicator
        case "Spinner", "AppCompatSpinner", "NumberPicker", "TimePicker": return .picker
        case "DatePicker", "CalendarView": return .datePicker
        case "RecyclerView", "ListView": return .table
        case "GridView": return .collectionView
        case "ScrollView", "HorizontalScrollView", "NestedScrollView": return .scrollView
        case "TabWidget", "TabLayout": return .tabBar
        case "Toolbar", "ActionBar", "MaterialToolbar": return .toolbar
        case "WebView": return .webView
        default:
            if attributes["checkable"] == "true" {
                return .switch
            }
            return hasChildren ? .group : .other
        }
    }

    /// "[48,912][1032,1015]" → (48, 912, 984, 103).
    static func bounds(_ text: String) -> CGRect {
        let numbers = text.split(whereSeparator: { "[],".contains($0) }).compactMap { Double($0) }
        guard numbers.count == 4 else {
            return .zero
        }
        return CGRect(x: numbers[0], y: numbers[1], width: numbers[2] - numbers[0], height: numbers[3] - numbers[1])
    }
}

private final class HierarchyParser: NSObject, XMLParserDelegate {

    var roots: [ElementSnapshot] = []
    var sawHierarchy = false
    var listsAllWindows = false
    private var stack: [(attributes: [String: String], children: [ElementSnapshot])] = []

    func parser(
        _ parser: XMLParser,
        didStartElement name: String,
        namespaceURI: String?,
        qualifiedName: String?,
        attributes: [String: String]
    ) {
        if name == "node" {
            stack.append((attributes, []))
        } else if name == "hierarchy" {
            sawHierarchy = true
            listsAllWindows = attributes["windows"] == "true"
        }
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        guard name == "node", let node = stack.popLast() else {
            return
        }
        let element = UIAutomatorHierarchy.element(node.attributes, children: node.children)
        if stack.isEmpty {
            roots.append(element)
        } else {
            stack[stack.count - 1].children.append(element)
        }
    }
}
