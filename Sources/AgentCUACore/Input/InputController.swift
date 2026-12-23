import AppKit
import ApplicationServices
import CoreGraphics
import Foundation
import os

public protocol InputController: Sendable {
    func perform(_ action: ComputerAction, in session: AgentSession) async throws -> ActionReceipt
    func beginBatch(in session: AgentSession) async throws -> String?
    func perform(_ action: ComputerAction, in session: AgentSession, batchID: String?) async throws -> ActionReceipt
    func perform(_ action: ComputerAction, in session: AgentSession, batchID: String?,
                 delivery: DeliveryMode?) async throws -> ActionReceipt
    func finishBatch(in session: AgentSession, batchID: String?) async -> [MouseButton]
    func endBatch(in session: AgentSession, batchID: String?) async
}

public extension InputController {
    func beginBatch(in session: AgentSession) async throws -> String? { nil }

    func perform(_ action: ComputerAction, in session: AgentSession, batchID: String?) async throws -> ActionReceipt {
        try await perform(action, in: session)
    }

    /// Delivery override for one action; implementations that do not care fall
    /// back to the session's mode.
    func perform(_ action: ComputerAction, in session: AgentSession, batchID: String?,
                 delivery: DeliveryMode?) async throws -> ActionReceipt {
        try await perform(action, in: session, batchID: batchID)
    }

    func finishBatch(in session: AgentSession, batchID: String?) async -> [MouseButton] { [] }

    func endBatch(in session: AgentSession, batchID: String?) async {}
}

public enum InputControllerError: Error, Equatable, LocalizedError, Sendable {
    case permissionMissing
    case eventCreationFailed
    case batchTooLarge
    case targetWindowUnavailable
    case targetWindowRaiseFailed(Int32)
    case targetWindowObstructed
    case targetApplicationNotForeground
    case waitingForForeground
    case actionInProgress
    case mouseButtonAlreadyDown
    case backgroundUnavailable(String)

    public var errorDescription: String? {
        switch self {
        case .permissionMissing: "Accessibility permission is required before Computer Use can send keyboard or mouse input."
        case .eventCreationFailed: "macOS could not create the requested input event."
        case .batchTooLarge: "A batch may contain at most 25 actions."
        case .targetWindowUnavailable: "The selected window is no longer available for input."
        case .targetWindowRaiseFailed(let code): "macOS could not raise the selected window (Accessibility error \(code)); input was canceled."
        case .targetWindowObstructed: "The selected window could not be confirmed unobstructed at the requested position. Clear overlapping windows and request a fresh screenshot."
        case .targetApplicationNotForeground: "Target focus changed. Input stopped; observe the target before continuing because a partial action may have been delivered."
        case .waitingForForeground: "waiting_for_foreground: no input dispatched for this action. Keep the session open and wait for the user to return to the target window."
        case .actionInProgress: "Another input action or batch is running for this session. Wait for it to finish before sending another action."
        case .mouseButtonAlreadyDown: "That mouse button is already held. Send mouse_up or stop the session first."
        case .backgroundUnavailable(let detail):
            "background_unavailable: \(detail). Nothing was dispatched. Use foreground mode with the user’s agreement to send real input, or use an element that exposes an accessibility action."
        }
    }
}

public struct BatchActionStep: Codable, Equatable, Sendable {
    public let index: Int
    public let receipt: ActionReceipt?
    public let error: String?
    public let notExecuted: Bool
}

public struct BatchActionResult: Codable, Equatable, Sendable {
    public let steps: [BatchActionStep]
    public let failedIndex: Int?
    public let autoReleasedMouseButtons: [MouseButton]
    public let finalFrame: FrameSnapshot?
    public let finalFrameWarning: String?

    public var succeeded: Bool { failedIndex == nil }
}

public enum ActionBatchRunner {
    /// Let at least one capture interval pass after input before returning a
    /// final screenshot. A fixed 250 ms delay dominated short action batches.
    static let finalFrameMinimumRenderDelayMilliseconds = 50

    public static func execute(
        _ actions: [ComputerAction],
        in session: AgentSession,
        using controller: any InputController,
        frameHub: FrameHub,
        includeFinalFrame: Bool,
        deliveries: [DeliveryMode?] = []
    ) async throws -> BatchActionResult {
        try ActionPolicy.validateBatch(actions)
        guard deliveries.isEmpty || deliveries.count == actions.count,
              session.deliveryMode == .foreground || !deliveries.contains(.foreground) else {
            throw InputControllerError.backgroundUnavailable("foreground input requires an explicit foreground session")
        }
        let batchID = try await controller.beginBatch(in: session)
        var steps: [BatchActionStep] = []
        var failedIndex: Int?
        for (index, action) in actions.enumerated() {
            do {
                let receipt = try await controller.perform(action, in: session, batchID: batchID,
                                                           delivery: deliveries.isEmpty ? nil : deliveries[index])
                if receipt.effect == .mismatch || receipt.textDeliveryVerified == false {
                    failedIndex = index
                    steps.append(BatchActionStep(index: index, receipt: receipt,
                                                 error: "Text did not match on readback. Observe before continuing.",
                                                 notExecuted: false))
                    break
                }
                steps.append(BatchActionStep(index: index, receipt: receipt, error: nil, notExecuted: false))
            } catch is CancellationError {
                failedIndex = index
                steps.append(BatchActionStep(index: index, receipt: nil,
                                             error: "Action was cancelled while running; its effect may be partial.",
                                             notExecuted: false))
                break
            } catch {
                failedIndex = index
                steps.append(BatchActionStep(index: index, receipt: nil,
                                             error: error.localizedDescription, notExecuted: false))
                break
            }
        }
        if let failedIndex {
            for index in (failedIndex + 1)..<actions.count {
                steps.append(BatchActionStep(index: index, receipt: nil, error: nil, notExecuted: true))
            }
        }
        let autoReleasedMouseButtons = await controller.finishBatch(in: session, batchID: batchID)
        await controller.endBatch(in: session, batchID: batchID)
        var finalFrame: FrameSnapshot?
        var finalFrameWarning: String?
        if includeFinalFrame, failedIndex == nil {
            if steps.last?.receipt != nil {
                let completedAt = DispatchTime.now().uptimeNanoseconds
                    &+ UInt64(finalFrameMinimumRenderDelayMilliseconds) * 1_000_000
                do {
                    finalFrame = try await frameHub.frame(after: completedAt, sessionID: session.id,
                                                          maxLongEdge: 2048, timeoutMilliseconds: 750)
                } catch {
                    finalFrameWarning = "The actions were sent, but the final screenshot could not be captured: \(error.localizedDescription)"
                }
            }
            if finalFrame == nil, finalFrameWarning == nil {
                finalFrameWarning = "The actions succeeded, but no fresh screenshot arrived within 800 ms of the final action. Request a fresh screenshot before deciding whether to retry."
            }
        }
        return BatchActionResult(steps: steps, failedIndex: failedIndex,
                                 autoReleasedMouseButtons: autoReleasedMouseButtons, finalFrame: finalFrame,
                                 finalFrameWarning: finalFrameWarning)
    }
}

