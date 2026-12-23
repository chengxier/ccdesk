import Foundation

public enum MouseButton: String, Codable, Equatable, Sendable {
    case left
    case right
    case middle
}

public enum ScrollDirection: String, Codable, Equatable, Sendable {
    case up
    case down
    case left
    case right
}

public enum ScrollUnit: String, Codable, Equatable, Sendable {
    case pixels
    case lines
}

public enum TextSelectionMode: String, Codable, Equatable, Sendable {
    case text
    case before = "cursor_before"
    case after = "cursor_after"
}

public enum ComputerAction: Codable, Equatable, Sendable {
    case click(elementRef: String, button: MouseButton = .left, clickCount: Int = 1, modifiers: [String] = [])
    case clickPoint(frameID: String, x: Double, y: Double, button: MouseButton = .left,
                    clickCount: Int = 1, modifiers: [String] = [])
    case clickAtCursor(button: MouseButton = .left, clickCount: Int = 1, modifiers: [String] = [])
    case move(frameID: String, x: Double, y: Double, modifiers: [String] = [])
    case typeText(String, elementRef: String? = nil, replace: Bool = false)
    case selectText(elementRef: String, text: String, prefix: String = "", suffix: String = "",
                    mode: TextSelectionMode = .text)
    case secondaryAction(elementRef: String, action: String)
    case pressKey(String, repeatCount: Int = 1)
    case holdKey(String, milliseconds: Int)
    case scroll(frameID: String, x: Double, y: Double, deltaX: Double, deltaY: Double,
                unit: ScrollUnit = .pixels, modifiers: [String] = [])
    case scrollAtCursor(direction: ScrollDirection, amount: Double, modifiers: [String] = [])
    case drag(frameID: String, fromX: Double, fromY: Double, toX: Double, toY: Double, modifiers: [String] = [])
    case mouseDown(frameID: String, x: Double, y: Double, button: MouseButton)
    case mouseUp(frameID: String, x: Double, y: Double, button: MouseButton)
    case mouseDownAtCursor(button: MouseButton = .left)
    case mouseUpAtCursor(button: MouseButton = .left)
    case wait(milliseconds: Int)
}

public enum ActionVisualKind: String, Codable, Equatable, Sendable {
    case idle
    case click
    case move
    case type
    case key
    case keyRelease
    case hold
    case release
    case scroll
    case drag
    case wait
}

public enum ActionEventPhase: String, Codable, Equatable, Sendable {
    case started
    case progress
    case completed
    case unconfirmed
    case failed

    public var isTerminal: Bool { self != .started && self != .progress }

    static func phaseForError(_ error: Error) -> Self {
        switch error as? BackgroundAXError {
        case .unconfirmedPress, .unconfirmedEdit: return .unconfirmed
        default: return .failed
        }
    }
}

public extension ComputerAction {
    func visualKind(isDragging: Bool = false) -> ActionVisualKind {
        switch self {
        case .click, .clickPoint, .clickAtCursor: .click
        case .move: isDragging ? .drag : .move
        case .typeText, .selectText: .type
        case .secondaryAction: .click
        case .pressKey, .holdKey: .key
        case .scroll, .scrollAtCursor: .scroll
        case .drag: .drag
        case .mouseDown, .mouseDownAtCursor: .hold
        case .mouseUp, .mouseUpAtCursor: .release
        case .wait: .wait
        }
    }
}

public struct ActionReceipt: Codable, Equatable, Sendable {
    public let actionID: String
    /// Echo of the caller-supplied request id, when it sent one.
    public let requestID: String?
    /// Target generation this action ran against.
    public let targetGeneration: UInt64?
    public let frameID: String?
    public let resolvedScreenPoint: ScreenPoint?
    public let frameAgeMilliseconds: Double?
    public let completedAtMonotonicNanoseconds: UInt64
    public let textDeliveryVerified: Bool?
    /// Set when the input was delivered but had no observable effect that the app
    /// can rule out as normal — e.g. a window drag on an inactive window.
    public let warning: String?
    /// Which route actually carried the input: window accessibility action,
    /// window pixel event posted to the process, or the system HID stream.
    public let route: ActionRoute
    /// How far the input got. `sent` means the event was dispatched; it does not
    /// mean the target app accepted it.
    public let dispatch: ActionDispatch
    /// Whether an independent postcondition confirmed the requested change.
    public let effect: ActionEffect
    /// Machine-readable explanation, e.g. `postcondition_timeout`.
    public let reason: String?
    /// What the caller should do next: `none`, `observe`, `reselect_target`.
    public let next: String?
    /// Which independent postcondition readings supported `effect`, with their
    /// sample time and source. Empty when no postcondition was evaluated.
    public let evidence: [String]

