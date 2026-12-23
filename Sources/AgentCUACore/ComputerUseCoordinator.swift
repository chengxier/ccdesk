import CoreGraphics
import Foundation

public enum ComputerUseCoordinatorError: Error, Equatable, LocalizedError, Sendable {
    case operationInProgress

    public var errorDescription: String? { "The desktop session is changing state. Try again in a moment." }
}

public actor ComputerUseCoordinator {
    public let sessions: SessionManager
    public let clients: ClientRegistry
    public let frameHub: FrameHub
    public let accessibility: AccessibilityReader
    public let actionEvents: ActionEventHub
    public let input: NativeInputController
    public let performance: PerformanceRecorder
    private let capture: any ScreenCaptureManaging
    private var transitionInProgress = false
    private var dispatchesInFlight = 0
    private var stopRequestedDuringOpen = false
    /// Last time a tool call touched the active session. Used to reclaim a
    /// lease that a client abandoned mid-task (its transport died, the app was
    /// quit, or the model gave up) without waiting for the 30 minute transport
    /// timeout — an abandoned lease blocks every other agent in the meantime.
    private var lastSessionActivity = ContinuousClock.now
    /// Per-session activity. A single global timestamp let a brand-new session be
    /// reclaimed if the previous one had been idle long enough, which made a
    /// second connection able to steal a live lease.
    private var sessionActivity: [String: ContinuousClock.Instant] = [:]
    private static let idleTakeoverAfter: Duration = .seconds(90)
    var beforeOpenRecordForTesting: (@Sendable () async -> Void)?

    func setBeforeOpenRecordForTesting(_ hook: @escaping @Sendable () async -> Void) {
        beforeOpenRecordForTesting = hook
    }

    public init(
        sessions: SessionManager,
        clients: ClientRegistry,
        frameHub: FrameHub,
        accessibility: AccessibilityReader,
        actionEvents: ActionEventHub,
        capture: any ScreenCaptureManaging,
        performance: PerformanceRecorder = PerformanceRecorder()
    ) {
        self.sessions = sessions
        self.clients = clients
        self.frameHub = frameHub
        self.accessibility = accessibility
        self.actionEvents = actionEvents
        self.capture = capture
        self.performance = performance
        self.input = NativeInputController(sessions: sessions, frames: frameHub,
                                           accessibility: accessibility, actionEvents: actionEvents)
    }

    private func prepareHitTesting(_ target: CaptureTarget, session: AgentSession) async {
        guard session.scope == .control, session.deliveryMode == .background,
              capture is WindowCapturePool, !Task.isCancelled else { return }
        await accessibility.prepareBackgroundHitTesting(for: target, sessionID: session.id)
    }

    public func openSession(client: ClientDescriptor, title: String, target: CaptureTarget,
                            delivery: DeliveryMode = .background,
                            host: HostApplication? = nil) async throws -> AgentSession {
        guard !transitionInProgress else { throw ComputerUseCoordinatorError.operationInProgress }
        if target.tabID != nil {
            guard client.scope == .control else { throw SessionError.controlNotGranted }
            guard delivery == .background, capture is WindowCapturePool else { throw BrowserError.wrongSession }
        }
        let started = DispatchTime.now().uptimeNanoseconds
        transitionInProgress = true
        stopRequestedDuringOpen = false
        defer { transitionInProgress = false }

        await takeOverIdleSessionIfNeeded()
        let session = try await sessions.openSession(
            clientID: client.id,
            clientName: client.name,
            scope: client.scope,
            title: title,
            target: target,
            delivery: delivery,
            host: host
        )
        sessionActivity[session.id] = .now
        do {
            await frameHub.openSession(session.id)
            async let prepare: Void = prepareHitTesting(target, session: session)
            try await capture.start(target: target, sessionID: session.id,
                                    framesPerSecond: 30, maxLongEdge: 2048, jpegQuality: 0.62)
            guard try await frameHub.frame(after: 0, sessionID: session.id, maxLongEdge: 2048,
                                           timeoutMilliseconds: 1_500) != nil else {
                throw FrameHubError.noFrame
            }
            if stopRequestedDuringOpen {
                throw SessionError.notFound
            }
            await prepare
            await beforeOpenRecordForTesting?()
            await record("capture_start", since: started, success: true)
            // Recording crosses an actor boundary. Stop may arrive while that
            // call is suspended, after the earlier stop check has passed.
            if stopRequestedDuringOpen { throw SessionError.notFound }
            // Capture may also fail and independently close the lease after
            // the first frame, while startup is suspended on another actor.
            _ = try await sessions.requireActiveSession(session.id, clientID: client.id, needsControl: false)
            if stopRequestedDuringOpen { throw SessionError.notFound }
            return session
        } catch {
            await capture.stop()
            try? await sessions.closeSession(session.id, clientID: client.id)
            await clearSessionState(session.id)
            await record("capture_start", since: started, success: false)
            throw error
        }
    }

    public func closeSession(sessionID: String, clientID: String) async throws {
        guard !transitionInProgress else { throw ComputerUseCoordinatorError.operationInProgress }
        transitionInProgress = true
        defer { transitionInProgress = false }
        _ = try await sessions.requireActiveSession(sessionID, clientID: clientID, needsControl: false)
        try await sessions.closeSession(sessionID, clientID: clientID)
        await input.releaseAll(for: sessionID)
        await capture.stop()
        await clearSessionState(sessionID)
    }

    /// Only called from a direct click on the live preview. There is no
    /// corresponding remote action or automatic foreground fallback.
    public func revealPreview(_ expected: AgentSession) async throws {
        guard !transitionInProgress else { throw ComputerUseCoordinatorError.operationInProgress }
        dispatchesInFlight += 1
        defer { dispatchesInFlight -= 1 }
        guard await sessions.activeSession() == expected else { throw FrameHubError.staleFrame }
        try await ensureUnchanged(expected)
        switch expected.target {
        case .window:
            try await accessibility.revealWindow(expected.target)
        case .browserTab(let id):
            guard let pool = capture as? WindowCapturePool else { throw BrowserError.wrongSession }
            let tab = try await pool.tab(id, sessionID: expected.id)
            try await ensureUnchanged(expected)
            try await tab.reveal()
        case .display:
            throw AccessibilityReaderError.noApplication
        }
    }

    /// A preview is not an input coordinate frame. Only activate publishes
    /// a frame into the control session, with a new identity on each visit.
    public func windowPreviews(sessionID: String) async -> [WindowPreview] {
        guard let pool = capture as? WindowCapturePool,
              let current = await sessions.activeSession(), current.id == sessionID else { return [] }
        return await pool.previews(sessionID: sessionID)
    }

    public func prepareWindows(_ ids: [UInt32], sessionID: String, clientID: String) async throws -> [WindowPreview] {
        guard let pool = capture as? WindowCapturePool else { throw ScreenCaptureError.targetNotFound }
        guard !transitionInProgress, dispatchesInFlight == 0 else { throw ComputerUseCoordinatorError.operationInProgress }
        transitionInProgress = true
        stopRequestedDuringOpen = false
        defer { transitionInProgress = false }
        let current = try await requireSession(sessionID, clientID: clientID, needsControl: true)
        guard case .window = current.target else { throw ScreenCaptureError.targetNotFound }
        do {
            for id in ids {
                guard !stopRequestedDuringOpen else { throw SessionError.notFound }
                try await pool.prepare(target: .window(id: id), sessionID: sessionID)
                guard !stopRequestedDuringOpen else { throw SessionError.notFound }
                await prepareHitTesting(.window(id: id), session: current)
            }
            let previews = await pool.previews(sessionID: sessionID)
            _ = try await requireSession(sessionID, clientID: clientID)
            guard !stopRequestedDuringOpen else { throw SessionError.notFound }
            return previews
        } catch {
            if stopRequestedDuringOpen { await retire(current) }
            throw error
        }
    }

    private func retire(_ session: AgentSession) async {
        await sessions.stopSession(ifMatching: session.id)
        await input.releaseAll(for: session.id)
        await capture.stop()
        await clearSessionState(session.id)
    }

    public func switchTarget(sessionID: String, clientID: String, target: CaptureTarget,
                             generation: UInt64? = nil, previewOnly: Bool = false) async throws -> AgentSession {
        try await changeTarget(sessionID: sessionID, clientID: clientID, target: target,
                               createTab: false, generation: generation, previewOnly: previewOnly)
    }

    private func changeTarget(sessionID: String, clientID: String, target: CaptureTarget, createTab: Bool,
                              generation: UInt64? = nil, previewOnly: Bool = false) async throws -> AgentSession {
        guard !transitionInProgress, dispatchesInFlight == 0 else { throw ComputerUseCoordinatorError.operationInProgress }
        let started = DispatchTime.now().uptimeNanoseconds
        transitionInProgress = true
        stopRequestedDuringOpen = false
        defer { transitionInProgress = false }
        let previous = try await sessions.requireActiveSession(sessionID, clientID: clientID, needsControl: true)
        let pool = capture as? WindowCapturePool
        if let generation, generation != previous.targetGeneration { throw FrameHubError.staleFrame }
        // Validate the widget selection while the coordinator owns the transition.
        // Never let a delayed thumbnail click start capturing a different window.
        if previewOnly {
            guard generation != nil, previous.deliveryMode == .background,
                  case .window = previous.target, case .window = target,
                  target != previous.target, let pool else { throw FrameHubError.staleFrame }
            let listed = await pool.previews(sessionID: sessionID).contains { $0.target == target }
            guard !stopRequestedDuringOpen else {
                await retire(previous)
                throw SessionError.notFound
            }
            guard listed else { throw FrameHubError.staleFrame }
        }
        guard (previous.target.tabID != nil) == (target.tabID != nil) else { throw BrowserError.wrongSession }
        if let tabID = target.tabID, !createTab {
            guard let pool else { throw BrowserError.wrongSession }
            _ = try await pool.tab(tabID, sessionID: sessionID, activeOnly: false)
        }
        var detached = false
        do {
            // Refusing an invalid new window must not destroy a usable session.
            try await pool?.prepare(target: target, sessionID: sessionID)
            guard !stopRequestedDuringOpen else { throw SessionError.notFound }
            detached = true
            await input.releaseAll(for: sessionID)
            if let pool { await pool.pauseForwarding() } else { await capture.stop() }
            await frameHub.closeSession(sessionID)
            await accessibility.closeSession(sessionID)
            await actionEvents.closeSession(sessionID)
            await frameHub.openSession(sessionID)
            if let pool {
                try await pool.activate(target: target, sessionID: sessionID)
            } else {
                try await capture.start(target: target, sessionID: sessionID,
                                        framesPerSecond: 30, maxLongEdge: 2048, jpegQuality: 0.62)
            }
            guard try await frameHub.frame(after: 0, sessionID: sessionID, maxLongEdge: 2048,
                                           timeoutMilliseconds: 1_500) != nil else { throw FrameHubError.noFrame }
            guard !stopRequestedDuringOpen else { throw SessionError.notFound }
            let session = try await sessions.switchTarget(sessionID, clientID: clientID, target: target)
            sessionActivity[sessionID] = .now
            await record("capture_switch", since: started, success: true)
            _ = try await sessions.requireActiveSession(sessionID, clientID: clientID, needsControl: true)
            guard !stopRequestedDuringOpen else { throw SessionError.notFound }
            return session
        } catch {
            await record("capture_switch", since: started, success: false)
            if detached || stopRequestedDuringOpen { await retire(previous) }
            throw error
        }
    }

    func browser(_ command: BrowserCommand, sessionID: String, clientID: String, tabID: String?,
                 generation: UInt64?) async throws -> JSONValue {
        guard let pool = capture as? WindowCapturePool else { throw BrowserError.wrongSession }
        var current = try await requireSession(sessionID, clientID: clientID, needsControl: true)
        guard let active = current.target.tabID else { throw BrowserError.wrongSession }
        let op = command.operation
        if op != .state && op != .list && op != .open {
            guard generation == current.targetGeneration else { throw FrameHubError.staleFrame }
        }
        if op == .newTab && tabID != active { throw BrowserError.tabNotFound }
        if op == .select || op == .newTab {
            let next = op == .newTab ? UUID().uuidString : tabID
            guard let next else { throw BrowserError.tabNotFound }
            current = try await changeTarget(sessionID: sessionID, clientID: clientID, target: .browserTab(id: next),
                                             createTab: op == .newTab, generation: generation)
        } else if op != .closeTab && op != .list && tabID != nil && tabID != active {
            throw BrowserError.tabNotFound
        }
        guard !transitionInProgress, dispatchesInFlight == 0 else { throw ComputerUseCoordinatorError.operationInProgress }
        dispatchesInFlight += 1
        defer { dispatchesInFlight -= 1 }
        try await ensureUnchanged(current)
        if op == .closeTab {
            guard let tabID else { throw BrowserError.tabNotFound }
            guard tabID != active else { throw BrowserError.lastTab }
            try await pool.removeStandbyTab(tabID, sessionID: sessionID)
        }
        guard let id = current.target.tabID else { throw BrowserError.wrongSession }
        let tab = try await pool.tab(id, sessionID: sessionID)
        let reply = try await tab.operate(command)
        try await ensureUnchanged(current)
        if let kind = reply.visual {
            await actionEvents.publish(ActionEvent(actionID: UUID().uuidString, sessionID: sessionID,
                label: op.rawValue, screenPoint: reply.point,
                emittedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds, kind: kind,
                phase: .completed, targetGeneration: current.targetGeneration))
        }
        let ids = await pool.previews(sessionID: sessionID).compactMap { $0.target.tabID }
        let visible = await tab.isRevealed
        try await ensureUnchanged(current)
        return .object(["session_id":.string(sessionID), "target_generation":.number(Double(current.targetGeneration)),
                        "state":.string("active"), "tab_id":.string(id), "tabs":.array(ids.map(JSONValue.string)),
                        "target_type":.string("browser_tab"), "delivery_mode":.string("background"),
                        "visible":.bool(visible), "page":reply.state])
    }

    public func stopActiveSession() async {
        if transitionInProgress {
            stopRequestedDuringOpen = true
            if let current = await sessions.activeSession() { await input.releaseAll(for: current.id) }
            return
        }
        transitionInProgress = true
        defer { transitionInProgress = false }
        let session = await sessions.activeSession()
        await sessions.stopActiveSession()
        if let session { await input.releaseAll(for: session.id) }
        await capture.stop()
        if let session { await clearSessionState(session.id) }
    }

    public func revokeClient(clientID: String) async throws {
        guard !transitionInProgress else { throw ComputerUseCoordinatorError.operationInProgress }
        transitionInProgress = true
        defer { transitionInProgress = false }
        let active = await sessions.activeSession()
        if active?.clientID == clientID, let active {
            await sessions.closeSessions(for: clientID)
            await input.releaseAll(for: active.id)
            await capture.stop()
            await clearSessionState(active.id)
        }
        try await clients.revoke(clientID: clientID)
    }

    public func requireSession(_ sessionID: String, clientID: String, needsControl: Bool = false) async throws -> AgentSession {
        lastSessionActivity = .now
        sessionActivity[sessionID] = .now
        return try await sessions.requireActiveSession(sessionID, clientID: clientID, needsControl: needsControl)
    }

    /// Reclaim a lease whose owner stopped calling. Only fires when nothing has
    /// touched the session for `idleTakeoverAfter`, so a slow model turn is not
    /// mistaken for an abandoned task.
    private func takeOverIdleSessionIfNeeded() async {
        guard dispatchesInFlight == 0, let active = await sessions.activeSession() else { return }
        guard let last = sessionActivity[active.id],
              last.duration(to: .now) >= Self.idleTakeoverAfter else { return }
        await capture.stop()
        await input.releaseAll(for: active.id)
        try? await sessions.closeSession(active.id, clientID: active.clientID)
        await clearSessionState(active.id)
    }

    private func ensureUnchanged(_ session: AgentSession) async throws {
        let current = try await sessions.requireActiveSession(session.id, clientID: session.clientID, needsControl: false)
        guard !transitionInProgress, current.targetGeneration == session.targetGeneration else {
            throw FrameHubError.staleFrame
        }
    }

    public func screenshot(sessionID: String, clientID: String, maxLongEdge: Int = 2048,
                           afterAction: UInt64? = nil) async throws -> FrameSnapshot {
        guard !transitionInProgress else { throw ComputerUseCoordinatorError.operationInProgress }

        sessionActivity[sessionID] = .now
        let started = DispatchTime.now().uptimeNanoseconds
        do {
            let session = try await sessions.requireActiveSession(sessionID, clientID: clientID, needsControl: false)
            var frame = try await frameHub.latestFrame(for: sessionID, maxLongEdge: maxLongEdge)
            if let afterAction, frame.capturedAtMonotonicNanoseconds <= afterAction,
               let newer = try await frameHub.frame(after: afterAction, sessionID: sessionID,
                                                    maxLongEdge: maxLongEdge, timeoutMilliseconds: 120) {
                frame = newer
            }
            await record("screenshot_read", since: started, success: true)
            try await ensureUnchanged(session)
            return frame
        } catch {
            await record("screenshot_read", since: started, success: false)
            throw error
        }
    }

    public func zoom(sessionID: String, clientID: String, frameID: String, region: ScreenRect) async throws -> ZoomSnapshot {
        guard !transitionInProgress else { throw ComputerUseCoordinatorError.operationInProgress }

        _ = try await sessions.requireActiveSession(sessionID, clientID: clientID, needsControl: false)
        let frame = try await frameHub.frame(id: frameID, sessionID: sessionID)
        return try await capture.captureZoom(from: frame, region: region)
    }

    func previewPointer(for session: AgentSession, frame: FrameSnapshot) async -> ScreenPoint? {
        guard case .window = session.target, let point = await input.lastPointerPosition(for: session.id),
              let pixel = try? CoordinateMapper.pixelPoint(screenPoint: point, in: frame),
              frame.pixelWidth > 0, frame.pixelHeight > 0 else { return nil }
        return ScreenPoint(x: pixel.x / Double(frame.pixelWidth), y: pixel.y / Double(frame.pixelHeight))
    }

    public func cursorPosition(sessionID: String, clientID: String) async throws -> CursorPositionSnapshot {
        guard !transitionInProgress else { throw ComputerUseCoordinatorError.operationInProgress }

        let session = try await sessions.requireActiveSession(sessionID, clientID: clientID, needsControl: false)
        let frame = try await frameHub.latestFrame(for: sessionID, maxLongEdge: 2560)
        let screenPoint: ScreenPoint
        if let id = session.target.tabID {
            guard let pool = capture as? WindowCapturePool else { throw BrowserError.wrongSession }
            screenPoint = try await pool.tab(id, sessionID: sessionID).pointer()
        } else if case .window = session.target {
            screenPoint = await input.windowPointer(for: session, in: frame)
        } else {
            guard let location = CGEvent(source: nil)?.location else { throw InputControllerError.eventCreationFailed }
            screenPoint = ScreenPoint(x: location.x, y: location.y)
        }
        try await ensureUnchanged(session)
        let pixelPoint = try CoordinateMapper.pixelPoint(screenPoint: screenPoint, in: frame)
        return CursorPositionSnapshot(frameID: frame.id, pixelX: pixelPoint.x, pixelY: pixelPoint.y)
    }

    /// What the capture stream is actually delivering, not what it was configured
    /// to deliver. The floating preview consumes this same stream.
    public func previewStats(sessionID: String, clientID: String) async throws -> FrameHub.PublishStats {
        lastSessionActivity = .now
        sessionActivity[sessionID] = .now
        _ = try await sessions.requireActiveSession(sessionID, clientID: clientID, needsControl: false)
        return await frameHub.publishStats(sessionID: sessionID)
    }

    public func accessibilityTree(sessionID: String, clientID: String, maxElements: Int = 160) async throws -> AccessibilitySnapshot {
        guard !transitionInProgress else { throw ComputerUseCoordinatorError.operationInProgress }

        lastSessionActivity = .now
        sessionActivity[sessionID] = .now
        let session = try await sessions.requireActiveSession(sessionID, clientID: clientID, needsControl: false)
        let snapshot = try await accessibility.read(sessionID: sessionID, target: session.target, maxElements: maxElements,
                                                    targetGeneration: session.targetGeneration)
        try await ensureUnchanged(session)
        return snapshot
    }

    public func perform(_ action: ComputerAction, sessionID: String, clientID: String,
                        delivery: DeliveryMode? = nil, expectedGeneration: UInt64? = nil) async throws -> ActionReceipt {
        guard !transitionInProgress else { throw ComputerUseCoordinatorError.operationInProgress }
        dispatchesInFlight += 1
        defer { dispatchesInFlight -= 1 }

        lastSessionActivity = .now
        sessionActivity[sessionID] = .now
        let started = DispatchTime.now().uptimeNanoseconds
        do {
            let session = try await sessions.requireActiveSession(sessionID, clientID: clientID, needsControl: true)
            guard session.target.tabID == nil else { throw BrowserError.wrongSession }
            if let expectedGeneration, session.targetGeneration != expectedGeneration { throw FrameHubError.staleFrame }
            let receipt = try await input.perform(action, in: session, batchID: nil, delivery: delivery)
            await record("input_dispatch", since: started, success: true)
            if let age = receipt.frameAgeMilliseconds {
                await performance.record(PerformanceSample(operation: "frame_age_at_action", elapsedMilliseconds: age, success: true))
            }
            return receipt
        } catch {
            await record("input_dispatch", since: started, success: false)
            throw error
        }
    }

    public func performBatch(
        _ actions: [ComputerAction], sessionID: String, clientID: String, includeFinalFrame: Bool, expectedGeneration: UInt64? = nil,
        deliveries: [DeliveryMode?] = []
    ) async throws -> BatchActionResult {
        guard !transitionInProgress else { throw ComputerUseCoordinatorError.operationInProgress }
        dispatchesInFlight += 1
        defer { dispatchesInFlight -= 1 }

        lastSessionActivity = .now
        sessionActivity[sessionID] = .now
        let started = DispatchTime.now().uptimeNanoseconds
        do {
            let session = try await sessions.requireActiveSession(sessionID, clientID: clientID, needsControl: true)
            guard session.target.tabID == nil else { throw BrowserError.wrongSession }
            if let expectedGeneration, session.targetGeneration != expectedGeneration { throw FrameHubError.staleFrame }
            let result = try await ActionBatchRunner.execute(actions, in: session, using: input,
                                                            frameHub: frameHub, includeFinalFrame: includeFinalFrame,
                                                            deliveries: deliveries)
            await record("batch_dispatch", since: started, success: result.succeeded)
            for age in result.steps.compactMap({ $0.receipt?.frameAgeMilliseconds }) {
                await performance.record(PerformanceSample(operation: "frame_age_at_action", elapsedMilliseconds: age, success: true))
            }
            return result
        } catch {
            await record("batch_dispatch", since: started, success: false)
            throw error
        }
    }

    public func activeSession() async -> AgentSession? { await sessions.activeSession() }
    public func performanceSummaries() async -> [String: LatencySummary] { await performance.summaries() }
    public func resetPerformance() async { await performance.reset() }
    public func listWindows() async throws -> [CaptureWindow] { try await TargetCatalog.windows() }
    public func listDisplays() async throws -> [CaptureDisplay] { try await TargetCatalog.displays() }

    private func clearSessionState(_ sessionID: String) async {
        sessionActivity.removeValue(forKey: sessionID)
        await frameHub.closeSession(sessionID)
        await accessibility.closeSession(sessionID)
        await actionEvents.closeSession(sessionID)
    }

    public func recordMCPCall(_ operation: String, startedAt: UInt64, success: Bool) async {
        await record("mcp.\(operation)", since: startedAt, success: success)
    }

    private func record(_ operation: String, since started: UInt64, success: Bool) async {
        let now = DispatchTime.now().uptimeNanoseconds
        let elapsed = Double(now >= started ? now - started : 0) / 1_000_000
        await performance.record(PerformanceSample(operation: operation, elapsedMilliseconds: elapsed, success: success))
    }
}
