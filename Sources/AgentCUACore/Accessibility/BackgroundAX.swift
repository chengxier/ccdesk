import ApplicationServices
import CoreGraphics
import Foundation

/// Holds no copy of the field content. An external change invalidates our
/// virtual caret so it cannot silently select the wrong characters.
struct AXFieldFocus {
    let element: AXUIElement
    let generation: UInt64
    let lease: String
    let target: CaptureTarget
    let selection: AXVirtualSelection
    let fingerprint: Int

    init(_ field: AXUIElement, session: AgentSession, value: String, selection: AXVirtualSelection) {
        self.element = field
        self.generation = session.targetGeneration
        self.lease = session.leaseNonce
        self.target = session.target
        self.selection = selection
        self.fingerprint = Self.fingerprint(value)
    }

    func matches(_ session: AgentSession) -> Bool {
        generation == session.targetGeneration && target == session.target && lease == session.leaseNonce
    }

    static func fingerprint(_ value: String) -> Int {
        // String equality alone treats canonically equivalent strings as
        // identical even when they have different UTF-16 offsets.
        var hash = Hasher()
        for unit in value.utf16 { hash.combine(unit) }
        return hash.finalize()
    }
}

/// The web process may publish its AX tree after the initial read. Start
/// that budget with capture preparation, not on the user's first click.
struct BackgroundHitWarmup {
    private var owner: String?
    private var deadlines: [CGWindowID: ContinuousClock.Instant] = [:]
    static let budget: Duration = .milliseconds(42)

    mutating func record(_ id: CGWindowID, sessionID: String, now: ContinuousClock.Instant = .now) {
        if owner != sessionID || (deadlines.count >= 8 && deadlines[id] == nil) {
            owner = sessionID
            deadlines.removeAll(keepingCapacity: true)
        }
        deadlines[id] = now.advanced(by: Self.budget)
    }

    func remaining(_ id: CGWindowID, sessionID: String, now: ContinuousClock.Instant = .now) -> Duration {
        guard owner == sessionID, let end = deadlines[id] else { return Self.budget }
        return max(.zero, min(Self.budget, now.duration(to: end)))
    }
}

extension AccessibilityReader {
    static let editableRoles: Set<String> = ["AXTextField", "AXTextArea", "AXComboBox", "AXSearchField"]

    static func isProtectedField(role: String, subrole: String) -> Bool {
        [role, subrole].contains { $0.localizedCaseInsensitiveContains("secure") ||
            $0.localizedCaseInsensitiveContains("password") }
    }

    static func isProtectedField(_ element: AXUIElement, role: String? = nil, subrole: String? = nil) -> Bool {
        let role = role ?? stringAttribute(element, kAXRoleAttribute as CFString) ?? ""
        let subrole = subrole ?? stringAttribute(element, kAXSubroleAttribute as CFString) ?? ""
        return isProtectedField(role: role, subrole: subrole) ||
            (attribute(element, "AXProtectedContent" as CFString) as? Bool == true)
    }

    private static func elementAttribute(_ element: AXUIElement, _ name: CFString) -> AXUIElement? {
        guard let raw = attribute(element, name), CFGetTypeID(raw) == AXUIElementGetTypeID() else { return nil }
        return unsafeDowncast(raw, to: AXUIElement.self)
    }

    static func owningWindowID(of element: AXUIElement) -> CGWindowID? {
        if let window = elementAttribute(element, kAXWindowAttribute as CFString),
           let id = windowNumber(window) { return id }
        if let id = windowNumber(element) { return id }
        if let top = elementAttribute(element, kAXTopLevelUIElementAttribute as CFString) { return windowNumber(top) }
        return nil
    }

    private static func settable(_ element: AXUIElement, _ name: CFString) -> Bool {
        var flag = DarwinBoolean(false)
        return AXUIElementIsAttributeSettable(element, name, &flag) == .success && flag.boolValue
    }

    private static func available(_ element: AXUIElement) -> Bool {
        (attribute(element, kAXEnabledAttribute as CFString) as? Bool) != false &&
            (attribute(element, "AXHidden" as CFString) as? Bool) != true
    }