    public init(actionID: String, requestID: String? = nil, targetGeneration: UInt64? = nil,
                frameID: String?, resolvedScreenPoint: ScreenPoint?,
                frameAgeMilliseconds: Double? = nil, completedAtMonotonicNanoseconds: UInt64,
                textDeliveryVerified: Bool? = nil, warning: String? = nil,
                route: ActionRoute = .systemInput, dispatch: ActionDispatch = .sent,
                effect: ActionEffect = .unknown, reason: String? = nil, next: String? = nil,
                evidence: [String] = []) {
        self.actionID = actionID
        self.requestID = requestID
        self.targetGeneration = targetGeneration
        self.frameID = frameID
        self.resolvedScreenPoint = resolvedScreenPoint
        self.frameAgeMilliseconds = frameAgeMilliseconds
        self.completedAtMonotonicNanoseconds = completedAtMonotonicNanoseconds
        self.textDeliveryVerified = textDeliveryVerified
        self.warning = warning
        self.route = route
        self.dispatch = dispatch
        self.effect = effect
        self.reason = reason
        self.next = next
        self.evidence = evidence
    }

    /// Copy with a postcondition verdict. Used after dispatch, when the tool
    /// layer has observed the target and can promote or refute `effect`.
    public func withVerdict(effect: ActionEffect, reason: String?, next: String?, evidence: [String]) -> ActionReceipt {
        ActionReceipt(actionID: actionID, requestID: requestID, targetGeneration: targetGeneration,
                      frameID: frameID, resolvedScreenPoint: resolvedScreenPoint,
                      frameAgeMilliseconds: frameAgeMilliseconds,
                      completedAtMonotonicNanoseconds: completedAtMonotonicNanoseconds,
                      textDeliveryVerified: textDeliveryVerified, warning: warning,
                      route: route, dispatch: dispatch, effect: effect, reason: reason,
                      next: next, evidence: evidence)
    }
}

public enum ActionRoute: String, Codable, Equatable, Sendable {
    case windowAXFocus = "window_ax_focus"
    case windowAXText = "window_ax_text"
    case windowAXSecondary = "window_ax_secondary"
    case windowAXSelection = "window_ax_selection"
    case windowAXPress = "window_ax_press"
    case windowPixel = "window_pixel"
    case systemInput = "system_input"
    case none
}

public enum ActionDispatch: String, Codable, Equatable, Sendable {
    case none
    case sent
    case partial
    case unknown
}

public enum ActionEffect: String, Codable, Equatable, Sendable {
    case verified
    case mismatch
    case unknown
    case notChecked = "not_checked"
}

public struct ActionEvent: Codable, Equatable, Sendable, Identifiable {
    public let actionID: String
    public let sessionID: String
    public let kind: ActionVisualKind
    public let phase: ActionEventPhase
    public let label: String
    public let screenPoint: ScreenPoint?
    public let startScreenPoint: ScreenPoint?
    public let emittedAtMonotonicNanoseconds: UInt64
    /// Postcondition verdict carried on the completion event, when one exists.
    /// PIP shows `verified`/`mismatch` instead of a bare "done".
    public let effect: ActionEffect?
    public let targetGeneration: UInt64?

    public var id: String { actionID }

    public init(
        actionID: String,
        sessionID: String,
        label: String,
        screenPoint: ScreenPoint?,
        startScreenPoint: ScreenPoint? = nil,
        emittedAtMonotonicNanoseconds: UInt64,
        kind: ActionVisualKind,
        phase: ActionEventPhase,
        effect: ActionEffect? = nil,
        targetGeneration: UInt64? = nil
    ) {
        self.actionID = actionID
        self.sessionID = sessionID
        self.targetGeneration = targetGeneration
        self.kind = kind
        self.phase = phase
        self.effect = effect
        self.label = label
        self.screenPoint = screenPoint
        self.startScreenPoint = startScreenPoint
        self.emittedAtMonotonicNanoseconds = emittedAtMonotonicNanoseconds
    }

    public func withPhase(_ phase: ActionEventPhase, emittedAtMonotonicNanoseconds: UInt64) -> ActionEvent {
        ActionEvent(actionID: actionID, sessionID: sessionID, label: label, screenPoint: screenPoint,
                    startScreenPoint: startScreenPoint,
                    emittedAtMonotonicNanoseconds: emittedAtMonotonicNanoseconds,
                    kind: kind, phase: phase, effect: effect, targetGeneration: targetGeneration)
    }

    public func withEffect(_ effect: ActionEffect) -> ActionEvent {
        ActionEvent(actionID: actionID, sessionID: sessionID, label: label, screenPoint: screenPoint,
                    startScreenPoint: startScreenPoint,
                    emittedAtMonotonicNanoseconds: emittedAtMonotonicNanoseconds,
                    kind: kind, phase: phase, effect: effect, targetGeneration: targetGeneration)
    }

    public func withUpdate(_ phase: ActionEventPhase, screenPoint: ScreenPoint?, emittedAtMonotonicNanoseconds: UInt64,
                           effect: ActionEffect? = nil) -> ActionEvent {
        ActionEvent(actionID: actionID, sessionID: sessionID, label: label, screenPoint: screenPoint,
                    startScreenPoint: startScreenPoint, emittedAtMonotonicNanoseconds: emittedAtMonotonicNanoseconds,
                    kind: kind, phase: phase, effect: effect ?? self.effect, targetGeneration: targetGeneration)
    }
}
