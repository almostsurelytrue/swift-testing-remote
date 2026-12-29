#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// What an accessibility audit checks.
public struct AccessibilityChecks: OptionSet, Sendable, Hashable {

    public let rawValue: Int

    /// Interactive elements, and images with a test identifier outside any
    /// control, with nothing for assistive technology to announce (no label,
    /// title, or, for text inputs, placeholder). Images inside a control are
    /// announced through it. Images with no identifier are taken as decorative.
    public static let missingLabel = Self(rawValue: 1 << 0)
    /// Interactive elements smaller than ``DeviceCapabilities/minimumTouchTarget``
    /// in width or height and smaller than its square in area.
    public static let smallTouchTarget = Self(rawValue: 1 << 1)
    /// One test identifier on several elements outside lists, which makes
    /// queries by identifier ambiguous.
    public static let duplicateIdentifier = Self(rawValue: 1 << 2)
    /// Interactive elements labeled only with punctuation or symbols ("+", "…").
    public static let meaninglessLabel = Self(rawValue: 1 << 3)

    public static let all: Self = [.missingLabel, .smallTouchTarget, .duplicateIdentifier, .meaninglessLabel]

    public init(rawValue: Int) {
        self.rawValue = rawValue
    }
}

/// One problem an accessibility audit found.
public struct AccessibilityFinding: Sendable, Hashable, CustomStringConvertible {

    public enum Kind: String, Sendable, Hashable {

        case missingLabel
        case smallTouchTarget
        case duplicateIdentifier
        case meaninglessLabel
    }

    public var kind: Kind
    public var element: ElementSnapshot
    public var message: String

    public var description: String {
        "\(message): \(element.summary)"
    }
}

/// Platform-neutral checks over a snapshot. They see what every backend
/// reports (types, labels, frames), so they work on iOS and Android alike.
/// What needs rendering (contrast, clipped text, Dynamic Type) is out of reach.
public enum AccessibilityAudit {

    public static func findings(
        in root: ElementSnapshot,
        checks: AccessibilityChecks = .all,
        minimumTouchTarget: CGFloat
    ) -> [AccessibilityFinding] {
        var findings: [AccessibilityFinding] = []
        var identified: [String: [ElementSnapshot]] = [:]

        func visit(_ element: ElementSnapshot, inList: Bool, inControl: Bool) {
            let type = element.elementType
            let spoken = [element.label, element.title].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }.first { !$0.isEmpty }
            let isTextInput = [.textField, .secureTextField, .searchField, .textView].contains(type)
            // A control made of labeled parts (a segmented control's segments, a
            // stepper's buttons) is announced through them.
            let hasLabeledParts = element.children.contains { $0.elementType.isInteractive && $0.label != nil }
            if checks.contains(.missingLabel), type.isInteractive || type == .image, element.isVisible,
               spoken == nil, !hasLabeledParts, !(isTextInput && element.placeholder != nil),
               !(type == .image && (inControl || element.identifier == nil))
            {
                findings.append(AccessibilityFinding(kind: .missingLabel, element: element, message: "\(type) has no label"))
            }
            if checks.contains(.meaninglessLabel), type.isInteractive, let spoken, spoken.allSatisfy({ $0.isPunctuation || $0.isSymbol }) {
                findings.append(AccessibilityFinding(kind: .meaninglessLabel, element: element, message: "\(type) is labeled only \"\(spoken)\""))
            }
            // Long controls (a slider, a full-width field) are easy to hit even when
            // short, so a target is small only if it's under the minimum in some
            // direction *and* in area.
            let frame = element.frame
            if checks.contains(.smallTouchTarget), type.isInteractive, element.isVisible, element.isEnabled,
               frame.width + 0.5 < minimumTouchTarget || frame.height + 0.5 < minimumTouchTarget,
               frame.width * frame.height < minimumTouchTarget * minimumTouchTarget
            {
                let size = "\(Int(element.frame.width))x\(Int(element.frame.height))"
                findings.append(AccessibilityFinding(
                    kind: .smallTouchTarget,
                    element: element,
                    message: "\(type) is \(size), smaller than \(Int(minimumTouchTarget))x\(Int(minimumTouchTarget))"
                ))
            }
            if let identifier = element.identifier, !inList {
                identified[identifier, default: []].append(element)
            }
            let list = inList || type == .table || type == .collectionView || type == .cell
            // An image inside a control is announced through the control.
            let control = inControl || type.isInteractive
            element.children.forEach { visit($0, inList: list, inControl: control) }
        }
        root.children.forEach { visit($0, inList: false, inControl: root.elementType.isInteractive) }

        if checks.contains(.duplicateIdentifier) {
            for (identifier, elements) in identified.sorted(by: { $0.key < $1.key }) where elements.count > 1 {
                findings.append(AccessibilityFinding(
                    kind: .duplicateIdentifier,
                    element: elements[1],
                    message: "\(elements.count) elements share the identifier \"\(identifier)\""
                ))
            }
        }
        return findings
    }
}

public extension RunningApp {

    /// Audits the app's current screen (see ``AccessibilityAudit``) and returns
    /// what it found, minus findings `ignoring` excuses.
    func accessibilityFindings(
        _ checks: AccessibilityChecks = .all,
        ignoring: @Sendable (AccessibilityFinding) -> Bool = { _ in false }
    ) async throws -> [AccessibilityFinding] {
        let root = try await snapshot()
        guard process.owns(root) else {
            throw UIDriverError(.appNotReady, "\(holds.name) isn't in front, so its screen can't be audited")
        }
        return AccessibilityAudit.findings(in: root, checks: checks, minimumTouchTarget: device.capabilities.minimumTouchTarget)
            .filter { !ignoring($0) }
    }
}