    private func boundElement(_ ref: String, session: AgentSession) throws -> AXUIElement {
        guard let references = elementsBySession[session.id], references.matches(session),
              let element = references[ref] else { throw AccessibilityReaderError.staleElement }
        return element
    }

    /// A background hit test is scoped to a specific window, even when the
    /// application has another window with the same title and frame on top.
    private struct Destination {
        let app: AXUIElement
        let id: CGWindowID

        init(_ session: AgentSession) throws {
            guard session.scope == .control else { throw SessionError.controlNotGranted }
            guard session.state == .active else { throw SessionError.notFound }
            guard case .window(let id) = session.target, let pid = TargetCatalog.ownerPID(ofWindow: id),
                  pid != ProcessInfo.processInfo.processIdentifier else { throw BackgroundAXError.wrongWindow }
            guard AXIsProcessTrusted() else { throw AccessibilityReaderError.permissionMissing }
            self.id = id
            self.app = AXUIElementCreateApplication(pid)
            AXUIElementSetMessagingTimeout(app, 0.12)
        }

        func validate(_ element: AXUIElement) throws {
            AXUIElementSetMessagingTimeout(element, 0.12)
            guard owningWindowID(of: element) == id else { throw BackgroundAXError.wrongWindow }
            guard available(element) else { throw AccessibilityReaderError.invalidElement }
        }
    }