public actor NativeInputController: InputController {
    private static let logger = Logger(subsystem: "com.zhangcheng.AgentCUA", category: "PointerRouting")
    private struct HeldMouseButton: Sendable {
        let button: MouseButton
        let point: ScreenPoint
        var destination: WindowEventDestination? = NativeInputController.destination
        let targetPID: pid_t?
        let flags: CGEventFlags
        let pressedModifiers: [KeyModifier]
    }

    private struct HeldKeyState: Sendable {
        let chord: KeyChord
        let targetPID: pid_t?
        var pressedModifiers: [KeyModifier] = []
        var keyDown = false
    }

    private struct PointerResolution: Sendable {
        let frame: FrameSnapshot
        let point: ScreenPoint
    }

    private let sessions: SessionManager
    private let frames: FrameHub
    private let accessibility: AccessibilityReader
    private let actionEvents: ActionEventHub
    /// Set for the duration of one action when the caller asked for a different
    /// delivery mode than the session default.
    @TaskLocal private static var activeDeliveryOverride: DeliveryMode?
    @TaskLocal private static var foregroundPID: pid_t?
    @TaskLocal private static var destination: WindowEventDestination?
    private var foregroundGuard: (@MainActor @Sendable ([ScreenPoint]) throws -> Void)?
    public func setForegroundGuard(_ handler: @escaping @MainActor @Sendable ([ScreenPoint]) throws -> Void) {
        foregroundGuard = handler
    }
    private var foregroundLeaseID: String?
    private var displayFocus: (lease: String, generation: UInt64, pid: pid_t)?
    private var focusCheck: @Sendable (pid_t) -> Bool = { NativeInputController.hasFocus($0) }
    private let permissionCheck: @Sendable () -> Bool
    private let pointerHitOverride: (@Sendable () async throws -> Void)?
    private let pointerMoveOverride: (@Sendable (ScreenPoint) -> Void)?
    private let textChunkWaitOverride: (@Sendable () async -> Void)?
    private let textDispatchOverride: (@Sendable () -> Void)?
    private var localWebFocus: [String: WindowEventDestination] = [:]
    private var heldMouseButtons: [String: [HeldMouseButton]] = [:]
    private var heldKeys: [String: HeldKeyState] = [:]
    private var heldKeyActions: Set<String> = []
    private var activeActionSessions: Set<String> = []
    private var activeBatchIDs: [String: String] = [:]
    private var actionGenerations: [String: UInt64] = [:]
    private var probedPixelTargets: Set<String> = []
    private var lastPointerBySession: [String: ScreenPoint] = [:]
    private var releaseMonitor: Task<Void, Never>?

    public init(sessions: SessionManager, frames: FrameHub, accessibility: AccessibilityReader, actionEvents: ActionEventHub) {
        self.sessions = sessions
        self.frames = frames
        self.accessibility = accessibility
        self.actionEvents = actionEvents
        self.permissionCheck = { AccessibilityReader.isPermissionGranted() }
        self.pointerHitOverride = nil
        self.pointerMoveOverride = nil
        self.textChunkWaitOverride = nil
        self.textDispatchOverride = nil
    }

    // Injectable preparation is internal so the stop race can be tested without
    // granting the test runner desktop access or posting a real mouse event.
    init(sessions: SessionManager, frames: FrameHub, accessibility: AccessibilityReader,
         actionEvents: ActionEventHub, permissionCheck: @escaping @Sendable () -> Bool,
         pointerHitOverride: @escaping @Sendable () async throws -> Void,
         pointerMoveOverride: @escaping @Sendable (ScreenPoint) -> Void,
         textChunkWaitOverride: (@Sendable () async -> Void)? = nil,
         textDispatchOverride: (@Sendable () -> Void)? = nil,
         focusCheck: @escaping @Sendable (pid_t) -> Bool = { NativeInputController.hasFocus($0) }) {
        self.focusCheck = focusCheck
        self.sessions = sessions
        self.frames = frames
        self.accessibility = accessibility
        self.actionEvents = actionEvents
        self.permissionCheck = permissionCheck
        self.pointerHitOverride = pointerHitOverride
        self.pointerMoveOverride = pointerMoveOverride
        self.textChunkWaitOverride = textChunkWaitOverride
        self.textDispatchOverride = textDispatchOverride
    }

    public func beginBatch(in session: AgentSession) async throws -> String? {
        guard activeBatchIDs[session.id] == nil,
              !activeActionSessions.contains(session.id),
              !heldKeyActions.contains(session.id) else {
            throw InputControllerError.actionInProgress
        }
        let batchID = UUID().uuidString
        activeBatchIDs[session.id] = batchID
        return batchID
    }

    public func endBatch(in session: AgentSession, batchID: String?) async {
        guard let batchID, activeBatchIDs[session.id] == batchID else { return }
        activeBatchIDs.removeValue(forKey: session.id)
    }

    public func perform(_ action: ComputerAction, in session: AgentSession) async throws -> ActionReceipt {
        try await perform(action, in: session, batchID: nil)
    }

    public func perform(_ action: ComputerAction, in session: AgentSession, batchID: String?,
                        delivery: DeliveryMode?) async throws -> ActionReceipt {
        guard delivery != .foreground || session.deliveryMode == .foreground else {
            throw InputControllerError.backgroundUnavailable("foreground input requires an explicit foreground session")
        }
        return try await Self.$activeDeliveryOverride.withValue(delivery) {
            try await perform(action, in: session, batchID: batchID)
        }
    }

    public func perform(_ action: ComputerAction, in session: AgentSession, batchID: String?) async throws -> ActionReceipt {
        guard session.target.tabID == nil else { throw BrowserError.wrongSession }
        var pid: pid_t?
        if case .wait = action {
            pid = nil
        } else if case .display = session.target {
            // Whole-display HID has no target window. Keep it bound to the app
            // that owned focus when this lease first used the screen.
            _ = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: true)
            if displayFocus?.lease != session.id || displayFocus?.generation != session.targetGeneration {
                guard let front = NSWorkspace.shared.frontmostApplication else {
                    throw InputControllerError.targetApplicationNotForeground
                }
                displayFocus = (session.id, session.targetGeneration, front.processIdentifier)
            }
            pid = displayFocus?.pid
        } else if (Self.activeDeliveryOverride ?? session.deliveryMode) == .foreground {
            pid = try Self.targetPID(for: session)
        }
        var destination: WindowEventDestination?
        if case .window(let id) = session.target, action.visualKind() != .wait,
           (Self.activeDeliveryOverride ?? session.deliveryMode) == .background,
           let owner = try Self.targetPID(for: session) {
            let bounds = try Self.currentWindowBounds(id)
            var inactive = !Self.hasFocus(owner)
            if !inactive { inactive = !(await accessibility.focusMatches(session.target)) }
            destination = WindowEventDestination(pid: owner, id: id, bounds: bounds, inactive: inactive)
        }
        return try await Self.$foregroundPID.withValue(pid) {
            try await Self.$destination.withValue(destination) {
                try await performGuarded(action, in: session, batchID: batchID)
            }
        }
    }

    private func performGuarded(_ action: ComputerAction, in session: AgentSession, batchID: String?) async throws -> ActionReceipt {
        if let activeBatchID = activeBatchIDs[session.id] {
            guard activeBatchID == batchID else { throw InputControllerError.actionInProgress }
        } else if batchID != nil {
            throw InputControllerError.actionInProgress
        }

        let isMouseRelease: Bool = switch action {
        case .mouseUp, .mouseUpAtCursor: true
        default: false
        }
        let isHeldKeyAction: Bool = if case .holdKey = action { true } else { false }

        guard !activeActionSessions.contains(session.id) else { throw InputControllerError.actionInProgress }
        if isHeldKeyAction {
            guard !heldKeyActions.contains(session.id) else { throw InputControllerError.actionInProgress }
            heldKeyActions.insert(session.id)
        } else if heldKeyActions.contains(session.id), !isMouseRelease {
            throw InputControllerError.actionInProgress
        }
        if !isHeldKeyAction { activeActionSessions.insert(session.id) }
        let actionGeneration = actionGenerations[session.id, default: 0]
        defer {
            if isHeldKeyAction {
                releaseKey(sessionID: session.id)
                heldKeyActions.remove(session.id)
            } else {
                activeActionSessions.remove(session.id)
            }
            pruneActionGenerationIfIdle(sessionID: session.id)
        }

        let actionID = UUID().uuidString
        var dragWarning: String?
        var executedRoute: ActionRoute = .none
        var targetPID: pid_t?
        var sessionAuthorized = false
        do {
            let active = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: true)
            guard active.targetGeneration == session.targetGeneration else { throw FrameHubError.staleFrame }
            sessionAuthorized = true
            try ensureActionCurrent(sessionID: session.id, generation: actionGeneration)
            try ActionPolicy.validate(action)
            if case .wait = action {
                targetPID = nil
            } else if !permissionCheck() {
                throw InputControllerError.permissionMissing
            } else {
                let sessionPID = try Self.targetPID(for: session)
                let mode = Self.activeDeliveryOverride ?? session.deliveryMode
                if let destination = Self.destination, sessionPID != destination.pid {
                    throw InputControllerError.targetWindowUnavailable
                }
                if let held = heldMouseButtons[session.id]?.last,
                   held.targetPID != (mode == .foreground ? nil : sessionPID) {
                    throw InputControllerError.actionInProgress
                }
                if let pid = Self.foregroundPID {
                    let focusKey = session.id + "/" + String(session.targetGeneration)
                    if foregroundLeaseID != focusKey {
                        foregroundLeaseID = focusKey
                        if case .window = session.target {
                            _ = try await accessibility.activateTargetWindow(session.target)
                        }
                    }
                    try await waitForForeground(pid, session: session, generation: actionGeneration)
                }
                targetPID = mode == .foreground ? nil : sessionPID
            }
        } catch {
            if sessionAuthorized { releaseHeldButtonsAfterFailedPointerAction(action, sessionID: session.id) }
            await publishFailedAction(actionID, action: action, in: session)
            throw error
        }

        if case .wait(let milliseconds) = action {
            let startedAt = DispatchTime.now().uptimeNanoseconds
            let event = ActionEvent(actionID: actionID, sessionID: session.id, label: "Wait \(milliseconds) ms",
                                    screenPoint: nil, emittedAtMonotonicNanoseconds: startedAt,
                                    kind: .wait, phase: .started, targetGeneration: session.targetGeneration)
            await actionEvents.publish(event)
            do {
                try await wait(milliseconds, session: session, generation: actionGeneration)
                try ensureActionCurrent(sessionID: session.id, generation: actionGeneration)
                let completedAt = DispatchTime.now().uptimeNanoseconds
                await actionEvents.publish(event.withPhase(.completed, emittedAtMonotonicNanoseconds: completedAt))
                return ActionReceipt(actionID: actionID, targetGeneration: session.targetGeneration,
                                     frameID: nil, resolvedScreenPoint: nil,
                                     completedAtMonotonicNanoseconds: completedAt,
                                     route: .none, dispatch: .none, effect: .notChecked, next: "none")
            } catch {
                await actionEvents.publish(event.withPhase(.failed,
                                                           emittedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds))
                throw error
            }
        }

        var screenPoint: ScreenPoint?
        var frameID: String?
        var sourceFrame: FrameSnapshot?
        var frameAgeMilliseconds: Double?
        var dragPoints: (from: ScreenPoint, to: ScreenPoint)?
        var dragModifiers: [String] = []
        var draggingButton: MouseButton?
        var textDeliveryVerified: Bool?

        // Resolve coordinates and reject stale references before telling the PIP
        // an action is underway. Publish before the native event so the overlay
        // stays in front of the desktop operation rather than trailing it.
        do {
            switch action {
            case .click(let elementRef, _, _, _), .selectText(let elementRef, _, _, _, _),
                 .secondaryAction(let elementRef, _), .typeText(_, let elementRef?, _):
                screenPoint = try await accessibility.point(for: elementRef, sessionID: session.id)
            case .clickAtCursor:
                let pointer = try await resolveCurrentPointer(in: session)
                sourceFrame = pointer.frame
                frameID = pointer.frame.id
                frameAgeMilliseconds = Self.frameAgeMilliseconds(pointer.frame)
                screenPoint = pointer.point
            case .clickPoint(let sourceFrameID, let x, let y, _, _, _):
                frameID = sourceFrameID
                let frame = try await frames.frame(id: sourceFrameID, sessionID: session.id)
                sourceFrame = frame
                frameAgeMilliseconds = Self.frameAgeMilliseconds(frame)
                screenPoint = try CoordinateMapper.screenPoint(pixelX: x, pixelY: y, in: frame)
            case .move(let sourceFrameID, let x, let y, _):
                frameID = sourceFrameID
                let frame = try await frames.frame(id: sourceFrameID, sessionID: session.id)
                sourceFrame = frame
                frameAgeMilliseconds = Self.frameAgeMilliseconds(frame)
                screenPoint = try CoordinateMapper.screenPoint(pixelX: x, pixelY: y, in: frame)
            case .typeText, .pressKey, .holdKey:
                break
            case .scroll(let sourceFrameID, let x, let y, _, _, _, _):
                frameID = sourceFrameID
                let frame = try await frames.frame(id: sourceFrameID, sessionID: session.id)
                sourceFrame = frame
                frameAgeMilliseconds = Self.frameAgeMilliseconds(frame)
                screenPoint = try CoordinateMapper.screenPoint(pixelX: x, pixelY: y, in: frame)
            case .scrollAtCursor:
                let pointer = try await resolveCurrentPointer(in: session)
                sourceFrame = pointer.frame
                frameID = pointer.frame.id
                frameAgeMilliseconds = Self.frameAgeMilliseconds(pointer.frame)
                screenPoint = pointer.point
            case .drag(let sourceFrameID, let fromX, let fromY, let toX, let toY, let modifiers):
                frameID = sourceFrameID
                let frame = try await frames.frame(id: sourceFrameID, sessionID: session.id)
                sourceFrame = frame
                frameAgeMilliseconds = Self.frameAgeMilliseconds(frame)
                let from = try CoordinateMapper.screenPoint(pixelX: fromX, pixelY: fromY, in: frame)
                let to = try CoordinateMapper.screenPoint(pixelX: toX, pixelY: toY, in: frame)
                screenPoint = to
                dragPoints = (from, to)
                dragModifiers = modifiers
            case .mouseDown(let sourceFrameID, let x, let y, _), .mouseUp(let sourceFrameID, let x, let y, _):
                frameID = sourceFrameID
                let frame = try await frames.frame(id: sourceFrameID, sessionID: session.id)
                if !isMouseRelease { sourceFrame = frame }
                frameAgeMilliseconds = Self.frameAgeMilliseconds(frame)
                screenPoint = try CoordinateMapper.screenPoint(pixelX: x, pixelY: y, in: frame)
            case .mouseDownAtCursor, .mouseUpAtCursor:
                let pointer = try await resolveCurrentPointer(in: session)
                if !isMouseRelease { sourceFrame = pointer.frame }
                frameID = pointer.frame.id
                frameAgeMilliseconds = Self.frameAgeMilliseconds(pointer.frame)
                screenPoint = pointer.point
            case .wait:
                break
            }
            if case .display = session.target, (Self.activeDeliveryOverride ?? session.deliveryMode) == .background, pointerHitOverride == nil {
                throw InputControllerError.backgroundUnavailable("a display has no window destination. Select a window or open an explicit foreground session")
            }
            _ = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: true)
            try ensureActionCurrent(sessionID: session.id, generation: actionGeneration)
        } catch {
            releaseHeldButtonsAfterFailedPointerAction(action, sessionID: session.id)
            await publishFailedAction(actionID, action: action, in: session)
            throw error
        }

        if case .move = action,
           let held = heldMouseButtons[session.id]?.last,
           let screenPoint {
            draggingButton = held.button
            dragPoints = (held.point, screenPoint)
        }

        let pointerRegion: ScreenRect?
        if let dragPoints {
            pointerRegion = ScreenRect(x: min(dragPoints.from.x, dragPoints.to.x),
                                       y: min(dragPoints.from.y, dragPoints.to.y),
                                       width: abs(dragPoints.to.x - dragPoints.from.x) + 1,
                                       height: abs(dragPoints.to.y - dragPoints.from.y) + 1)
        } else if let screenPoint {
            pointerRegion = ScreenRect(x: screenPoint.x, y: screenPoint.y, width: 1, height: 1)
        } else {
            pointerRegion = nil
        }
        let pointerCheckPoints: [ScreenPoint]
        if let dragPoints {
            pointerCheckPoints = (0...6).map { step in
                let ratio = Double(step) / 6
                return ScreenPoint(x: dragPoints.from.x + (dragPoints.to.x - dragPoints.from.x) * ratio,
                                   y: dragPoints.from.y + (dragPoints.to.y - dragPoints.from.y) * ratio)
            }
        } else {
            pointerCheckPoints = screenPoint.map { [$0] } ?? []
        }

        let startedAt = DispatchTime.now().uptimeNanoseconds
        let actionEvent = ActionEvent(
            actionID: actionID,
            sessionID: session.id,
            label: Self.label(for: action, draggingButton: draggingButton),
            // Publish the resolved point with the "started" event: the preview can
            // then move the pointer and pulse at dispatch time instead of waiting
            // for the completion round trip, which is what makes the overlay feel
            // like it is following a real cursor.
            screenPoint: screenPoint,
            startScreenPoint: dragPoints?.from,
            emittedAtMonotonicNanoseconds: startedAt,
            kind: action.visualKind(isDragging: draggingButton != nil),
            phase: .started, targetGeneration: session.targetGeneration
        )
        await actionEvents.publish(actionEvent)

        do {
            _ = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: true)
            try ensureActionCurrent(sessionID: session.id, generation: actionGeneration)

            if Self.foregroundPID != nil, !pointerCheckPoints.isEmpty, let foregroundGuard {
                try await foregroundGuard(pointerCheckPoints)
                try ensureActionCurrent(sessionID: session.id, generation: actionGeneration)
            }
            try await ensureTargetInteractive(session, pointerRegion: pointerRegion, points: pointerCheckPoints)
            _ = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: true)
            try ensureActionCurrent(sessionID: session.id, generation: actionGeneration)
            if let sourceFrame, case .window(let windowID) = session.target {
                let current = try Self.currentWindowBounds(windowID)
                try CoordinateMapper.validateWindowGeometry(captured: sourceFrame.logicalBounds, current: current)
            }

            if let dest = Self.destination {
                try CoordinateMapper.validateWindowGeometry(captured: dest.bounds, current: Self.currentWindowBounds(dest.id))
            }
            if [.hold, .drag].contains(actionEvent.kind) || (Self.destination == nil && actionEvent.kind == .click) {
                await accessibility.clearVirtualFocus(sessionID: session.id)
                try ensureActionCurrent(sessionID: session.id, generation: actionGeneration)
            }
            executedRoute = targetPID == nil ? .systemInput : .windowPixel
            var route = Self.destination
            let plainClick: Bool
            switch action {
            case .click(_, let button, let count, let modifiers),
                 .clickPoint(_, _, _, let button, let count, let modifiers),
                 .clickAtCursor(let button, let count, let modifiers):
                plainClick = button == .left && count == 1 && modifiers.isEmpty
            default: plainClick = false
            }
            if let held = heldMouseButtons[session.id]?.last, let original = held.destination {
                route?.webContent = original.webContent
            } else if !plainClick, route?.inactive == true, [.click, .drag, .hold].contains(actionEvent.kind),
                      let point = dragPoints?.from ?? screenPoint {
                let web = await accessibility.isWebContent(at: point, in: session)
                route?.webContent = try await resolvePixelSurface(web, at: point, session: session, generation: actionGeneration)
                try ensureActionCurrent(sessionID: session.id, generation: actionGeneration)
            }
            defer { releaseWebFocusIfIdle(session.id) }
            try await Self.$destination.withValue(route) {
                switch action {
                case .click(_, let button, let clickCount, let modifiers),
                     .clickPoint(_, _, _, let button, let clickCount, let modifiers),
                     .clickAtCursor(let button, let clickCount, let modifiers):
                    guard let point = screenPoint else { throw CoordinateMappingError.pointOutsideFrame }
                    let ref: String? = if case .click(let id, _, _, _) = action { id } else { nil }
                    var handled = false
                    var clickDestination = Self.destination
                    if var dest = clickDestination {
                        if plainClick {
                            let outcome = try await accessibility.classifyAndClick(at: point, elementRef: ref, session: session)
                            if dest.inactive && heldMouseButtons[session.id]?.isEmpty != false {
                                if case .unavailable = outcome.result {
                                    dest.webContent = try await resolvePixelSurface(outcome.webContent, at: point,
                                                                                  session: session, generation: actionGeneration)
                                }
                                clickDestination = dest
                            }
                            switch outcome.result {
                            case .pressed: executedRoute = .windowAXPress; handled = true
                            case .virtualFocus: executedRoute = .windowAXFocus; handled = true
                            case .unavailable: break
                            }
                        } else { await accessibility.clearVirtualFocus(sessionID: session.id) }
                        if !handled {
                            try dest.validate([point])
                            if dest.addsCommand {
                                dragWarning = "Inactive window click carries the Command flag. Verify the result before another action."
                            }
                        }
                    } else if plainClick, let ref {
                        handled = try await accessibility.press(elementRef: ref, sessionID: session.id)
                        if handled { executedRoute = .windowAXPress }
                    }
                    try ensureActionCurrent(sessionID: session.id, generation: actionGeneration)
                    if !handled {
                        try await Self.$destination.withValue(clickDestination) {
                            try await requireFrontmostTargetForPointerInput(session, generation: actionGeneration, pointerRegion: pointerRegion, points: pointerCheckPoints)
                            if button == .left { try await prepareWebFocus(session, generation: actionGeneration) }
                            try Self.click(at: point, button: button, clickCount: clickCount, modifiers: modifiers, targetPID: targetPID)
                        }
                    }
                    lastPointerBySession[session.id] = point
                case .move(_, _, _, let modifiers):
                    if let screenPoint {
                        try await requireFrontmostTargetForPointerInput(session, generation: actionGeneration, pointerRegion: pointerRegion, points: pointerCheckPoints)
                        if let pointerMoveOverride {
                            pointerMoveOverride(screenPoint)
                        } else {
                            try Self.move(to: screenPoint, draggingButton: draggingButton,
                                          modifiers: modifiers, targetPID: targetPID)
                        }
                        lastPointerBySession[session.id] = screenPoint
                        if let draggingButton,
                           var held = heldMouseButtons[session.id],
                           let index = held.lastIndex(where: { $0.button == draggingButton }) {
                            let old = held[index]
                            held[index] = HeldMouseButton(button: old.button, point: screenPoint,
                                                          targetPID: old.targetPID, flags: old.flags,
                                                          pressedModifiers: old.pressedModifiers)
                            heldMouseButtons[session.id] = held
                        }
                    }
                case .selectText(let ref, let text, let prefix, let suffix, let mode):
                    try await accessibility.selectText(elementRef: ref, text: text, prefix: prefix, suffix: suffix,
                                                       mode: mode, session: session)
                    executedRoute = .windowAXSelection
                case .secondaryAction(let ref, let name):
                    try await accessibility.performSecondary(elementRef: ref, action: name, session: session)
                    executedRoute = .windowAXSecondary
                case .typeText(let text, let ref, let replace):
                    if Self.destination != nil || ref != nil || replace {
                        guard case .window = session.target else { throw BackgroundAXError.wrongWindow }
                        guard let verified = try await accessibility.backgroundType(text, elementRef: ref, replace: replace, session: session)
                        else { throw InputControllerError.backgroundUnavailable("select an editable field in this window or pass element_ref") }
                        textDeliveryVerified = verified
                        executedRoute = .windowAXText
                    } else {
                        textDeliveryVerified = try await type(text, session: session, targetPID: targetPID, generation: actionGeneration)
                    }
                    _ = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: true)
                    try ensureActionCurrent(sessionID: session.id, generation: actionGeneration)
                case .pressKey(let chord, let repeatCount):
                    let parsed = try ActionPolicy.parse(chord)
                    if targetPID != nil, await accessibility.hasVirtualFocus(sessionID: session.id) {
                        guard try await accessibility.editVirtualFocus(chord: parsed, repeatCount: repeatCount, session: session)
                        else { throw InputControllerError.backgroundUnavailable("key is unavailable in the selected virtual field") }
                        executedRoute = .windowAXText
                    } else {
                        try await requireKeyboardTarget(session, targetPID: targetPID, generation: actionGeneration)
                        try Self.press(parsed, repeatCount: repeatCount, targetPID: targetPID)
                    }
                case .holdKey(let chord, let milliseconds):
                    try await requireKeyboardTarget(session, targetPID: targetPID, generation: actionGeneration)
                    try await hold(try ActionPolicy.parse(chord), milliseconds: milliseconds, session: session,
                                   targetPID: targetPID, generation: actionGeneration)
                    try ensureActionCurrent(sessionID: session.id, generation: actionGeneration)
                case .scroll(_, _, _, let deltaX, let deltaY, let unit, let modifiers):
                    if let screenPoint {
                        lastPointerBySession[session.id] = screenPoint
                        try await requireFrontmostTargetForPointerInput(session, generation: actionGeneration, pointerRegion: pointerRegion, points: pointerCheckPoints)
                        try Self.scroll(at: screenPoint, deltaX: deltaX, deltaY: deltaY, unit: unit,
                                        modifiers: modifiers, targetPID: targetPID)
                    }
                case .scrollAtCursor(let direction, let amount, let modifiers):
                    if let screenPoint {
                        lastPointerBySession[session.id] = screenPoint
                        let deltas = Self.scrollDeltas(direction: direction, amount: amount)
                        try await requireFrontmostTargetForPointerInput(session, generation: actionGeneration, pointerRegion: pointerRegion, points: pointerCheckPoints)
                        try Self.scroll(at: screenPoint, deltaX: deltas.x, deltaY: deltas.y, unit: .lines,
                                        modifiers: modifiers, targetPID: targetPID)
                    }
                case .drag:
                    if let dragPoints {
                        try await requireFrontmostTargetForPointerInput(session, generation: actionGeneration, pointerRegion: pointerRegion, points: pointerCheckPoints)
                        try await prepareWebFocus(session, generation: actionGeneration)
                        try await drag(from: dragPoints.from, to: dragPoints.to, modifiers: dragModifiers,
                                       session: session, targetPID: targetPID, generation: actionGeneration, actionEvent: actionEvent)
                        if Self.destination?.addsCommand == true {
                            dragWarning = "Drag sent to the inactive window with Command. Verify the drop in the target."
                        }
                    }
                case .mouseDown(_, _, _, let button):
                    guard let screenPoint else { break }
                    try await requireFrontmostTargetForPointerInput(session, generation: actionGeneration, pointerRegion: pointerRegion, points: pointerCheckPoints)
                    guard !(heldMouseButtons[session.id]?.contains(where: { $0.button == button }) ?? false) else {
                        throw InputControllerError.mouseButtonAlreadyDown
                    }
                    lastPointerBySession[session.id] = screenPoint
                    if button == .left { try await prepareWebFocus(session, generation: actionGeneration) }
                    try Self.postMouseDown(at: screenPoint, button: button, targetPID: targetPID)
                    heldMouseButtons[session.id, default: []].append(HeldMouseButton(button: button, point: screenPoint,
                                                                                    targetPID: targetPID, flags: [], pressedModifiers: []))
                    startReleaseMonitorIfNeeded()
                case .mouseUp(_, _, _, let button):
                    guard let screenPoint else { break }
                    try await requireFrontmostTargetForPointerInput(session, generation: actionGeneration, pointerRegion: pointerRegion, points: pointerCheckPoints)
                    lastPointerBySession[session.id] = screenPoint
                    releaseMouseButton(sessionID: session.id, button: button, at: screenPoint, targetPID: targetPID)
                case .mouseDownAtCursor(let button):
                    guard let screenPoint else { break }
                    try await requireFrontmostTargetForPointerInput(session, generation: actionGeneration, pointerRegion: pointerRegion, points: pointerCheckPoints)
                    guard !(heldMouseButtons[session.id]?.contains(where: { $0.button == button }) ?? false) else {
                        throw InputControllerError.mouseButtonAlreadyDown
                    }
                    lastPointerBySession[session.id] = screenPoint
                    if button == .left { try await prepareWebFocus(session, generation: actionGeneration) }
                    try Self.postMouseDown(at: screenPoint, button: button, targetPID: targetPID)
                    heldMouseButtons[session.id, default: []].append(HeldMouseButton(button: button, point: screenPoint,
                                                                                    targetPID: targetPID, flags: [], pressedModifiers: []))
                    startReleaseMonitorIfNeeded()
                case .mouseUpAtCursor(let button):
                    guard let screenPoint else { break }
                    try await requireFrontmostTargetForPointerInput(session, generation: actionGeneration, pointerRegion: pointerRegion, points: pointerCheckPoints)
                    lastPointerBySession[session.id] = screenPoint
                    releaseMouseButton(sessionID: session.id, button: button, at: screenPoint, targetPID: targetPID)
                case .wait:
                    break
                }
            }
            try ensureActionCurrent(sessionID: session.id, generation: actionGeneration)
            if case .holdKey = action {
                releaseKey(sessionID: session.id)
                heldKeyActions.remove(session.id)
            }
            let completedAt = DispatchTime.now().uptimeNanoseconds
            let effect: ActionEffect = switch textDeliveryVerified {
            case true?: .verified
            case false?: .mismatch
            default: .unknown
            }
            await actionEvents.publish(actionEvent.withUpdate(.completed, screenPoint: screenPoint,
                                                              emittedAtMonotonicNanoseconds: completedAt,
                                                              effect: effect))
            return ActionReceipt(actionID: actionID, targetGeneration: session.targetGeneration,
                                 frameID: frameID, resolvedScreenPoint: screenPoint,
                                 frameAgeMilliseconds: frameAgeMilliseconds,
                                 completedAtMonotonicNanoseconds: completedAt,
                                 textDeliveryVerified: textDeliveryVerified,
                                 warning: dragWarning,
                                 route: executedRoute, dispatch: .sent, effect: effect,
                                 reason: effect == .verified ? nil : (effect == .mismatch ? "text_readback_mismatch" : "postcondition_not_evaluated"),
                                 next: effect == .verified ? "none" : "observe")
        } catch {
            if isHeldKeyAction {
                releaseKey(sessionID: session.id)
                heldKeyActions.remove(session.id)
            }
            releaseHeldButtonsAfterFailedPointerAction(action, sessionID: session.id)
            let failedPoint = actionEvent.kind == .drag ? lastPointerBySession[session.id] : nil
            await actionEvents.publish(actionEvent.withUpdate(.phaseForError(error), screenPoint: failedPoint,
                                                              emittedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds))
            throw error
        }
    }

    private func prepareWebFocus(_ session: AgentSession, generation: UInt64) async throws {
        guard let target = Self.destination, target.inactive, target.webContent,
              localWebFocus[session.id] == nil else { return }
        try ensureActionCurrent(sessionID: session.id, generation: generation)
        try target.beginWebFocus()
        localWebFocus[session.id] = target
        try await Task.sleep(for: .milliseconds(18))
        try ensureActionCurrent(sessionID: session.id, generation: generation)
        _ = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: true)
        try ensureActionCurrent(sessionID: session.id, generation: generation)
        try CoordinateMapper.validateWindowGeometry(captured: target.bounds, current: Self.currentWindowBounds(target.id))
    }

    private func releaseWebFocusIfIdle(_ sessionID: String) {
        guard heldMouseButtons[sessionID]?.isEmpty != false else { return }
        localWebFocus.removeValue(forKey: sessionID)?.endWebFocus()
    }

    /// A newly exposed remote web view can still be absent in the first
    /// AX snapshot. Only retry the read, never a press or a pointer event.
    private func resolvePixelSurface(_ web: Bool, at point: ScreenPoint,
                                     session: AgentSession, generation: UInt64) async throws -> Bool {
        try ensureActionCurrent(sessionID: session.id, generation: generation)
        guard probedPixelTargets.insert(session.id).inserted, !web else { return web }
        guard case .window(let id) = session.target else { return web }
        let delay = await accessibility.backgroundHitWarmup.remaining(id, sessionID: session.id)
        if delay > .zero { try await Task.sleep(for: delay) }
        try ensureActionCurrent(sessionID: session.id, generation: generation)
        return await accessibility.isWebContent(at: point, in: session)
    }

    public func releaseAll(for sessionID: String? = nil) {
        let sessionIDs = sessionID.map { [$0] } ?? Array(
            Set(heldMouseButtons.keys)
                .union(heldKeys.keys)
                .union(localWebFocus.keys)
                .union(activeActionSessions)
                .union(heldKeyActions)
                .union(probedPixelTargets)
                .union(lastPointerBySession.keys)
        )
        for id in sessionIDs {
            probedPixelTargets.remove(id)
            lastPointerBySession.removeValue(forKey: id)
            actionGenerations[id, default: 0] &+= 1
            for held in heldMouseButtons.removeValue(forKey: id) ?? [] {
                Self.releasePointer(held, at: held.point)
                Self.releaseModifiers(held.pressedModifiers, startingWith: held.flags, targetPID: held.targetPID)
            }
            releaseWebFocusIfIdle(id)
            releaseKey(sessionID: id)
            heldKeyActions.remove(id)
            pruneActionGenerationIfIdle(sessionID: id)
        }
        if heldMouseButtons.isEmpty && heldKeys.isEmpty {
            releaseMonitor?.cancel()
            releaseMonitor = nil
        }
    }

    public func lastPointerPosition(for sessionID: String) -> ScreenPoint? {
        lastPointerBySession[sessionID]
    }

    public func finishBatch(in session: AgentSession, batchID: String?) async -> [MouseButton] {
        guard let batchID, activeBatchIDs[session.id] == batchID else { return [] }
        let held = heldMouseButtons.removeValue(forKey: session.id) ?? []
        for state in held {
            Self.releasePointer(state, at: state.point)
            Self.releaseModifiers(state.pressedModifiers, startingWith: state.flags, targetPID: state.targetPID)
            await actionEvents.publish(ActionEvent(actionID: UUID().uuidString, sessionID: session.id,
                                                   label: "Mouse released at batch end — \(state.button.rawValue)",
                                                   screenPoint: state.point,
                                                   emittedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                                                   kind: .release, phase: .completed, targetGeneration: session.targetGeneration))
        }
        if heldMouseButtons.isEmpty && heldKeys.isEmpty {
            releaseMonitor?.cancel()
            releaseMonitor = nil
        }
        releaseWebFocusIfIdle(session.id)
        return held.map(\.button)
    }

    private func startReleaseMonitorIfNeeded() {
        guard releaseMonitor == nil else { return }
        releaseMonitor = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self else { return }
                if !(await self.releaseClosedSessionInputs()) { return }
            }
        }
    }

    private func releaseClosedSessionInputs() async -> Bool {
        let active = await sessions.activeSession()
        let activeID = active?.id
        let heldIDs = Set(heldMouseButtons.keys).union(heldKeys.keys)
        for id in heldIDs {
            if id != activeID {
                releaseAll(for: id)
            } else if let active,
                      (heldMouseButtons[id]?.contains(where: { $0.targetPID == nil }) == true ||
                       heldKeys[id].map({ $0.targetPID == nil }) == true),
                      let expected = (try? Self.targetPID(for: active)) ?? displayFocus?.pid,
                      !Self.hasFocus(expected) {
                releaseAll(for: id)
            }
        }
        if heldMouseButtons.isEmpty && heldKeys.isEmpty {
            releaseMonitor = nil
            return false
        }
        return true
    }

    private func releaseKey(sessionID: String) {
        guard let state = heldKeys.removeValue(forKey: sessionID) else { return }
        if state.keyDown,
           let up = CGEvent(keyboardEventSource: nil, virtualKey: state.chord.keyCode, keyDown: false) {
            up.flags = state.chord.flags
            Self.post(up, targetPID: state.targetPID)
        }
        var activeFlags = state.chord.flags
        for modifier in state.pressedModifiers.reversed() {
            activeFlags.subtract(modifier.flag)
            guard let up = CGEvent(keyboardEventSource: nil, virtualKey: modifier.keyCode, keyDown: false) else { continue }
            up.flags = activeFlags
            Self.post(up, targetPID: state.targetPID)
        }
    }

    private static func releasePointer(_ held: HeldMouseButton, at point: ScreenPoint) {
        $destination.withValue(held.destination) {
            postMouseUp(at: point, button: held.button, targetPID: held.targetPID, flags: held.flags)
        }
    }

    private func releaseMouseButton(sessionID: String, button: MouseButton, at point: ScreenPoint,
                                    targetPID: pid_t?, sendIfUntracked: Bool = true) {
        if var held = heldMouseButtons[sessionID], let index = held.lastIndex(where: { $0.button == button }) {
            let state = held.remove(at: index)
            if held.isEmpty { heldMouseButtons.removeValue(forKey: sessionID) }
            else { heldMouseButtons[sessionID] = held }
            Self.releasePointer(state, at: point)
            Self.releaseModifiers(state.pressedModifiers, startingWith: state.flags, targetPID: state.targetPID)
        } else if sendIfUntracked {
            Self.postMouseUp(at: point, button: button, targetPID: targetPID)
        }
        if heldMouseButtons.isEmpty && heldKeys.isEmpty {
            releaseMonitor?.cancel()
            releaseMonitor = nil
        }
    }

    static func buttonsToReleaseAfterFailure(_ action: ComputerAction, held: [MouseButton]) -> [MouseButton] {
        switch action {
        case .move: return held
        case .mouseUp(_, _, _, let button), .mouseUpAtCursor(let button):
            return held.filter { $0 == button }
        default: return []
        }
    }

    private func releaseHeldButtonsAfterFailedPointerAction(_ action: ComputerAction, sessionID: String) {
        defer { releaseWebFocusIfIdle(sessionID) }
        let held = heldMouseButtons[sessionID] ?? []
        let buttons = Self.buttonsToReleaseAfterFailure(action, held: held.map(\.button))
        for button in buttons {
            guard let state = held.last(where: { $0.button == button }) else { continue }
            releaseMouseButton(sessionID: sessionID, button: button, at: state.point,
                               targetPID: state.targetPID, sendIfUntracked: false)
        }
    }

    private static func label(for action: ComputerAction, draggingButton: MouseButton? = nil) -> String {
        switch action {
        case .click(_, let button, let clickCount, _), .clickPoint(_, _, _, let button, let clickCount, _),
             .clickAtCursor(let button, let clickCount, _):
            "Click — \(button.rawValue.capitalized) ×\(clickCount)"
        case .move:
            if let draggingButton { "Drag — \(draggingButton.rawValue.capitalized)" }
            else { "Move pointer" }
        case .selectText: "Select text"
        case .secondaryAction(_, let name): name
        case .typeText(let text, _, _): "Type \(text.count) characters"
        case .pressKey(let chord, let repeatCount): repeatCount > 1 ? "Key \(chord) ×\(repeatCount)" : "Key \(chord)"
        case .holdKey(let chord, let milliseconds): "Hold \(chord) \(milliseconds) ms"
        case .scroll(_, _, _, let deltaX, let deltaY, _, _):
            deltaY < 0 ? "Scroll up" : (deltaY > 0 ? "Scroll down" : (deltaX < 0 ? "Scroll left" : "Scroll right"))
        case .scrollAtCursor(let direction, let amount, _): "Scroll \(direction.rawValue) ×\(amount)"
        case .drag: "Drag"
        case .mouseDown(_, _, _, let button): "Hold mouse — \(button.rawValue)"
        case .mouseUp(_, _, _, let button): "Release mouse — \(button.rawValue)"
        case .mouseDownAtCursor(let button): "Hold mouse — \(button.rawValue)"
        case .mouseUpAtCursor(let button): "Release mouse — \(button.rawValue)"
        case .wait(let milliseconds): "Wait \(milliseconds) ms"
        }
    }

    private func resolveCurrentPointer(in session: AgentSession) async throws -> PointerResolution {
        let frame = try await frames.latestFrame(for: session.id, maxLongEdge: 2560)
        let point: ScreenPoint
        if case .window = session.target {
            point = windowPointer(for: session, in: frame)
        } else {
            guard let location = CGEvent(source: nil)?.location else { throw InputControllerError.eventCreationFailed }
            point = ScreenPoint(x: location.x, y: location.y)
        }
        _ = try CoordinateMapper.pixelPoint(screenPoint: point, in: frame)
        return PointerResolution(frame: frame, point: point)
    }

    func windowPointer(for session: AgentSession, in frame: FrameSnapshot) -> ScreenPoint {
        let b = frame.logicalBounds
        if let point = lastPointerBySession[session.id], b.contains(point) { return point }
        return ScreenPoint(x: b.x + b.width / 2, y: b.y + b.height / 2)
    }

    private func requireKeyboardTarget(_ session: AgentSession, targetPID: pid_t?, generation: UInt64) async throws {
        guard targetPID != nil else { return }
        guard !(await accessibility.hasVirtualFocus(sessionID: session.id)),
              await accessibility.focusMatches(session.target) else {
            throw InputControllerError.backgroundUnavailable("the application's keyboard focus belongs to another window")
        }
        try ensureActionCurrent(sessionID: session.id, generation: generation)
    }

    /// Make sure a session's target can receive the next action without paying
    /// for an accessibility round trip when that is unnecessary.
    ///
    /// Order matters: an application that is already frontmost and reachable
    /// needs nothing, and asking its AX server to raise the window costs a
    /// 250 ms timeout per message — or a two-second retry loop when the server
    /// answers `cannotComplete`, which used to make every click take ~2.4 s and
    /// fail even though the window was clickable.
    private func ensureTargetInteractive(_ session: AgentSession, pointerRegion: ScreenRect?,
                                         points: [ScreenPoint]) async throws {
        guard case .window(let windowID) = session.target else { return }
        // Liveness first: once the window is gone, posting events "succeeds"
        // silently against a dead process and the caller has no way to tell.
        _ = try Self.currentWindowBounds(windowID)
        // Background delivery (the default): events are posted straight to the
        // target process, so neither window order nor frontmost state decides
        // whether they land. Raising or activating the target here would move the
        // user's screen — the exact thing the floating preview exists to avoid.
        guard (Self.activeDeliveryOverride ?? session.deliveryMode) == .foreground else { return }
        try Self.checkForeground()
        guard await accessibility.focusMatches(session.target) else {
            throw InputControllerError.targetApplicationNotForeground
        }
        try await accessibility.requirePointerReachable(session.target, points: points)
    }

    static func hasFocus(_ pid: pid_t) -> Bool {
        NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    private static func checkForeground() throws {
        if let pid = foregroundPID, !hasFocus(pid) { throw InputControllerError.targetApplicationNotForeground }
    }

    private func waitForForeground(_ pid: pid_t, session: AgentSession, generation: UInt64) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        var announced = false
        while true {
            if focusCheck(pid), await accessibility.focusMatches(session.target) { return }
            if !announced {
                announced = true
                await actionEvents.publish(ActionEvent(actionID: UUID().uuidString, sessionID: session.id,
                    label: "Waiting for target window focus", screenPoint: nil,
                    emittedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds, kind: .wait, phase: .started, targetGeneration: session.targetGeneration))
            }
            try ensureActionCurrent(sessionID: session.id, generation: generation)
            let active = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: true)
            guard active.targetGeneration == session.targetGeneration else { throw CancellationError() }
            guard ContinuousClock.now < deadline else { throw InputControllerError.waitingForForeground }
            try await Task.sleep(for: .milliseconds(125))
        }
    }

    private func requireFrontmostTargetForPointerInput(_ session: AgentSession, generation: UInt64,
                                                        pointerRegion: ScreenRect?, points: [ScreenPoint]) async throws {
        if (Self.activeDeliveryOverride ?? session.deliveryMode) == .background {
            if let dest = Self.destination {
                try dest.validate(points)
                try CoordinateMapper.validateWindowGeometry(captured: dest.bounds, current: Self.currentWindowBounds(dest.id))
            }
            // No window is raised and no z-order check applies, but the hit-check
            // hook must still run: it is the verification seam callers (and the
            // regression tests) use to observe that dispatch is gated correctly.
            if let pointerHitOverride { try await pointerHitOverride() }
            try ensureActionCurrent(sessionID: session.id, generation: generation)
            return
        }
        try Self.checkForeground()
        if let pointerHitOverride { try await pointerHitOverride() }
        else { try await accessibility.requirePointerReachable(session.target, points: points) }
        try ensureActionCurrent(sessionID: session.id, generation: generation)
        _ = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: true)
        try ensureActionCurrent(sessionID: session.id, generation: generation)
    }

    private func ensureActionCurrent(sessionID: String, generation: UInt64) throws {
        guard actionGenerations[sessionID, default: 0] == generation else { throw CancellationError() }
    }

    private func pruneActionGenerationIfIdle(sessionID: String) {
        guard !activeActionSessions.contains(sessionID), !heldKeyActions.contains(sessionID) else { return }
        actionGenerations.removeValue(forKey: sessionID)
    }

    private func publishFailedAction(_ actionID: String, action: ComputerAction, in session: AgentSession) async {
        let draggingButton: MouseButton? = if case .move = action { heldMouseButtons[session.id]?.last?.button } else { nil }
        await actionEvents.publish(ActionEvent(
            actionID: actionID,
            sessionID: session.id,
            label: Self.label(for: action, draggingButton: draggingButton),
            screenPoint: nil,
            emittedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
            kind: action.visualKind(isDragging: draggingButton != nil),
            phase: .failed, targetGeneration: session.targetGeneration
        ))
    }

    private func wait(_ milliseconds: Int, session: AgentSession, generation: UInt64) async throws {
        var remaining = milliseconds
        while remaining > 0 {
            let slice = min(remaining, 50)
            try await Task.sleep(for: .milliseconds(slice))
            try ensureActionCurrent(sessionID: session.id, generation: generation)
            _ = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: true)
            try ensureActionCurrent(sessionID: session.id, generation: generation)
            remaining -= slice
        }
    }

    private static func targetPID(for session: AgentSession) throws -> pid_t? {
        guard case .window(let windowID) = session.target else { return nil }
        let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(windowID)) as? [[String: Any]] ?? []
        guard let row = rows.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID }),
              let pid = (row[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value, pid > 0 else {
            throw InputControllerError.targetWindowUnavailable
        }
        return pid
    }

    private static func windowBoundsIfPresent(_ session: AgentSession) throws -> ScreenRect? {
        guard case .window(let windowID) = session.target else { return nil }
        return try? currentWindowBounds(windowID)
    }

    private static func currentWindowBounds(_ windowID: UInt32) throws -> ScreenRect {
        let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(windowID)) as? [[String: Any]] ?? []
        guard let row = rows.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID }),
              let bounds = row[kCGWindowBounds as String] as? [String: NSNumber],
              let x = bounds["X"]?.doubleValue, let y = bounds["Y"]?.doubleValue,
              let width = bounds["Width"]?.doubleValue, let height = bounds["Height"]?.doubleValue else {
            throw InputControllerError.targetWindowUnavailable
        }
        return ScreenRect(x: x, y: y, width: width, height: height)
    }

    private static func frameAgeMilliseconds(_ frame: FrameSnapshot) -> Double {
        let now = DispatchTime.now().uptimeNanoseconds
        let age = now >= frame.capturedAtMonotonicNanoseconds ? now - frame.capturedAtMonotonicNanoseconds : 0
        return Double(age) / 1_000_000
    }

    private static func scrollDeltas(direction: ScrollDirection, amount: Double) -> (x: Double, y: Double) {
        return switch direction {
        case .up: (0, -amount)
        case .down: (0, amount)
        case .left: (-amount, 0)
        case .right: (amount, 0)
        }
    }

    private static func post(_ event: CGEvent, kind: NativeInputEventKind = .keyboard, targetPID: pid_t?) {
        switch NativeInputEventRouter.route(for: kind, targetPID: targetPID) {
        case .system:
            event.post(tap: .cghidEventTap)
        case .process(let processID):
            if kind == .pointer {
                guard let destination, destination.pid == processID else { return }
                destination.stamp(event)
            }
            event.postToPid(processID)
        }
    }

    private static func click(at point: ScreenPoint, button: MouseButton, clickCount: Int, modifiers: [String],
                              targetPID: pid_t?) throws {
        let chord = modifiers.isEmpty ? nil : try ActionPolicy.parse((modifiers + ["a"]).joined(separator: "+"))
        var activeFlags: CGEventFlags = []
        var heldModifiers: [KeyModifier] = []
        defer {
            for modifier in heldModifiers.reversed() {
                activeFlags.subtract(modifier.flag)
                guard let up = CGEvent(keyboardEventSource: nil, virtualKey: modifier.keyCode, keyDown: false) else { continue }
                up.flags = activeFlags
                post(up, targetPID: targetPID)
            }
        }
        for modifier in targetPID == nil ? (chord?.modifierKeys ?? []) : [] {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: modifier.keyCode, keyDown: true) else {
                throw InputControllerError.eventCreationFailed
            }
            activeFlags.insert(modifier.flag)
            down.flags = activeFlags
            try Self.checkForeground()
            post(down, targetPID: targetPID)
            heldModifiers.append(modifier)
            Thread.sleep(forTimeInterval: 0.001)
        }
        if targetPID != nil { activeFlags = chord?.flags ?? [] }
        let (downType, upType, cgButton) = mouseEventTypes(for: button)
        for count in 1...clickCount {
            let location = CGPoint(x: point.x, y: point.y)
            guard let down = CGEvent(mouseEventSource: nil, mouseType: downType, mouseCursorPosition: location, mouseButton: cgButton),
                  let up = CGEvent(mouseEventSource: nil, mouseType: upType, mouseCursorPosition: location, mouseButton: cgButton) else {
                throw InputControllerError.eventCreationFailed
            }
            down.flags = activeFlags
            up.flags = activeFlags
            down.setIntegerValueField(.mouseEventClickState, value: Int64(count))
            up.setIntegerValueField(.mouseEventClickState, value: Int64(count))
            try Self.checkForeground()
            post(down, kind: .pointer, targetPID: targetPID)
            Thread.sleep(forTimeInterval: 0.006)
            post(up, kind: .pointer, targetPID: targetPID)
            if count < clickCount { Thread.sleep(forTimeInterval: 0.03) }
        }
    }

    private static func move(to point: ScreenPoint, draggingButton: MouseButton? = nil,
                             modifiers: [String] = [], targetPID: pid_t?) throws {
        try withModifiers(modifiers, targetPID: targetPID) { flags in
            let type: CGEventType
            let button: CGMouseButton
            switch draggingButton {
            case .left: type = .leftMouseDragged; button = .left
            case .right: type = .rightMouseDragged; button = .right
            case .middle: type = .otherMouseDragged; button = .center
            case nil: type = .mouseMoved; button = .left
            }
            guard let event = CGEvent(mouseEventSource: nil, mouseType: type,
                                      mouseCursorPosition: CGPoint(x: point.x, y: point.y), mouseButton: button) else {
                throw InputControllerError.eventCreationFailed
            }
            event.flags = flags
            try Self.checkForeground()
            post(event, kind: .pointer, targetPID: targetPID)
        }
    }

    private func type(_ text: String, session: AgentSession, targetPID: pid_t?, generation: UInt64) async throws -> Bool? {
        // Verify short typing too: a dropped keystroke is indistinguishable from a
        // delivered one unless the field is read back, and the read is one AX call.
        // The 8-unit threshold that used to guard this left short Chinese/emoji
        // strings unverified, so a covered window reported `sent` for text it
        // never received.
        let expectation = !text.isEmpty && textDispatchOverride == nil
            ? await accessibility.prepareTextVerification(targetPID: targetPID, replacement: text, sessionID: session.id) : nil
        // Key-driven apps may consume only the first character of a multi-character event.
        // One Unicode scalar per event preserves surrogate pairs without adding sleeps.
        let chunks = Self.unicodeChunks(text, maxUTF16Units: 1)
        for (index, chunk) in chunks.enumerated() {
            if index.isMultiple(of: 8) {
                _ = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: true)
                await Task.yield()
            }
            if let textChunkWaitOverride { await textChunkWaitOverride() }
            try ensureActionCurrent(sessionID: session.id, generation: generation)
            if index.isMultiple(of: 8) || textChunkWaitOverride != nil {
                _ = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: true)
                try ensureActionCurrent(sessionID: session.id, generation: generation)
            }
            if let textDispatchOverride {
                textDispatchOverride()
                continue
            }
            var units = chunk
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: false) else {
                throw InputControllerError.eventCreationFailed
            }
            down.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            up.keyboardSetUnicodeString(stringLength: units.count, unicodeString: &units)
            try Self.checkForeground()
            Self.post(down, targetPID: targetPID)
            Self.post(up, targetPID: targetPID)
        }
        guard let expectation else { return nil }
        let window = text.utf16.count >= 64 ? 2_000_000_000 : 600_000_000
        let deadline = DispatchTime.now().uptimeNanoseconds &+ UInt64(window)
        repeat {
            _ = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: true)
            try ensureActionCurrent(sessionID: session.id, generation: generation)
            if await accessibility.textMatches(expectation) {
                try ensureActionCurrent(sessionID: session.id, generation: generation)
                return true
            }
            try await Task.sleep(for: .milliseconds(50))
        } while DispatchTime.now().uptimeNanoseconds < deadline
        // Do not replace a field after a timeout: the user may have edited it.
        return false
    }

    private static func unicodeChunks(_ text: String, maxUTF16Units: Int) -> [[UniChar]] {
        var chunks: [[UniChar]] = []
        var current: [UniChar] = []
        for scalar in text.unicodeScalars {
            let units = Array(String(scalar).utf16)
            if !current.isEmpty, current.count + units.count > maxUTF16Units {
                chunks.append(current)
                current = []
            }
            current.append(contentsOf: units)
        }
        if !current.isEmpty { chunks.append(current) }
        return chunks
    }

    private static func press(_ chord: KeyChord, repeatCount: Int, targetPID: pid_t?) throws {
        var activeFlags: CGEventFlags = []
        var heldModifiers: [KeyModifier] = []
        defer {
            for modifier in heldModifiers.reversed() {
                activeFlags.subtract(modifier.flag)
                guard let up = CGEvent(keyboardEventSource: nil, virtualKey: modifier.keyCode, keyDown: false) else { continue }
                up.flags = activeFlags
                post(up, targetPID: targetPID)
            }
        }
        for modifier in chord.modifierKeys {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: modifier.keyCode, keyDown: true) else {
                throw InputControllerError.eventCreationFailed
            }
            activeFlags.insert(modifier.flag)
            down.flags = activeFlags
            try Self.checkForeground()
            post(down, targetPID: targetPID)
            heldModifiers.append(modifier)
            Thread.sleep(forTimeInterval: 0.001)
        }
        for _ in 0..<repeatCount {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: chord.keyCode, keyDown: true),
                  let up = CGEvent(keyboardEventSource: nil, virtualKey: chord.keyCode, keyDown: false) else {
                throw InputControllerError.eventCreationFailed
            }
            down.flags = chord.flags
            up.flags = chord.flags
            try Self.checkForeground()
            post(down, targetPID: targetPID)
            Thread.sleep(forTimeInterval: 0.001)
            post(up, targetPID: targetPID)
            if repeatCount > 1 { Thread.sleep(forTimeInterval: 0.01) }
        }
    }

    private func hold(_ chord: KeyChord, milliseconds: Int, session: AgentSession, targetPID: pid_t?,
                      generation: UInt64) async throws {
        heldKeys[session.id] = HeldKeyState(chord: chord, targetPID: targetPID)
        startReleaseMonitorIfNeeded()
        var activeFlags: CGEventFlags = []
        for modifier in chord.modifierKeys {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: modifier.keyCode, keyDown: true) else {
                throw InputControllerError.eventCreationFailed
            }
            activeFlags.insert(modifier.flag)
            down.flags = activeFlags
            try Self.checkForeground()
            Self.post(down, targetPID: targetPID)
            if var state = heldKeys[session.id] {
                state.pressedModifiers.append(modifier)
                heldKeys[session.id] = state
            }
        }
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: chord.keyCode, keyDown: true) else {
            throw InputControllerError.eventCreationFailed
        }
        down.flags = chord.flags
        try Self.checkForeground()
        Self.post(down, targetPID: targetPID)
        if var state = heldKeys[session.id] {
            state.keyDown = true
            heldKeys[session.id] = state
        }
        var remaining = milliseconds
        while remaining > 0 {
            try Self.checkForeground()
            let slice = min(remaining, 50)
            try await Task.sleep(for: .milliseconds(slice))
            try ensureActionCurrent(sessionID: session.id, generation: generation)
            _ = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: true)
            try ensureActionCurrent(sessionID: session.id, generation: generation)
            remaining -= slice
        }
    }

    private static func scroll(at point: ScreenPoint, deltaX: Double, deltaY: Double, unit: ScrollUnit,
                               modifiers: [String], targetPID: pid_t?) throws {
        guard abs(deltaX) < Double(Int32.max), abs(deltaY) < Double(Int32.max) else {
            throw InputControllerError.eventCreationFailed
        }
        let cgUnit: CGScrollEventUnit = unit == .lines ? .line : .pixel
        try withModifiers(modifiers, targetPID: targetPID) { flags in
            guard let event = CGEvent(scrollWheelEvent2Source: nil, units: cgUnit, wheelCount: 2,
                                      wheel1: Int32((-deltaY).rounded()), wheel2: Int32(deltaX.rounded()), wheel3: 0) else {
                throw InputControllerError.eventCreationFailed
            }
            event.location = CGPoint(x: point.x, y: point.y)
            event.flags = flags
            try Self.checkForeground()
            post(event, kind: .pointer, targetPID: targetPID)
        }
    }

    private func drag(from: ScreenPoint, to: ScreenPoint, modifiers: [String],
                      session: AgentSession, targetPID: pid_t?, generation: UInt64, actionEvent: ActionEvent) async throws {
        let modifierChord = modifiers.isEmpty ? nil : try ActionPolicy.parse((modifiers + ["a"]).joined(separator: "+"))
        var activeFlags: CGEventFlags = []
        var heldModifiers: [KeyModifier] = []
        var mouseStateRegistered = false
        defer {
            if mouseStateRegistered {
                if let held = heldMouseButtons[session.id]?.last(where: { $0.button == .left }) {
                    releaseMouseButton(sessionID: session.id, button: .left, at: held.point,
                                       targetPID: targetPID, sendIfUntracked: false)
                }
            } else {
                Self.releaseModifiers(heldModifiers, startingWith: activeFlags, targetPID: targetPID)
            }
        }
        for modifier in targetPID == nil ? (modifierChord?.modifierKeys ?? []) : [] {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: modifier.keyCode, keyDown: true) else {
                throw InputControllerError.eventCreationFailed
            }
            activeFlags.insert(modifier.flag)
            down.flags = activeFlags
            try Self.checkForeground()
            Self.post(down, targetPID: targetPID)
            heldModifiers.append(modifier)
        }
        if targetPID != nil { activeFlags = modifierChord?.flags ?? [] }
        try Self.postMouseDown(at: from, button: .left, targetPID: targetPID, flags: activeFlags)
        heldMouseButtons[session.id, default: []].append(HeldMouseButton(button: .left, point: from, targetPID: targetPID,
                                                                        flags: activeFlags, pressedModifiers: heldModifiers))
        lastPointerBySession[session.id] = from
        mouseStateRegistered = true
        startReleaseMonitorIfNeeded()
        await actionEvents.publish(actionEvent.withUpdate(.progress, screenPoint: from,
                                                          emittedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds))
        for step in 1...6 {
            if step.isMultiple(of: 2) {
                _ = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: true)
                try ensureActionCurrent(sessionID: session.id, generation: generation)
            }
            try ensureActionCurrent(sessionID: session.id, generation: generation)
            let ratio = Double(step) / 6
            let point = CGPoint(x: from.x + (to.x - from.x) * ratio, y: from.y + (to.y - from.y) * ratio)
            guard let event = CGEvent(mouseEventSource: nil, mouseType: .leftMouseDragged,
                                      mouseCursorPosition: point, mouseButton: .left) else {
                throw InputControllerError.eventCreationFailed
            }
            event.flags = activeFlags
            try Self.checkForeground()
            Self.post(event, kind: .pointer, targetPID: targetPID)
            let postedPoint = ScreenPoint(x: point.x, y: point.y)
            if var held = heldMouseButtons[session.id],
               let index = held.lastIndex(where: { $0.button == .left }) {
                let old = held[index]
                held[index] = HeldMouseButton(button: old.button, point: postedPoint, targetPID: old.targetPID,
                                              flags: old.flags, pressedModifiers: old.pressedModifiers)
                heldMouseButtons[session.id] = held
            }
            lastPointerBySession[session.id] = postedPoint
            await actionEvents.publish(actionEvent.withUpdate(.progress, screenPoint: postedPoint,
                                                              emittedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds))
            try await Task.sleep(for: .milliseconds(7))
        }
        _ = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: true)
        try ensureActionCurrent(sessionID: session.id, generation: generation)
    }

    private static func withModifiers<T>(_ modifiers: [String], targetPID: pid_t?,
                                         operation: (CGEventFlags) throws -> T) throws -> T {
        let chord = modifiers.isEmpty ? nil : try ActionPolicy.parse((modifiers + ["a"]).joined(separator: "+"))
        var activeFlags: CGEventFlags = []
        var heldModifiers: [KeyModifier] = []
        defer {
            for modifier in heldModifiers.reversed() {
                activeFlags.subtract(modifier.flag)
                guard let up = CGEvent(keyboardEventSource: nil, virtualKey: modifier.keyCode, keyDown: false) else { continue }
                up.flags = activeFlags
                post(up, targetPID: targetPID)
            }
        }
        for modifier in targetPID == nil ? (chord?.modifierKeys ?? []) : [] {
            guard let down = CGEvent(keyboardEventSource: nil, virtualKey: modifier.keyCode, keyDown: true) else {
                throw InputControllerError.eventCreationFailed
            }
            activeFlags.insert(modifier.flag)
            down.flags = activeFlags
            try Self.checkForeground()
            post(down, targetPID: targetPID)
            heldModifiers.append(modifier)
        }
        return try operation(targetPID == nil ? activeFlags : (chord?.flags ?? []))
    }

    private static func releaseModifiers(_ modifiers: [KeyModifier], startingWith flags: CGEventFlags,
                                         targetPID: pid_t?) {
        var activeFlags = flags
        for modifier in modifiers.reversed() {
            activeFlags.subtract(modifier.flag)
            guard let up = CGEvent(keyboardEventSource: nil, virtualKey: modifier.keyCode, keyDown: false) else { continue }
            up.flags = activeFlags
            post(up, targetPID: targetPID)
        }
    }

    private static func mouseEventTypes(for button: MouseButton) -> (CGEventType, CGEventType, CGMouseButton) {
        return switch button {
        case .left: (.leftMouseDown, .leftMouseUp, .left)
        case .right: (.rightMouseDown, .rightMouseUp, .right)
        case .middle: (.otherMouseDown, .otherMouseUp, .center)
        }
    }

    private static func postMouseDown(at point: ScreenPoint, button: MouseButton, targetPID: pid_t?, flags: CGEventFlags = []) throws {
        let (downType, _, cgButton) = mouseEventTypes(for: button)
        guard let event = CGEvent(mouseEventSource: nil, mouseType: downType,
                                  mouseCursorPosition: CGPoint(x: point.x, y: point.y), mouseButton: cgButton) else {
            throw InputControllerError.eventCreationFailed
        }
        event.flags = flags
        try Self.checkForeground()
        post(event, kind: .pointer, targetPID: targetPID)
    }

    private static func postMouseUp(at point: ScreenPoint, button: MouseButton, targetPID: pid_t?, flags: CGEventFlags = []) {
        let (_, upType, cgButton) = mouseEventTypes(for: button)
        guard let event = CGEvent(mouseEventSource: nil, mouseType: upType,
                                  mouseCursorPosition: CGPoint(x: point.x, y: point.y), mouseButton: cgButton) else { return }
        event.flags = flags
        post(event, kind: .pointer, targetPID: targetPID)
    }
}
