import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import OSLog

public enum AccessibilityReaderError: Error, Equatable, LocalizedError, Sendable {
    case permissionMissing
    case noApplication
    case staleElement
    case invalidElement
    case queryFailed(Int32)

    public var errorDescription: String? {
        switch self {
        case .permissionMissing: "Accessibility permission is required to inspect or activate interface elements."
        case .noApplication: "No accessible application window was found for the selected target."
        case .staleElement: "This accessibility reference expired; request a new accessibility tree."
        case .invalidElement: "The selected accessibility element is not available."
        case .queryFailed(let code): "The accessibility query failed (\(code))."
        }
    }
}

public struct AccessibilitySnapshot: Sendable {
    public let id: String
    public let sessionID: String
    public let nodes: [AccessibilityNode]
    public let isPartial: Bool

    public init(id: String, sessionID: String, nodes: [AccessibilityNode], isPartial: Bool = false) {
        self.id = id
        self.sessionID = sessionID
        self.nodes = nodes
        self.isPartial = isPartial
    }
}

/// Ephemeral verification state; never serialized into tool output.
struct TextInputExpectation: @unchecked Sendable {
    let element: AXUIElement
    let expectedValue: String

    static func replacing(value: String, selection: CFRange, with text: String) -> String? {
        let length = (value as NSString).length
        guard selection.location >= 0, selection.length >= 0,
              selection.location <= length, selection.length <= length - selection.location else { return nil }
        let range = NSRange(location: selection.location, length: selection.length)
        let units = Array(value.utf16)
        for boundary in [selection.location, selection.location + selection.length] {
            if boundary > 0, boundary < units.count,
               (0xDC00...0xDFFF).contains(units[boundary]),
               (0xD800...0xDBFF).contains(units[boundary - 1]) { return nil }
        }
        guard Range(range, in: value) != nil else { return nil }
        return (value as NSString).replacingCharacters(in: range, with: text)
    }
}