    /// WebKit publishes its remote accessibility subtree lazily. Request the
    /// window's children while capture is starting, before the first hit test.
    /// No focus change, text read, action or cross-window content traversal.
    func prepareBackgroundHitTesting(for target: CaptureTarget, sessionID: String) {
        guard case .window(let id) = target, AXIsProcessTrusted(),
              let pid = TargetCatalog.ownerPID(ofWindow: id),
              pid != ProcessInfo.processInfo.processIdentifier else { return }
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.06)
        guard let windows = Self.attribute(app, kAXWindowsAttribute as CFString) as? [AXUIElement],
              let window = windows.first(where: { Self.windowNumber($0) == id }) else { return }
        AXUIElementSetMessagingTimeout(window, 0.06)
        if Self.attribute(window, kAXChildrenAttribute as CFString) != nil {
            backgroundHitWarmup.record(id, sessionID: sessionID)
        }
    }

    public func clearVirtualFocus(sessionID: String) {
        pendingVerification.removeValue(forKey: sessionID)
        virtualFocus.removeValue(forKey: sessionID)
        typingTargetBySession.removeValue(forKey: sessionID)
    }

    public func hasVirtualFocus(sessionID: String) -> Bool { virtualFocus[sessionID] != nil }

    /// Returns unavailable when there is no accessible hit. A
    /// failed/ambiguous AXPress throws and must never be replayed as a click.
    public func backgroundClick(at point: ScreenPoint, elementRef: String? = nil,
                                session: AgentSession) throws -> BackgroundClickResult {
        try classifyAndClick(at: point, elementRef: elementRef, session: session).result
    }

    // Resolve the underlying web surface and AX candidate in one traversal.
    // A web fallback is allowed only if no AX event has been dispatched.
    func classifyAndClick(at point: ScreenPoint, elementRef: String?, session: AgentSession) throws
      -> (result: BackgroundClickResult, webContent: Bool) {
        let reference = try elementRef.map { try boundElement($0, session: session) }
        let destination = try Destination(session)
        let location = CGPoint(x: point.x, y: point.y)
        clearVirtualFocus(sessionID: session.id)
        var web = false
        guard let element = reference ?? Self.backgroundHit(location, in: destination, web: &web) else {
            return (.unavailable, web)
        }
        try destination.validate(element)
        guard let frame = Self.bounds(of: element), frame.contains(location),
              let role = Self.stringAttribute(element, kAXRoleAttribute as CFString) else {
            throw AccessibilityReaderError.invalidElement
        }
        if Self.editableRoles.contains(role) || Self.isProtectedField(role: role, subrole: "") {
            // AXFocused and AXPress can make an inactive window key. Keep
            // an independent caret instead and apply edits to this element.
            let field = try Self.readField(element)
            let range = reference == nil ? Self.range(at: location, in: element) : nil
            let selection = try AXVirtualSelection(value: field.value, range: range ?? field.selection)
            virtualFocus[session.id] = AXFieldFocus(element, session: session, value: field.value, selection: selection)
            return (.virtualFocus, false)
        }
        guard Self.actionNames(of: element).contains(kAXPressAction as String) else {
            return (.unavailable, web || role == "AXWebArea" || Self.isWebField(element))
        }
        try Task.checkCancellation()
        let status = Self.performBackgroundAction(element, name: kAXPressAction as CFString)
        guard status == .success else { throw BackgroundAXError.unconfirmedPress(status.rawValue) }
        return (.pressed, false)
    }

    // Validation uses a short read budget. AXPress can take longer than that
    // even after the target has processed the click (e.g. an AppKit animation).
    // Allow one bounded dispatch, then restore the read budget. Never retry it.
    private static func performBackgroundAction(_ element: AXUIElement, name: CFString) -> AXError {
        AXUIElementSetMessagingTimeout(element, 0.65)
        defer { AXUIElementSetMessagingTimeout(element, 0.12) }
        return AXUIElementPerformAction(element, name)
    }

    /// Hit the application's own AX tree first. If a sibling obscures this
    /// window, walk only the requested window's children under the point.
    /// Multiple independent candidates are ambiguous, so never pick the first.
    private static func backgroundHit(_ point: CGPoint, in destination: Destination, web: inout Bool) -> AXUIElement? {
        var hit: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(destination.app, Float(point.x), Float(point.y), &hit)
        if result == .success, let hit, owningWindowID(of: hit) == destination.id {
            var node = hit
            var containerHit = false
            for depth in 0..<16 {
                guard let role = stringAttribute(node, kAXRoleAttribute as CFString) else { return nil }
                if role == "AXWebArea" { web = true }
                if isClickCandidate(role: role), bounds(of: node)?.contains(point) == true { return node }
                if depth == 0 {
                    containerHit = ["AXWindow", "AXGroup", "AXApplication", "AXWebArea", "AXScrollArea"].contains(role)
                }
                if role == "AXWindow" || role == "AXApplication" { break }
                guard let parent = elementAttribute(node, kAXParentAttribute as CFString) else { break }
                node = parent
            }
            // A noninteractive leaf may be covering a button within this
            // window. Don't click through it. A generic container is ambiguous
            // and can be resolved from that specific window's descendants.
            if !containerHit {
                // The ancestor walk above already checked for AXWebArea.
                if !web { web = attribute(hit, "AXDOMIdentifier" as CFString) != nil }
                return nil
            }
        }
        guard result != .cannotComplete else { return nil }
        return scopedHit(point, in: destination, webAreaOnly: false, web: &web)
    }

    /// Application-wide hit testing may resolve the covering sibling window.
    /// Limit the fallback to subtrees of the requested window at the target
    /// point. Never infer a web click from an unrelated window in that app.
    private static func scopedHit(_ point: CGPoint, in destination: Destination,
                                  webAreaOnly: Bool, web: inout Bool) -> AXUIElement? {
        guard let windows = attribute(destination.app, kAXWindowsAttribute as CFString) as? [AXUIElement],
              let window = windows.first(where: { windowNumber($0) == destination.id }) else { return nil }
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(100))
        var stack: [(AXUIElement, Int)] = [(window, 0)]
        var winner: AXUIElement?
        var visited: Set<CFHashCode> = []
        while let (node, depth) = stack.popLast() {
            guard depth <= 48, visited.count < 512, ContinuousClock.now < deadline else { return nil }
            guard visited.insert(CFHash(node)).inserted else { continue }
            AXUIElementSetMessagingTimeout(node, 0.08)
            guard let metadata = attributes(of: node, names: [
                kAXPositionAttribute, kAXSizeAttribute, kAXRoleAttribute, kAXEnabledAttribute, "AXHidden",
            ]) else { return nil }
            let box = bounds(from: metadata)
            if let box, !box.isEmpty, !box.contains(point) { continue }
            guard let role = metadata[kAXRoleAttribute] as? String, metadata[kAXEnabledAttribute] as? Bool != false,
                  metadata["AXHidden"] as? Bool != true else { continue }
            if role == "AXWebArea", box?.contains(point) == true, owningWindowID(of: node) == destination.id {
                web = true
                if webAreaOnly { return node }
            }
            if !webAreaOnly, isClickCandidate(role: role), box?.contains(point) == true,
               editableRoles.contains(role) || isProtectedField(role: role, subrole: "") ||
                actionNames(of: node).contains(kAXPressAction as String) {
                guard winner == nil else { return nil }
                winner = node
                // Editable controls and buttons can expose decorative children.
                if role != "AXCell" && role != "AXRow" { continue }
            }
            if let children = attribute(node, kAXChildrenAttribute as CFString) as? [AXUIElement] {
                guard children.count + stack.count <= 512 else { return nil }
                for child in children { stack.append((child, depth + 1)) }
            }
        }
        return winner
    }

    private static func isClickCandidate(role: String) -> Bool {
        coordinatePressableRoles.contains(role) || editableRoles.contains(role) || isProtectedField(role: role, subrole: "")
    }

    private static func range(at point: CGPoint, in element: AXUIElement) -> CFRange? {
        var point = point
        guard let parameter = AXValueCreate(.cgPoint, &point) else { return nil }
        var raw: CFTypeRef?
        guard AXUIElementCopyParameterizedAttributeValue(element, kAXRangeForPositionParameterizedAttribute as CFString,
                                                          parameter, &raw) == .success,
              let range = decodeRange(raw), range.location >= 0 else { return nil }
        return CFRange(location: range.location, length: 0)
    }

    private static func decodeRange(_ raw: CFTypeRef?) -> CFRange? {
        guard let raw, CFGetTypeID(raw) == AXValueGetTypeID() else { return nil }
        let value = unsafeDowncast(raw, to: AXValue.self)
        var range = CFRange()
        guard AXValueGetType(value) == .cfRange, AXValueGetValue(value, .cfRange, &range),
              range.location != kCFNotFound, range.location != NSNotFound else { return nil }
        return range
    }

    private static func matchesRange(_ element: AXUIElement, _ range: CFRange) -> Bool {
        guard let selected = decodeRange(attribute(element, kAXSelectedTextRangeAttribute as CFString)) else { return false }
        return selected.location == range.location && selected.length == range.length
    }

    private struct Field {
        let element: AXUIElement
        let value: String
        let selection: CFRange?
        let useSelectedText: Bool
    }

    /// WKWebView accepts a plain event in an inactive window. Adding the
    /// AppKit inactive-window modifier here would change link and canvas actions.
    func isWebContent(at point: ScreenPoint, in session: AgentSession) -> Bool {
        guard let target = try? Destination(session) else { return false }
        var hit: AXUIElement?
        let result = AXUIElementCopyElementAtPosition(target.app, Float(point.x), Float(point.y), &hit)
        if result == .success, let hit, Self.owningWindowID(of: hit) == target.id {
            let role = Self.stringAttribute(hit, kAXRoleAttribute as CFString) ?? ""
            if role == "AXWebArea" || Self.isWebField(hit) { return true }
            guard ["AXGroup", "AXWindow", "AXScrollArea"].contains(role) else { return false }
        }
        guard result != .cannotComplete else { return false }
        var web = false
        return Self.scopedHit(CGPoint(x: point.x, y: point.y), in: target, webAreaOnly: true, web: &web) != nil
    }

    private static func isWebField(_ element: AXUIElement) -> Bool {
        if attribute(element, "AXDOMIdentifier" as CFString) != nil { return true }
        var node = element
        for _ in 0..<16 {
            guard let parent = elementAttribute(node, kAXParentAttribute as CFString),
                  let role = stringAttribute(parent, kAXRoleAttribute as CFString) else { return false }
            if role == "AXWebArea" { return true }
            if role == "AXWindow" || role == "AXApplication" { return false }
            node = parent
        }
        return false
    }

    private static func readField(_ element: AXUIElement) throws -> Field {
        let role = stringAttribute(element, kAXRoleAttribute as CFString) ?? ""
        guard !isProtectedField(element, role: role) else { throw BackgroundAXError.protectedField }
        let valueSettable = settable(element, kAXValueAttribute as CFString)
        let useSelectedText = (!valueSettable || role == "AXTextArea")
            && settable(element, kAXSelectedTextAttribute as CFString)
        guard editableRoles.contains(role), (valueSettable || useSelectedText),
              let value = stringAttribute(element, kAXValueAttribute as CFString), value.utf16.count <= 100_000
        else { throw BackgroundAXError.fieldUnavailable }
        let selection = decodeRange(attribute(element, kAXSelectedTextRangeAttribute as CFString))
        return Field(element: element, value: value, selection: selection, useSelectedText: useSelectedText)
    }

    /// A nil result means there is no AX field to address, and no text was
    /// sent. An explicit reference or virtual focus can never silently fall
    /// back to the key window. Verify even one-character writes.
    public func backgroundType(_ text: String, elementRef: String? = nil, replace: Bool = false,
                               session: AgentSession) async throws -> Bool? {
        guard text.count <= 4_000 else { throw ActionPolicyError.textTooLong }
        let reference = try elementRef.map { try boundElement($0, session: session) }
        let destination = try Destination(session)
        let focus = virtualFocus[session.id]
        let field: Field
        let selection: AXVirtualSelection
        if let reference {
            try destination.validate(reference)
            field = try Self.readField(reference)
            if !replace, let focus, focus.matches(session), CFEqual(focus.element, reference),
               focus.fingerprint == AXFieldFocus.fingerprint(field.value) {
                selection = focus.selection
            } else {
                selection = try AXVirtualSelection(value: field.value, range: replace ? nil : field.selection)
            }
        } else if let focus {
            (field, selection) = try focusedField(focus, in: destination, session: session)
        } else {
            // Ask only this app. Never look up the system-wide focused element.
            guard let element = Self.elementAttribute(destination.app, kAXFocusedUIElementAttribute as CFString) else {
                return nil
            }
            try destination.validate(element)
            let role = Self.stringAttribute(element, kAXRoleAttribute as CFString) ?? ""
            guard !Self.isProtectedField(element, role: role) else { throw BackgroundAXError.protectedField }
            guard Self.editableRoles.contains(role) else { return nil }
            field = try Self.readField(element)
            selection = try AXVirtualSelection(value: field.value, range: replace ? nil : field.selection)
        }
        let edit = try selection.edit(field.value, inserting: text, replace: replace)
        return try await apply(edit, to: field, session: session)
    }

    static func secondaryActions(of element: AXUIElement) -> [String] {
        actionNames(of: element).filter { !["AXPress", "AXRaise"].contains($0) && !$0.isEmpty }
    }

    func performSecondary(elementRef: String, action: String, session: AgentSession) throws {
        let element = try boundElement(elementRef, session: session)
        let destination = try Destination(session)
        try destination.validate(element)
        guard !Self.isProtectedField(element), Self.secondaryActions(of: element).contains(action) else {
            throw AccessibilityReaderError.invalidElement
        }
        clearVirtualFocus(sessionID: session.id)
        try Task.checkCancellation()
        let result = Self.performBackgroundAction(element, name: action as CFString)
        guard result == .success else { throw BackgroundAXError.unconfirmedPress(result.rawValue) }
    }

    func selectText(elementRef: String, text: String, prefix: String, suffix: String, mode: TextSelectionMode,
                    session: AgentSession) throws {
        let element = try boundElement(elementRef, session: session)
        let destination = try Destination(session)
        try destination.validate(element)
        let field = try Self.readField(element)
        let selection = try AXVirtualSelection.match(in: field.value, text: text, prefix: prefix, suffix: suffix, mode: mode)
        // AppKit may not have a field editor for an inactive text field.
        // Keep the caret local in that case. WebKit can display a selection.
        if field.useSelectedText || Self.isWebField(element) {
            let name = kAXSelectedTextRangeAttribute as CFString
            var range = selection.range
            try Task.checkCancellation()
            guard Self.settable(element, name), let raw = AXValueCreate(.cfRange, &range),
                  AXUIElementSetAttributeValue(element, name, raw) == .success,
                  Self.matchesRange(element, selection.range),
                  let current = Self.stringAttribute(element, kAXValueAttribute as CFString),
                  current.utf16.elementsEqual(field.value.utf16) else { throw BackgroundAXError.fieldUnavailable }
        }
        virtualFocus[session.id] = AXFieldFocus(element, session: session, value: field.value, selection: selection)
    }

    public func editVirtualFocus(chord: KeyChord, repeatCount: Int, session: AgentSession) async throws -> Bool {
        guard let focus = virtualFocus[session.id] else { return false }
        let (field, selection) = try focusedField(focus, in: Destination(session), session: session)
        guard let edit = try selection.edit(field.value, chord: chord, repeatCount: repeatCount) else { return false }
        guard try await apply(edit, to: field, session: session) else { throw BackgroundAXError.unconfirmedEdit }
        return true
    }

    private func focusedField(_ focus: AXFieldFocus, in destination: Destination,
                              session: AgentSession) throws -> (Field, AXVirtualSelection) {
        guard focus.matches(session) else { throw AccessibilityReaderError.staleElement }
        try destination.validate(focus.element)
        let field = try Self.readField(focus.element)
        guard AXFieldFocus.fingerprint(field.value) == focus.fingerprint else { throw BackgroundAXError.changedField }
        return (field, focus.selection)
    }

    private func apply(_ edit: AXVirtualEdit, to field: Field, session: AgentSession) async throws -> Bool {
        let element = field.element
        if !edit.value.utf16.elementsEqual(field.value.utf16) {
            guard edit.value.utf16.count <= 100_000, let range = edit.replaced else {
                throw BackgroundAXError.fieldUnavailable
            }
            // Rich text must be edited through AXSelectedText when available
            // so formatting outside the edited range survives. Unfocused
            // AppKit single-line fields often have no shared field editor.
            let useRange = field.useSelectedText
            try Task.checkCancellation()
            guard !Self.isProtectedField(element),
                  let current = Self.stringAttribute(element, kAXValueAttribute as CFString),
                  current.utf16.elementsEqual(field.value.utf16) else { throw BackgroundAXError.changedField }
            // WebKit accepts AXValue on an inactive DOM field without
            // applying it. Set the range in this exact web field first.
            // Do not activate the NSWindow or set AXFocused on the app.
            let primeWebSelection = Self.attribute(element, kAXFocusedAttribute as CFString) as? Bool != true
                && Self.isWebField(element)
            if useRange || primeWebSelection {
                let name = kAXSelectedTextRangeAttribute as CFString
                if primeWebSelection || !Self.matchesRange(element, range) {
                    var range = range
                    guard Self.settable(element, name), let raw = AXValueCreate(.cfRange, &range),
                          AXUIElementSetAttributeValue(element, name, raw) == .success,
                          (!useRange || Self.matchesRange(element, range)),
                          let after = Self.stringAttribute(element, kAXValueAttribute as CFString),
                          after.utf16.elementsEqual(field.value.utf16) else {
                        throw BackgroundAXError.fieldUnavailable
                    }
                }
            }
            let attribute = useRange ? kAXSelectedTextAttribute : kAXValueAttribute
            let value = useRange ? edit.replacement : edit.value
            guard case .window(let id) = session.target, Self.owningWindowID(of: element) == id else {
                throw BackgroundAXError.wrongWindow
            }
            try Task.checkCancellation()
            // A timed-out setter may have taken effect. Retry only the read,
            // never the setter or a fallback key event. Native fields normally
            // settle immediately. Web views may update on a later run-loop turn.
            let status = AXUIElementSetAttributeValue(element, attribute as CFString, value as CFString)
            let token = UUID()
            pendingVerification[session.id] = token
            defer {
                if pendingVerification[session.id] == token { pendingVerification.removeValue(forKey: session.id) }
            }
            var verified = false
            for delay in [0, 8, 24, 48] {
                if delay > 0 {
                    try? await Task.sleep(for: .milliseconds(delay))
                    guard pendingVerification[session.id] == token, !Task.isCancelled else { return false }
                }
                guard !Self.isProtectedField(element),
                      let result = Self.stringAttribute(element, kAXValueAttribute as CFString) else { break }
                if result.utf16.elementsEqual(edit.value.utf16) {
                    verified = true
                    break
                }
                if status != .success && status != .cannotComplete { break }
            }
            guard verified else {
                virtualFocus.removeValue(forKey: session.id)
                return false
            }
        }
        virtualFocus[session.id] = AXFieldFocus(element, session: session, value: edit.value, selection: edit.selection)
        return true
    }
}