public actor AccessibilityReader {
    private static let logger = Logger(subsystem: "com.zhangcheng.AgentCUA", category: "WindowActivation")
    private struct SendableAXElement: @unchecked Sendable {
        let value: AXUIElement
    }

    private struct TargetContext: Sendable {
        let pid: pid_t
        let bounds: CGRect
        let windowID: UInt32?
        let windowTitle: String?
        /// Application name, carried into every element so a caller that asked
        /// for one app can tell its controls apart from everything else on screen.
        let appName: String
        /// Captured once per observation, not per element.
        let isFrontmostApp: Bool
    }

    struct WindowOrderEntry: Equatable {
        let windowID: UInt32
        let ownerPID: pid_t
        let layer: Int
        let bounds: ScreenRect?
    }

    struct References {
        let target: CaptureTarget
        let generation: UInt64?
        let elements: [String: AXUIElement]

        subscript(_ id: String) -> AXUIElement? { elements[id] }

        func matches(_ session: AgentSession) -> Bool {
            target == session.target && (generation == nil || generation == session.targetGeneration)
        }
    }

    private var pendingRead: [String: String] = [:]
    var elementsBySession: [String: References] = [:]
    // Readiness times only. Never reuse a hit, role, or element across targets.
    var backgroundHitWarmup = BackgroundHitWarmup()
    var virtualFocus: [String: AXFieldFocus] = [:]
    var pendingVerification: [String: UUID] = [:]
    /// The editable element most recently clicked in this session. Typing must
    /// verify and, when the key window belongs to a sibling window, write back to
    /// this element instead of whatever the application reports as focused.
    var typingTargetBySession: [String: AXUIElement] = [:]
    /// Last time the accessibility server for a session answered a traversal.
    /// Applications that answer `cannotComplete` stay usable through
    /// synthesized events, so the pointer path consults this instead of asking
    /// an unresponsive AX server on every click.
    private var accessibilityHealthyAt: [String: ContinuousClock.Instant] = [:]
    private static let actionableRoles: Set<String> = [
        kAXButtonRole as String, kAXCheckBoxRole as String, kAXRadioButtonRole as String,
        kAXTextFieldRole as String, kAXTextAreaRole as String, kAXSecureTextFieldSubrole as String,
        kAXMenuItemRole as String, "AXLink", kAXPopUpButtonRole as String,
        kAXComboBoxRole as String, kAXSliderRole as String, kAXRowRole as String,
        kAXCellRole as String, kAXImageRole as String, "AXIncrementor", "AXDisclosureTriangle",
        kAXTabGroupRole as String, "AXToolbarButton",
    ]
    static let coordinatePressableRoles: Set<String> = [
        kAXButtonRole as String, kAXCheckBoxRole as String, kAXRadioButtonRole as String,
        kAXMenuItemRole as String, "AXLink", kAXPopUpButtonRole as String,
        kAXComboBoxRole as String, kAXSliderRole as String, kAXRowRole as String,
        kAXCellRole as String, "AXToolbarButton",
    ]

    public init() {}

    public static func isPermissionGranted() -> Bool { AXIsProcessTrusted() }

    @discardableResult
    public static func requestPermission() -> Bool {
        let options = ["AXTrustedCheckOptionPrompt": true] as CFDictionary
        return AXIsProcessTrustedWithOptions(options)
    }

    func prepareTextVerification(targetPID: pid_t?, replacement: String, sessionID: String? = nil) -> TextInputExpectation? {
        let element: AXUIElement
        if let sessionID, let target = typingTargetBySession[sessionID] {
            element = target
        } else {
            guard let pid = targetPID ?? NSWorkspace.shared.frontmostApplication?.processIdentifier else { return nil }
            let application = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(application, 0.15)
            guard let raw = Self.attribute(application, kAXFocusedUIElementAttribute as CFString),
                  CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
            element = unsafeDowncast(raw, to: AXUIElement.self)
        }
        AXUIElementSetMessagingTimeout(element, 0.15)
        let role = Self.stringAttribute(element, kAXRoleAttribute as CFString) ?? ""
        let subrole = Self.stringAttribute(element, kAXSubroleAttribute as CFString) ?? ""
        guard ["AXTextArea", "AXTextField"].contains(role),
              !Self.isProtectedField(element, role: role, subrole: subrole),
              let value = Self.stringAttribute(element, kAXValueAttribute as CFString), value.utf16.count <= 100_000,
              let rawRange = Self.attribute(element, kAXSelectedTextRangeAttribute as CFString),
              CFGetTypeID(rawRange) == AXValueGetTypeID() else { return nil }
        let selectedRange = unsafeDowncast(rawRange, to: AXValue.self)
        guard AXValueGetType(selectedRange) == .cfRange else { return nil }
        var range = CFRange()
        guard AXValueGetValue(selectedRange, .cfRange, &range),
              let expected = TextInputExpectation.replacing(value: value, selection: range, with: replacement) else { return nil }
        return TextInputExpectation(element: element, expectedValue: expected)
    }

    /// Write the expected value straight into the focused text element.
    ///
    /// Synthetic keystrokes are delivered to the application and follow its key
    /// window; when the field that owns focus lives in a different window than
    /// the key one, they are dropped with no error. This is the deterministic
    /// fallback for that case, and it is only used after keystrokes failed their
    /// own verification.
    func applyTextExpectation(_ expectation: TextInputExpectation) -> Bool {
        guard !Self.isProtectedField(expectation.element) else { return false }
        let status = AXUIElementSetAttributeValue(expectation.element, kAXValueAttribute as CFString,
                                                  expectation.expectedValue as CFString)
        guard status == .success else { return false }
        return textMatches(expectation)
    }

    func textMatches(_ expectation: TextInputExpectation) -> Bool {
        let role = Self.stringAttribute(expectation.element, kAXRoleAttribute as CFString) ?? ""
        let subrole = Self.stringAttribute(expectation.element, kAXSubroleAttribute as CFString) ?? ""
        guard ["AXTextArea", "AXTextField"].contains(role),
              !Self.isProtectedField(expectation.element, role: role, subrole: subrole) else { return false }
        return Self.stringAttribute(expectation.element, kAXValueAttribute as CFString) == expectation.expectedValue
    }

    public func read(sessionID: String, target: CaptureTarget, maxElements: Int = 160,
                     targetGeneration: UInt64? = nil) async throws -> AccessibilitySnapshot {
        guard AXIsProcessTrusted() else { throw AccessibilityReaderError.permissionMissing }
        let limit = min(max(maxElements, 1), 500)
        let snapshotID = UUID().uuidString
        // A slow previous traversal must not reinstall old references after
        // a target switch, a newer observation, or a session close.
        pendingRead[sessionID] = snapshotID
        defer { if pendingRead[sessionID] == snapshotID { pendingRead.removeValue(forKey: sessionID) } }
        let contexts = try await targetContexts(for: target)
        guard !contexts.isEmpty else { throw AccessibilityReaderError.noApplication }
        guard pendingRead[sessionID] == snapshotID else { throw AccessibilityReaderError.staleElement }
        var nodes: [AccessibilityNode] = []
        var elementRefs: [String: AXUIElement] = [:]
        var isPartial = false
        let deadline = DispatchTime.now().uptimeNanoseconds &+ 2_000_000_000
        // A display-scoped observation sees every visible application. Letting the
        // frontmost one consume the whole element budget is what made a whole-screen
        // session read like "the app I happen to have in front": the other
        // applications were simply never reported. The frontmost app keeps the
        // largest share; every other app is guaranteed a minimum so its controls
        // are present and labeled.
        let frontShare = Self.frontmostBudget(limit: limit, appCount: contexts.count)
        let otherShare = Self.otherAppBudget(limit: limit, appCount: contexts.count)
        for context in contexts {
            guard nodes.count < limit, DispatchTime.now().uptimeNanoseconds < deadline else {
                isPartial = true
                break
            }
            let remaining = limit - nodes.count
            let allowance = min(context.isFrontmostApp ? frontShare : otherShare, remaining)
            guard allowance > 0 else { continue }
            let offset = nodes.count
            let result: TraversalResult
            if context.pid == ProcessInfo.processInfo.processIdentifier {
                result = await MainActor.run {
                    Self.traverse(context, limit: allowance, snapshotID: snapshotID,
                                  offset: offset, deadline: deadline)
                }
            } else {
                result = Self.traverse(context, limit: allowance, snapshotID: snapshotID,
                                       offset: offset, deadline: deadline)
            }
            nodes.append(contentsOf: result.nodes)
            elementRefs.merge(result.elements) { _, new in new }
            isPartial = isPartial || result.isPartial
        }
        guard pendingRead[sessionID] == snapshotID else { throw AccessibilityReaderError.staleElement }
        elementsBySession[sessionID] = References(target: target, generation: targetGeneration, elements: elementRefs)
        if !nodes.isEmpty {
            accessibilityHealthyAt[sessionID] = .now
        } else {
            accessibilityHealthyAt.removeValue(forKey: sessionID)
        }
        return AccessibilitySnapshot(id: snapshotID, sessionID: sessionID, nodes: nodes, isPartial: isPartial)
    }

    /// Element budget for the frontmost application in a multi-application view.
    static func frontmostBudget(limit: Int, appCount: Int) -> Int {
        guard appCount > 1 else { return limit }
        return max(24, limit / 2)
    }

    /// Minimum element budget for every non-frontmost application.
    static func otherAppBudget(limit: Int, appCount: Int) -> Int {
        guard appCount > 1 else { return limit }
        let others = max(1, appCount - 1)
        return max(6, (limit - frontmostBudget(limit: limit, appCount: appCount)) / others)
    }

    /// Whether this session's target answered an accessibility traversal
    /// recently enough to justify spending AX round trips on the pointer path.
    public func isAccessibilityHealthy(sessionID: String) -> Bool {
        guard let at = accessibilityHealthyAt[sessionID] else { return false }
        return at.duration(to: .now) < .seconds(45)
    }

    private struct TraversalResult: @unchecked Sendable {
        var nodes: [AccessibilityNode]
        var elements: [String: AXUIElement]
        var isPartial: Bool
    }

    private static func traverse(_ context: TargetContext, limit: Int, snapshotID: String,
                                 offset: Int, deadline: UInt64) -> TraversalResult {
        var nodes: [AccessibilityNode] = []
        var elements: [String: AXUIElement] = [:]
        var visited: Set<CFHashCode> = []
        var isPartial = false
        let application = AXUIElementCreateApplication(context.pid)
        AXUIElementSetMessagingTimeout(application, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value) == .success,
              let windows = value as? [AXUIElement] else {
            return TraversalResult(nodes: nodes, elements: elements, isPartial: true)
        }
        for window in matchingWindows(windows, context: context) {
            guard nodes.count < limit, DispatchTime.now().uptimeNanoseconds < deadline else {
                isPartial = true
                break
            }
            collect(from: window, depth: 0, maxDepth: 48, limit: limit, snapshotID: snapshotID,
                    referenceOffset: offset, deadline: deadline, visibleClip: context.bounds,
                    appName: context.appName, windowTitle: context.windowTitle,
                    isFrontmost: context.isFrontmostApp, isPartial: &isPartial,
                    nodes: &nodes, elementRefs: &elements, visited: &visited)
        }
        return TraversalResult(nodes: nodes, elements: elements, isPartial: isPartial)
    }

    public func point(for elementRef: String, sessionID: String) throws -> ScreenPoint {
        guard let element = elementsBySession[sessionID]?[elementRef] else { throw AccessibilityReaderError.staleElement }
        guard let bounds = Self.bounds(of: element), bounds.width > 0, bounds.height > 0 else {
            throw AccessibilityReaderError.invalidElement
        }
        var visible = bounds
        var ancestor = element
        for _ in 0..<16 {
            guard let parent = Self.attribute(ancestor, kAXParentAttribute as CFString),
                  CFGetTypeID(parent) == AXUIElementGetTypeID() else { break }
            ancestor = unsafeDowncast(parent, to: AXUIElement.self)
            let role = Self.stringAttribute(ancestor, kAXRoleAttribute as CFString) ?? ""
            if ["AXScrollArea", "AXWindow"].contains(role), let clip = Self.bounds(of: ancestor) {
                visible = visible.intersection(clip)
            }
            if role == "AXWindow" { break }
        }
        guard !visible.isNull, !visible.isEmpty else { throw AccessibilityReaderError.invalidElement }
        return ScreenPoint(x: visible.midX, y: visible.midY)
    }

    public func press(at point: ScreenPoint, target: CaptureTarget) async throws -> Bool {
        guard case .window = target else { return false }
        guard AXIsProcessTrusted() else { throw AccessibilityReaderError.permissionMissing }
        let contexts = try await targetContexts(for: target)
        guard let context = contexts.first,
              context.bounds.insetBy(dx: -1, dy: -1).contains(CGPoint(x: point.x, y: point.y)) else { return false }
        let application = AXUIElementCreateApplication(context.pid)
        AXUIElementSetMessagingTimeout(application, 0.25)
        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(application, Float(point.x), Float(point.y), &hitElement) == .success,
              let hitElement,
              Self.owningWindowID(of: hitElement) == context.windowID,
              let role = Self.stringAttribute(hitElement, kAXRoleAttribute as CFString),
              Self.canPressCoordinateHitTest(role: role, actions: Self.actionNames(of: hitElement)),
              let bounds = Self.bounds(of: hitElement),
              bounds.insetBy(dx: -2, dy: -2).contains(CGPoint(x: point.x, y: point.y)) else { return false }
        AXUIElementSetMessagingTimeout(hitElement, 0.25)
        return try await Self.performPress(SendableAXElement(value: hitElement))
    }

    /// Read-only sibling of `press(at:)`: can this point be activated through
    /// the accessibility API at all? Background dispatch uses it to refuse a
    /// pixel event that the target is known to drop instead of pretending it
    /// was delivered.
    public func hasAccessiblePress(at point: ScreenPoint, target: CaptureTarget) async throws -> Bool? {
        guard case .window = target else { return nil }
        guard AXIsProcessTrusted() else { throw AccessibilityReaderError.permissionMissing }
        guard let contexts = try? await targetContexts(for: target), let context = contexts.first,
              context.bounds.insetBy(dx: -1, dy: -1).contains(CGPoint(x: point.x, y: point.y)) else { return false }
        let application = AXUIElementCreateApplication(context.pid)
        AXUIElementSetMessagingTimeout(application, 0.25)
        var hitElement: AXUIElement?
        guard AXUIElementCopyElementAtPosition(application, Float(point.x), Float(point.y), &hitElement) == .success,
              let hitElement,
              Self.owningWindowID(of: hitElement) == context.windowID,
              let role = Self.stringAttribute(hitElement, kAXRoleAttribute as CFString) else { return false }
        return Self.canPressCoordinateHitTest(role: role, actions: Self.actionNames(of: hitElement))
    }

    static func canPressCoordinateHitTest(role: String, actions: [String]) -> Bool {
        coordinatePressableRoles.contains(role) && actions.contains(kAXPressAction as String)
    }

    public func raiseTargetWindow(_ target: CaptureTarget, pointerRegion: ScreenRect? = nil) async throws {
        guard case .window = target else { return }
        let contexts = try await targetContexts(for: target)
        guard let context = contexts.first else { throw AccessibilityReaderError.noApplication }
        let application = AXUIElementCreateApplication(context.pid)
        AXUIElementSetMessagingTimeout(application, 0.25)
        var value: CFTypeRef?
        var windowQueryStatus = AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value)
        // A target draining previously posted input may temporarily stop servicing AX.
        // Retry only this read; replaying the preceding input would duplicate text.
        // Recovery only: the pointer path already accepted the fast activation
        // route, so a busy application gets a short grace period, not two seconds.
        let queryDeadline = ContinuousClock.now.advanced(by: .milliseconds(300))
        while windowQueryStatus == .cannotComplete, ContinuousClock.now < queryDeadline {
            try Task.checkCancellation()
            try await Task.sleep(for: .milliseconds(50))
            value = nil
            windowQueryStatus = AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &value)
        }
        guard windowQueryStatus == .success else {
            // Preserve the actual AX error: an unresponsive application is not
            // evidence that its target window disappeared.
            throw AccessibilityReaderError.queryFailed(windowQueryStatus.rawValue)
        }
        guard let windows = value as? [AXUIElement],
              let window = Self.matchingWindows(windows, context: context).first else {
            throw AccessibilityReaderError.noApplication
        }
        // Some applications reject AXRaise while they are inactive even when
        // the selected window supports it. Request activation before raising;
        // a failed raise still aborts input rather than guessing a target.
        await MainActor.run {
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != context.pid {
                _ = NSRunningApplication(processIdentifier: context.pid)?.activate(options: [])
            }
        }
        AXUIElementSetMessagingTimeout(window, 0.25)
        let result = AXUIElementPerformAction(window, kAXRaiseAction as CFString)
        if result == .success {
            // Ordering a window front does not necessarily make it the key
            // window; keystrokes follow the key window, so ask for it explicitly.
            Self.makeWindowKey(window)
            return
        }
        var focusedValue: CFTypeRef?
        let focusedStatus = AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &focusedValue)
        let isFocused = focusedValue.map { CFEqual($0, window) } ?? false
        let isFrontmost = await MainActor.run {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == context.pid
        }
        let isUnobstructed = context.windowID.map {
            Self.isTargetUnobstructed($0, ownerPID: context.pid, pointerRegion: pointerRegion)
        } ?? false
        let boundsMatch = Self.bounds(of: window).map {
            abs($0.minX - context.bounds.minX) <= 1 && abs($0.minY - context.bounds.minY) <= 1 &&
            abs($0.width - context.bounds.width) <= 1 && abs($0.height - context.bounds.height) <= 1
        } ?? false
        // Some apps report AXRaise unsupported even for their focused window.
        // Only proceed if macOS independently confirms the target application
        // is frontmost, its focused window matches the selected geometry, and
        // no earlier same-app window covers the requested pointer region.
        if focusedStatus == .success, isFocused, isFrontmost, boundsMatch {
            guard isUnobstructed else { throw InputControllerError.targetWindowObstructed }
            return
        }
        // An application's own AppKit window can reject AXRaise even though it
        // is visible. Use the exact WindowServer ID to find that local window;
        // never apply this fallback to another process or a guessed window.
        if context.pid == ProcessInfo.processInfo.processIdentifier, let windowID = context.windowID {
            let raised = await MainActor.run {
                guard let localWindow = NSApp.windows.first(where: {
                    $0.windowNumber == Int(windowID) && $0.isVisible && $0.canBecomeKey
                }) else { return false }
                _ = NSRunningApplication.current.activate(options: [])
                localWindow.makeKeyAndOrderFront(nil)
                return localWindow.isKeyWindow
            }
            if raised {
                guard Self.isTargetUnobstructed(windowID, ownerPID: context.pid, pointerRegion: pointerRegion) else {
                    throw InputControllerError.targetWindowObstructed
                }
                return
            }
        }
        let supportsRaise = Self.actionNames(of: window).contains(kAXRaiseAction as String)
        let exactWindowID = context.windowID != nil && Self.windowNumber(window) == context.windowID
        Self.logger.error("AX raise failed: code=\(result.rawValue, privacy: .public) focusedStatus=\(focusedStatus.rawValue, privacy: .public) focusedMatch=\(isFocused, privacy: .public) frontmost=\(isFrontmost, privacy: .public) boundsMatch=\(boundsMatch, privacy: .public) unobstructed=\(isUnobstructed, privacy: .public) supportsRaise=\(supportsRaise, privacy: .public) exactWindowID=\(exactWindowID, privacy: .public)")
        throw InputControllerError.targetWindowRaiseFailed(result.rawValue)
    }

    public func activateTargetWindow(_ target: CaptureTarget, pointerRegion: ScreenRect? = nil) async throws -> Bool {
        guard case .window = target else { return true }
        let contexts = try await targetContexts(for: target)
        guard let context = contexts.first else { throw AccessibilityReaderError.noApplication }
        let pid = context.pid
        let isAlreadyFrontmost = await MainActor.run {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }
        if !isAlreadyFrontmost {
            let activated = await MainActor.run {
                NSRunningApplication(processIdentifier: pid)?.activate(options: [.activateAllWindows]) ?? false
            }
            let cameForward = activated ? await Self.waitForFrontmost(pid, milliseconds: 350) : false
            if !cameForward,
               let applicationURL = await MainActor.run(body: { NSRunningApplication(processIdentifier: pid)?.bundleURL }) {
                // macOS may refuse a background application's activation request
                // (cooperative activation); opening the bundle with
                // `activates = true` goes through the path the system honours.
                do { try await Self.openApplication(applicationURL) } catch {}
                _ = await Self.waitForFrontmost(pid, milliseconds: 600)
            }
        }
        // Fast path: activation alone is enough to route synthesized events.
        // AX raise is only needed when the application did not come forward, and
        // it must not be attempted first: an application that answers AX with
        // `cannotComplete` while it is still draining previously posted input
        // used to cost a 2 s retry loop per pointer action even though the
        // application was already frontmost and clickable.
        for _ in 0..<12 {
            let frontmost = await MainActor.run {
                NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            }
            if frontmost {
                // Frontmost app is not the same as frontmost window: an app with
                // several windows keeps its own key window, and both keystrokes
                // and clicks follow whichever window is in front. Raise the
                // target explicitly and treat a failed raise as non-fatal when the
                // app already reports it focused.
                try? await raiseTargetWindow(target, pointerRegion: pointerRegion)
                if Self.focusedWindowMatches(context) { return true }
                break
            }
            try? await Task.sleep(for: .milliseconds(25))
        }
        try await raiseTargetWindow(target, pointerRegion: pointerRegion)
        return await MainActor.run {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }
    }

    /// Manual handoff only. The raise path resolves the exact WindowServer
    /// number before activating a running process. Never post a mouse event.
    func revealWindow(_ target: CaptureTarget) async throws {
        guard case .window = target, let context = try await targetContexts(for: target).first else {
            throw AccessibilityReaderError.noApplication
        }
        // First select a validated window; AXRaise alone only changes its
        // stacking order on some macOS releases. Request the running app's
        // frontmost state separately, then reselect if AppKit chose a sibling.
        try await raiseTargetWindow(target)
        if !(await Self.waitForFrontmost(context.pid, milliseconds: 60)) {
            let app = AXUIElementCreateApplication(context.pid)
            AXUIElementSetMessagingTimeout(app, 0.25)
            AXUIElementSetAttributeValue(app, kAXFrontmostAttribute as CFString, kCFBooleanTrue)
        }
        guard await Self.waitForFrontmost(context.pid, milliseconds: 450) else {
            throw AccessibilityReaderError.noApplication
        }
        if !Self.focusedWindowMatches(context, requireEvidence: true) {
            try await raiseTargetWindow(target)
        }
        for _ in 0..<8 {
            if Self.focusedWindowMatches(context, requireEvidence: true) { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        throw InputControllerError.targetWindowObstructed
    }

    /// Ask AppKit to make the window main and focused, when it accepts both.
    private static func makeWindowKey(_ window: AXUIElement) {
        for attribute in [kAXMainAttribute, kAXFocusedAttribute] {
            var settable = DarwinBoolean(false)
            guard AXUIElementIsAttributeSettable(window, attribute as CFString, &settable) == .success,
                  settable.boolValue else { continue }
            AXUIElementSetAttributeValue(window, attribute as CFString, kCFBooleanTrue)
        }
    }

    func focusMatches(_ target: CaptureTarget) async -> Bool {
        guard case .window = target else { return true }
        guard let context = try? await targetContexts(for: target).first else { return false }
        return Self.focusedWindowMatches(context, requireEvidence: true)
    }

    /// Whether the application's focused window is the target window.
    /// Answers `true` when the application does not expose window numbers, so it
    /// never blocks an activation it cannot judge.
    private static func focusedWindowMatches(_ context: TargetContext, requireEvidence: Bool = false) -> Bool {
        guard let wantedID = context.windowID else { return true }
        let application = AXUIElementCreateApplication(context.pid)
        AXUIElementSetMessagingTimeout(application, 0.25)
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXFocusedWindowAttribute as CFString, &value) == .success,
              let raw = value, CFGetTypeID(raw) == AXUIElementGetTypeID() else { return !requireEvidence }
        let focused = unsafeDowncast(raw, to: AXUIElement.self)
        guard let number = windowNumber(focused) else { return !requireEvidence }
        return number == wantedID
    }

    /// Poll until the process owns the frontmost application, or the budget runs out.
    private static func waitForFrontmost(_ pid: pid_t, milliseconds: Int) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(milliseconds))
        while ContinuousClock.now < deadline {
            let frontmost = await MainActor.run {
                NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            }
            if frontmost { return true }
            try? await Task.sleep(for: .milliseconds(25))
        }
        return await MainActor.run {
            NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        }
    }

    /// Cheap WindowServer-only check that a synthesized pointer event posted to
    /// the target process can reach `points`.
    ///
    /// This replaces the accessibility hit test on the pointer path. The hit
    /// test asked the target's AX server for the element under each point,
    /// which costs a cross-process round trip per point and answers
    /// `cannotComplete` for applications that are busy — turning a clickable
    /// window into a hard failure. The window stack answers the routing
    /// question directly and in one call.
    public func requirePointerReachable(_ target: CaptureTarget, points: [ScreenPoint]) async throws {
        guard case .window = target, !points.isEmpty else { return }
        guard let context = try await targetContexts(for: target).first else {
            throw AccessibilityReaderError.noApplication
        }
        let entries = WindowStackProbe.entries()
        let ignoring: Set<pid_t> = [ProcessInfo.processInfo.processIdentifier]
        for point in points {
            switch WindowStackProbe.reachability(at: CGPoint(x: point.x, y: point.y),
                                                 targetWindowID: context.windowID,
                                                 targetPID: context.pid,
                                                 ignoringPIDs: ignoring, entries: entries) {
            case .reachable:
                continue
            case .covered(let app, _):
                Self.logger.error("Pointer blocked by \(app, privacy: .public) at \(point.x, privacy: .public),\(point.y, privacy: .public)")
                throw InputControllerError.targetWindowObstructed
            case .coveredBySibling(let windowID):
                Self.logger.error("Pointer blocked by sibling window \(windowID, privacy: .public)")
                throw InputControllerError.targetWindowObstructed
            case .outsideTarget:
                throw InputControllerError.targetWindowObstructed
            }
        }
    }

    /// Verify the actual accessibility hit target before posting system-wide
    /// pointer events. A window's bounding rectangle alone is not sufficient:
    /// transparent system windows can cover the entire display.
    public func requirePointerHitTarget(_ target: CaptureTarget, points: [ScreenPoint]) async throws {
        guard case .window = target, !points.isEmpty else { return }
        guard let context = try await targetContexts(for: target).first else {
            throw AccessibilityReaderError.noApplication
        }
        let application = AXUIElementCreateApplication(context.pid)
        AXUIElementSetMessagingTimeout(application, 0.25)
        var rawWindows: CFTypeRef?
        guard AXUIElementCopyAttributeValue(application, kAXWindowsAttribute as CFString, &rawWindows) == .success,
              let windows = rawWindows as? [AXUIElement],
              let expectedWindow = Self.matchingWindows(windows, context: context).first else {
            throw AccessibilityReaderError.noApplication
        }
        for point in points {
            // A system-wide hit may land on our own floating preview. In-process
            // AX hit testing can run SwiftUI layout inline before we can check
            // the returned PID, so the lookup itself must be on the main actor.
            let resolved = await MainActor.run { () -> SendableAXElement? in
                let system = AXUIElementCreateSystemWide()
                AXUIElementSetMessagingTimeout(system, 0.25)
                var element: AXUIElement?
                guard AXUIElementCopyElementAtPosition(system, Float(point.x), Float(point.y), &element) == .success,
                      let element else { return nil }
                return SendableAXElement(value: element)
            }
            guard let hit = resolved?.value else { throw InputControllerError.targetWindowObstructed }
            var pid: pid_t = 0
            guard AXUIElementGetPid(hit, &pid) == .success, pid == context.pid else {
                throw InputControllerError.targetWindowObstructed
            }
            if CFEqual(hit, expectedWindow) { continue }
            var hitWindow: CFTypeRef?
            guard AXUIElementCopyAttributeValue(hit, kAXWindowAttribute as CFString, &hitWindow) == .success,
                  let hitWindow, CFEqual(hitWindow, expectedWindow) else {
                throw InputControllerError.targetWindowObstructed
            }
        }
    }

    public func press(elementRef: String, sessionID: String) async throws -> Bool {
        guard let element = elementsBySession[sessionID]?[elementRef] else { throw AccessibilityReaderError.staleElement }
        let clickedRole = Self.stringAttribute(element, kAXRoleAttribute as CFString) ?? ""
        if ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(clickedRole) {
            typingTargetBySession[sessionID] = element
        } else {
            typingTargetBySession.removeValue(forKey: sessionID)
        }
        let pressed = Self.actionNames(of: element).contains(kAXPressAction as String)
            ? try await Self.performPress(SendableAXElement(value: element)) : false
        // Pressing a text field does not necessarily give it keyboard focus. When
        // the target is not the active application, asking AX to focus the field
        // is the only way typing can land without activating the whole window.
        Self.focusIfEditable(element)
        return pressed
    }

    /// Give an editable element keyboard focus without activating its window.
    /// Harmless for other roles; the attribute is simply rejected.
    private static func focusIfEditable(_ element: AXUIElement) {
        let role = stringAttribute(element, kAXRoleAttribute as CFString) ?? ""
        guard ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"].contains(role) else { return }
        var settable = DarwinBoolean(false)
        guard AXUIElementIsAttributeSettable(element, kAXFocusedAttribute as CFString, &settable) == .success,
              settable.boolValue else { return }
        AXUIElementSetAttributeValue(element, kAXFocusedAttribute as CFString, kCFBooleanTrue)
    }

    private static func performPress(_ target: SendableAXElement) async throws -> Bool {
        let result: AXError
        var pid: pid_t = 0
        if AXUIElementGetPid(target.value, &pid) == .success,
           pid == ProcessInfo.processInfo.processIdentifier {
            // SwiftUI may execute in-process accessibility actions inline.
            // Its button handlers require the main actor.
            result = await MainActor.run {
                AXUIElementPerformAction(target.value, kAXPressAction as CFString)
            }
        } else {
            result = AXUIElementPerformAction(target.value, kAXPressAction as CFString)
        }
        guard result == .success else { throw BackgroundAXError.unconfirmedPress(result.rawValue) }
        return true
    }


    // MARK: - Postcondition readings (E2)

    /// Evaluate a caller-supplied postcondition against the current AX state.
    /// Returns nil when the reference expired, so the tool layer can report
    /// `unknown` instead of inventing a verdict.
    public func matchesExpectation(elementRef: String?, fieldValue: String?, selected: Bool?,
                                   sessionID: String) -> Bool? {
        guard let elementRef else { return nil }
        guard let element = elementsBySession[sessionID]?[elementRef] else { return nil }
        if let fieldValue {
            guard !Self.isProtectedField(element),
                  let value = Self.stringAttribute(element, kAXValueAttribute as CFString) else { return nil }
            if value != fieldValue { return false }
        }
        if let selected {
            guard let raw = Self.attribute(element, kAXSelectedAttribute as CFString) as? Bool else { return nil }
            if raw != selected { return false }
        }
        return true
    }

    /// True when the target window currently owns a sheet or dialog whose title
    /// matches. Used for save/open panels, which have no stable element ref.
    public func sheetVisible(title: String, target: CaptureTarget) async -> Bool {
        guard let contexts = try? await targetContexts(for: target), !contexts.isEmpty else { return false }
        let wanted = title.lowercased()
        for context in contexts {
            let app = AXUIElementCreateApplication(context.pid)
            AXUIElementSetMessagingTimeout(app, 0.25)
            guard let windows = Self.attribute(app, kAXWindowsAttribute as CFString) as? [AXUIElement] else { continue }
            for window in windows where Self.windowNumber(window) == context.windowID {
                guard let children = Self.attribute(window, kAXChildrenAttribute as CFString) as? [AXUIElement] else { continue }
                for child in children {
                    let role = Self.stringAttribute(child, kAXRoleAttribute as CFString) ?? ""
                    guard ["AXSheet", "AXDialog"].contains(role) else { continue }
                    let titleValue = Self.stringAttribute(child, kAXTitleAttribute as CFString)
                        ?? Self.stringAttribute(child, kAXDescriptionAttribute as CFString) ?? ""
                    if wanted.isEmpty || titleValue.lowercased().contains(wanted) { return true }
                }
            }
        }
        return false
    }

    public func closeSession(_ sessionID: String) {
        pendingRead.removeValue(forKey: sessionID)
        elementsBySession.removeValue(forKey: sessionID)
        clearVirtualFocus(sessionID: sessionID)
        accessibilityHealthyAt.removeValue(forKey: sessionID)
    }

    private func targetContexts(for target: CaptureTarget) async throws -> [TargetContext] {
        let windows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let frontmostPID = await MainActor.run { NSWorkspace.shared.frontmostApplication?.processIdentifier }
        switch target {
        case .browserTab: throw BrowserError.wrongSession
        case .window(let wantedID):
            guard let info = windows.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == wantedID }),
                  let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid > 0,
                  let bounds = Self.windowBounds(info) else { return [] }
            let title = info[kCGWindowName as String] as? String
            let appName = Self.appName(of: info, pid: pid)
            return [TargetContext(pid: pid, bounds: bounds, windowID: wantedID, windowTitle: title,
                                  appName: appName, isFrontmostApp: pid == frontmostPID)]
        case .display(let displayID):
            guard let display = try await TargetCatalog.displays().first(where: { $0.id == displayID }) else { return [] }
            let bounds = CGRect(x: display.bounds.x, y: display.bounds.y,
                                width: display.bounds.width, height: display.bounds.height)
            var seen = Set<pid_t>()
            var contexts: [TargetContext] = []
            for info in windows {
                guard let pid = (info[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid > 0,
                      let rect = Self.windowBounds(info), rect.intersects(bounds), seen.insert(pid).inserted else { continue }
                contexts.append(TargetContext(pid: pid, bounds: bounds, windowID: nil, windowTitle: nil,
                                              appName: Self.appName(of: info, pid: pid),
                                              isFrontmostApp: pid == frontmostPID))
            }
            return contexts
        }
    }

    /// Owner name from the window record, falling back to the running application
    /// so elements are never emitted with an empty app label.
    private static func appName(of info: [String: Any], pid: pid_t) -> String {
        if let raw = info[kCGWindowOwnerName as String] as? String {
            let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { return trimmed }
        }
        return NSRunningApplication(processIdentifier: pid)?.localizedName ?? "PID \(pid)"
    }

    private static func matchingWindows(_ windows: [AXUIElement], context: TargetContext) -> [AXUIElement] {
        if let wantedID = context.windowID {
            // Same-process windows can have identical titles AND identical
            // bounds. A geometry or title fallback may silently pick a sibling.
            guard let exact = windows.first(where: { windowNumber($0) == wantedID }) else { return [] }
            return [exact]
        }
        return windows.filter { element in
            guard let bounds = bounds(of: element) else { return false }
            return overlapArea(bounds, context.bounds) > 0
        }
    }

    /// Standard AppKit windows frequently omit AXWindowNumber. Resolve the
    /// HIServices bridge at runtime so a future OS without it still supports
    /// apps exposing the explicit attribute and never guesses a window ID.
    private typealias CopyWindowID = @convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError
    private static let copyWindowID: CopyWindowID? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow") else { return nil }
        return unsafeBitCast(symbol, to: CopyWindowID.self)
    }()

    static func windowNumber(_ element: AXUIElement) -> UInt32? {
        var number = CGWindowID()
        if let copyWindowID, copyWindowID(element, &number) == .success, number != kCGNullWindowID {
            return number
        }
        guard let id = (attribute(element, "AXWindowNumber" as CFString) as? NSNumber)?.uint32Value,
              id != kCGNullWindowID else { return nil }
        return id
    }

    static func targetUnobstructed(_ target: UInt32, ownerPID: pid_t, pointerRegion: ScreenRect?,
                                   orderedWindows: [WindowOrderEntry]) -> Bool {
        for window in orderedWindows where window.ownerPID == ownerPID && window.layer == 0 {
            if window.windowID == target { return true }
            if let region = pointerRegion {
                guard let bounds = window.bounds,
                      [bounds.x, bounds.y, bounds.width, bounds.height].allSatisfy(\.isFinite),
                      bounds.width > 0, bounds.height > 0 else { return false }
                if bounds.x < region.x + region.width, bounds.x + bounds.width > region.x,
                   bounds.y < region.y + region.height, bounds.y + bounds.height > region.y {
                    return false
                }
            }
        }
        return false
    }

    private static func isTargetUnobstructed(_ target: UInt32, ownerPID: pid_t, pointerRegion: ScreenRect?) -> Bool {
        let rows = (CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]) ?? []
        let ownedRows = rows.filter { ($0[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == ownerPID }
        guard ownedRows.allSatisfy({ $0[kCGWindowNumber as String] is NSNumber && $0[kCGWindowLayer as String] is NSNumber }) else { return false }
        let entries = ownedRows.compactMap { row -> WindowOrderEntry? in
            guard let windowID = (row[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let layer = (row[kCGWindowLayer as String] as? NSNumber)?.intValue,
                  let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value else { return nil }
            let bounds = Self.windowBounds(row).map {
                ScreenRect(x: $0.minX, y: $0.minY, width: $0.width, height: $0.height)
            }
            return WindowOrderEntry(windowID: windowID, ownerPID: pid, layer: layer, bounds: bounds)
        }
        return targetUnobstructed(target, ownerPID: ownerPID, pointerRegion: pointerRegion, orderedWindows: entries)
    }


    static func actionNames(of element: AXUIElement) -> [String] {
        var value: CFArray?
        guard AXUIElementCopyActionNames(element, &value) == .success else { return [] }
        return value as? [String] ?? []
    }

    @MainActor
    private static func openApplication(_ applicationURL: URL) async throws {
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.activates = true
        configuration.createsNewApplicationInstance = false
        configuration.promptsUserIfNeeded = false
        _ = try await NSWorkspace.shared.openApplication(at: applicationURL, configuration: configuration)
    }

    private static func windowBounds(_ info: [String: Any]) -> CGRect? {
        guard let rawBounds = info[kCGWindowBounds as String] as? [String: NSNumber],
              let x = rawBounds["X"]?.doubleValue, let y = rawBounds["Y"]?.doubleValue,
              let width = rawBounds["Width"]?.doubleValue, let height = rawBounds["Height"]?.doubleValue,
              [x, y, width, height].allSatisfy(\.isFinite), width > 0, height > 0 else { return nil }
        return CGRect(x: x, y: y, width: width, height: height)
    }

    private static func overlapArea(_ lhs: CGRect, _ rhs: CGRect) -> Double {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull, !intersection.isEmpty else { return 0 }
        return Double(intersection.width * intersection.height)
    }

    private static func collect(
        from element: AXUIElement,
        depth: Int,
        maxDepth: Int,
        limit: Int,
        snapshotID: String,
        referenceOffset: Int,
        deadline: UInt64,
        visibleClip: CGRect,
        appName: String,
        windowTitle: String?,
        isFrontmost: Bool,
        isPartial: inout Bool,
        nodes: inout [AccessibilityNode],
        elementRefs: inout [String: AXUIElement],
        visited: inout Set<CFHashCode>
    ) {
        guard nodes.count < limit, depth <= maxDepth,
              DispatchTime.now().uptimeNanoseconds < deadline else {
            isPartial = true
            return
        }
        // AX calls can block independently for every child element. Bound each
        // message as well as the overall traversal deadline so one hung control
        // cannot stall an observation indefinitely.
        AXUIElementSetMessagingTimeout(element, 0.15)
        let hash = CFHash(element)
        guard visited.insert(hash).inserted else { return }

        // Read only structural metadata together. A text value is deliberately
        // requested separately, after checking the role and protected flag.
        guard let details = Self.attributes(of: element, names: [
            kAXRoleAttribute, kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute,
            kAXEnabledAttribute, kAXSubroleAttribute, kAXPositionAttribute, kAXSizeAttribute,
            "AXHidden", "AXProtectedContent", kAXPlaceholderValueAttribute,
        ]) else {
            isPartial = true
            return
        }
        guard details["AXHidden"] as? Bool != true else { return }
        let role = details[kAXRoleAttribute] as? String ?? ""
        let label = [kAXTitleAttribute, kAXDescriptionAttribute, kAXHelpAttribute, kAXPlaceholderValueAttribute]
            .compactMap { (details[$0] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { !$0.isEmpty } ?? ""
        let enabled = (details[kAXEnabledAttribute] as? NSNumber)?.boolValue ?? true
        let subrole = details[kAXSubroleAttribute] as? String ?? ""
        let elementBounds = Self.bounds(from: details)
        let childClip = ["AXScrollArea", "AXWindow"].contains(role)
            ? visibleClip.intersection(elementBounds ?? visibleClip) : visibleClip
        let isReadableText = Self.canReadTextValue(role: role, subrole: subrole)
            && details["AXProtectedContent"] as? Bool != true
        let textValue = isReadableText ? Self.stringAttribute(element, kAXValueAttribute as CFString) : nil
        let readableLabel = [label, textValue ?? ""].filter { !$0.isEmpty }.reduce(into: [String]()) {
            if !$0.contains($1) { $0.append($1) }
        }.joined(separator: ": ")
        if (Self.actionableRoles.contains(role) || (isReadableText && !readableLabel.isEmpty)), enabled, let rawBounds = elementBounds,
           let bounds = Self.visibleBounds(rawBounds, clippedTo: visibleClip) {
            let reference = "\(snapshotID).\(referenceOffset + nodes.count)"
            let displayLabel = readableLabel.isEmpty ? "Unlabeled \(role) at \(Int(bounds.midX.rounded())),\(Int(bounds.midY.rounded()))" : readableLabel
            nodes.append(AccessibilityNode(
                elementRef: reference,
                role: role,
                label: String(displayLabel.prefix(500)),
                bounds: ScreenRect(x: bounds.origin.x, y: bounds.origin.y, width: bounds.width, height: bounds.height),
                enabled: enabled,
                appName: appName,
                windowTitle: windowTitle,
                isFrontmostApp: isFrontmost,
                secondaryActions: actionableRoles.contains(role) && !isProtectedField(role: role, subrole: subrole)
                    ? secondaryActions(of: element) : nil
            ))
            elementRefs[reference] = element
        }

        guard depth < maxDepth, nodes.count < limit else { return }
        var childValue: CFTypeRef?
        let childStatus = AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &childValue)
        guard childStatus == .success else {
            // Leaf nodes commonly have no children attribute. A timeout or
            // invalid element is different: the remaining subtree is unknown.
            if childStatus != .attributeUnsupported && childStatus != .noValue { isPartial = true }
            return
        }
        guard let children = childValue as? [AXUIElement] else {
            isPartial = true
            return
        }
        for child in children {
            collect(from: child, depth: depth + 1, maxDepth: maxDepth, limit: limit,
                    snapshotID: snapshotID, referenceOffset: referenceOffset, deadline: deadline, visibleClip: childClip,
                    appName: appName, windowTitle: windowTitle, isFrontmost: isFrontmost,
                    isPartial: &isPartial,
                    nodes: &nodes, elementRefs: &elementRefs, visited: &visited)
            if nodes.count >= limit { break }
            if DispatchTime.now().uptimeNanoseconds >= deadline { isPartial = true; break }
        }
    }

    static func visibleBounds(_ bounds: CGRect, clippedTo clip: CGRect) -> CGRect? {
        let result = bounds.intersection(clip)
        return result.isNull || result.isEmpty ? nil : result
    }

    static func canReadTextValue(role: String, subrole: String) -> Bool {
        guard !isProtectedField(role: role, subrole: subrole) else { return false }
        return role == "AXStaticText" || editableRoles.contains(role)
    }

    static func attribute(_ element: AXUIElement, _ attribute: CFString) -> CFTypeRef? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, attribute, &value) == .success else { return nil }
        return value
    }

    static func stringAttribute(_ element: AXUIElement, _ attributeName: CFString) -> String? {
        attribute(element, attributeName) as? String
    }

    /// One IPC instead of one per attribute. AX returns per-column nulls or
    /// boxed AX errors for unsupported names. A transport error is a missing
    /// subtree, not a reason to repeat the same timeout once for every name.
    static func attributes(of element: AXUIElement, names: [String]) -> [String: CFTypeRef]? {
        var result: CFArray?
        let status = AXUIElementCopyMultipleAttributeValues(element, names as CFArray, [], &result)
        if status == .success, let values = result as? [CFTypeRef], values.count == names.count {
            return decodedAttributes(names: names, values: values)
        }
        guard [.success, .notImplemented, .attributeUnsupported, .illegalArgument].contains(status) else { return nil }
        var fields: [String: CFTypeRef] = [:]
        for name in names {
            var value: CFTypeRef?
            switch AXUIElementCopyAttributeValue(element, name as CFString, &value) {
            case .success: fields[name] = value
            case .cannotComplete, .invalidUIElement, .apiDisabled: return nil
            default: continue
            }
        }
        return fields
    }

    static func decodedAttributes(names: [String], values: [CFTypeRef]) -> [String: CFTypeRef]? {
        guard names.count == values.count else { return nil }
        var fields: [String: CFTypeRef] = [:]
        for (name, value) in zip(names, values) {
            guard CFGetTypeID(value) != CFNullGetTypeID() else { continue }
            if CFGetTypeID(value) == AXValueGetTypeID() {
                let boxed = unsafeDowncast(value, to: AXValue.self)
                if AXValueGetType(boxed) == .axError {
                    var error = AXError.success
                    guard AXValueGetValue(boxed, .axError, &error),
                          ![.cannotComplete, .invalidUIElement, .apiDisabled].contains(error) else { return nil }
                    continue
                }
            }
            fields[name] = value
        }
        return fields
    }

    static func bounds(of element: AXUIElement) -> CGRect? {
        guard let fields = attributes(of: element, names: [kAXPositionAttribute, kAXSizeAttribute]) else { return nil }
        return bounds(from: fields)
    }

    static func bounds(from fields: [String: CFTypeRef]) -> CGRect? {
        guard let positionRef = fields[kAXPositionAttribute], let sizeRef = fields[kAXSizeAttribute],
              CFGetTypeID(positionRef) == AXValueGetTypeID(), CFGetTypeID(sizeRef) == AXValueGetTypeID() else { return nil }
        let positionValue = unsafeDowncast(positionRef, to: AXValue.self)
        let sizeValue = unsafeDowncast(sizeRef, to: AXValue.self)
        var origin = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &origin), AXValueGetValue(sizeValue, .cgSize, &size),
              [origin.x, origin.y, size.width, size.height].allSatisfy(\.isFinite),
              size.width >= 0, size.height >= 0 else { return nil }
        return CGRect(origin: origin, size: size)
    }
}
