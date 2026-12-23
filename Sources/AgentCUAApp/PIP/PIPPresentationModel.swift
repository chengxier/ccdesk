import AppKit
import AgentCUACore
import Combine
import Foundation
import ImageIO

@MainActor
final class PIPPresentationModel: ObservableObject {
    // A panel move is a delta, never a retained absolute position. New views
    // must not replay a movement that happened before their first layout.
    let dockMovement = PassthroughSubject<CGPoint, Never>()
    private let performance: PerformanceRecorder
    @Published private(set) var session: AgentSession?
    private(set) var frame: FrameSnapshot?
    @Published private(set) var image: NSImage?
    @Published private(set) var contentAspectRatio: CGFloat?
    @Published private(set) var previewUpdatesPerSecond = 0.0
    @Published private(set) var isStreamStale = false
    @Published private(set) var cursorPoint: CGPoint?
    @Published private(set) var desktopPointer: DesktopPointerSample?
    @Published var showsDesktopPointer = UserDefaults.standard.object(forKey: PIPPresentationModel.pointerDefaultsKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(showsDesktopPointer, forKey: Self.pointerDefaultsKey) }
    }
    @Published private(set) var dragStartPoint: CGPoint?
    @Published private(set) var actionLabel = "Waiting for agent action"
    @Published private(set) var actionKind = "idle"
    @Published private(set) var actionPhase: ActionEventPhase = .completed
    @Published private(set) var showsActionPulse = false
    @Published private(set) var showsDragPath = false
    @Published private(set) var lastActionID = UUID().uuidString
    @Published private(set) var cursorGesture: PIPCursorGesture = .idle
    @Published private(set) var cursorMotion: PIPCursorMotion = .init()
    @Published var isCollapsed = false
    @Published var isEnlarged = false
    @Published var baseCardScale: CGFloat = 1
    @Published var snapsToEdges = UserDefaults.standard.object(forKey: "pip.snapToEdges") as? Bool ?? true {
        didSet { UserDefaults.standard.set(snapsToEdges, forKey: "pip.snapToEdges") }
    }
    @Published var corner = PreviewCorner.topRight
    @Published var isOverview = false
    private var recentTargets: [CaptureTarget] = []

    var stackCards: [PreviewWindowCard] {
        guard let session else { return [] }
        let current = session.target
        let fallback = windowCards.first(where: { $0.target == current })
        let front = PreviewWindowCard(target: current, title: targetLabel, image: image ?? fallback?.image,
                                      frameID: frame?.id ?? "", capturedAt: frame?.capturedAtMonotonicNanoseconds ?? 0,
                                      sourceAspect: frame?.previewAspect ?? fallback?.sourceAspect)
        var remaining = windowCards.filter { $0.target != current }
        var result = [front]
        for target in recentTargets {
            if let i = remaining.firstIndex(where: { $0.target == target }) { result.append(remaining.remove(at: i)) }
        }
        return Array((result + remaining).prefix(WindowCapturePool.capacity))
    }

    var stackLayout: PreviewStackLayout {
        let regular = PreviewStackLayout.baseWidth * baseCardScale
        let alternate: CGFloat = regular >= 399.5 ? PreviewStackLayout.baseWidth : 400
        return PreviewStackLayout(aspects: stackCards.map(\.aspect),
                           width: isEnlarged ? alternate : regular,
                           overview: isOverview, corner: corner)
    }
    // Pinning requires a fresh, explicit choice on every lease.
    @Published var isPinned = false
    private static let pointerDefaultsKey = "com.zhangcheng.AgentCUA.showDesktopPointer"

    @Published private(set) var windowCards: [PreviewWindowCard] = []
    @Published private(set) var switchingTarget: CaptureTarget?
    @Published private(set) var switchError: String?
    private var windowNames: [String: String] = [:]
    private var switchErrorTask: Task<Void, Never>?
    private var previewRevision: UInt64 = 0
    var showsWindowStrip: Bool { windowCards.count > 1 }
    var canSwitchTarget: Bool {
        session?.scope == .control && switchingTarget == nil &&
            actionPhase != .started && actionPhase != .progress
    }

    @Published private var targetName: String?
    private var connectionID: UUID?
    private var frameTask: Task<Void, Never>?
    private var actionTask: Task<Void, Never>?
    private var frameFreshnessTask: Task<Void, Never>?
    private var actionPulseTask: Task<Void, Never>?
    private var scootResetTask: Task<Void, Never>?
    private var gestureResetTask: Task<Void, Never>?
    private var currentEvent: ActionEvent?
    private var lastScreenPoint: ScreenPoint?
    private var dragProgressActionID: String?
    private var pendingFrameActions: [(id: String, emittedAt: UInt64)] = []
    private var previousFrameReceiptTime: UInt64?
    private var cadenceStart: UInt64?
    private var cadenceCount = 0

    init(performance: PerformanceRecorder) { self.performance = performance }

    /// The app actually driving the session, resolved from the peer socket.
    /// `session.clientName` is only the pairing label an operator typed.
    var hostLabel: String {
        guard let host = session?.host else { return session?.clientName ?? "" }
        if let name = host.name, !name.isEmpty {
            let key = name.lowercased().filter { $0.isLetter || $0.isNumber }
            return Self.hostDisplayNames[key] ?? name
        }
        return host.bundleID ?? session?.clientName ?? ""
    }

    /// MCP clients identify themselves with technical names ("hermes-agent",
    /// "claude-code"); show the application instead.
    private static let hostDisplayNames: [String: String] = [
        "hermesagent": "Hermes",
        "hermes": "Hermes",
        "claudecode": "Claude Code",
        "ccswitch": "CC Switch",
        "codex": "Codex",
        "chatgpt": "ChatGPT",
        "antigravity": "Antigravity",
        "gemini": "Gemini",
        "deepseekharness": "DeepSeek Harness",
        "dsh": "DeepSeek Harness",
    ]

    var stateLabel: String {
        guard session != nil else { return "IDLE" }
        guard image != nil else { return "CONNECTING" }
        return isStreamStale ? "STALE" : "LIVE"
    }

    var targetLabel: String {
        if let targetName { return targetName }
        guard let session else { return "No active agent session" }
        return session.target.previewLabel
    }

    func connect(
        session: AgentSession,
        targetName: String? = nil,
        frames: AsyncStream<FrameSnapshot>,
        actions: AsyncStream<ActionEvent>
    ) {
        let sameLease = self.session?.id == session.id && self.session?.leaseNonce == session.leaseNonce
        if sameLease, let previous = self.session, previous.targetGeneration > session.targetGeneration { return }
        if sameLease, let previous = self.session?.target, let image,
           let index = windowCards.firstIndex(where: { $0.target == previous }) {
            windowCards[index].image = image
        }
        if sameLease && !windowCards.contains(where: { $0.target == session.target }),
           let prior = self.session, let image, let frame, !prior.target.isDisplay {
            let keep = PreviewWindowCard(target: prior.target, title: targetLabel, image: image,
                                         frameID: frame.id, capturedAt: frame.capturedAtMonotonicNanoseconds, sourceAspect: frame.previewAspect)
            if windowCards.isEmpty { windowCards = [keep] }
        }
        resetConnection(keepingWindows: sameLease)
        recentTargets.removeAll { $0 == session.target }
        recentTargets.insert(session.target, at: 0)
        recentTargets = Array(recentTargets.prefix(WindowCapturePool.capacity))
        isOverview = false
        let connectionID = UUID()
        self.connectionID = connectionID
        self.session = session
        self.targetName = targetName ?? windowNames[session.target.previewLabel]
        if let targetName { windowNames[session.target.previewLabel] = targetName }
        actionLabel = "Waiting for agent action"
        actionKind = "idle"
        cursorGesture = .idle
        cursorMotion = .init()
        currentEvent = nil
        lastScreenPoint = nil
        dragProgressActionID = nil

        frameTask = Task { [weak self] in
            for await frame in frames {
                guard !Task.isCancelled, self?.connectionID == connectionID else { return }
                if let previous = self?.frame,
                   previous.capturedAtMonotonicNanoseconds >= frame.capturedAtMonotonicNanoseconds { continue }
                let decoded = await Task.detached(priority: .userInitiated) {
                    Self.decodeCGImage(frame.jpeg)
                }.value
                guard !Task.isCancelled, self?.connectionID == connectionID else { return }
                guard let decoded else { continue }
                let image = NSImage(cgImage: decoded, size: NSSize(width: decoded.width, height: decoded.height))
                self?.receive(frame: frame, image: image, connectionID: connectionID)
            }
        }
        actionTask = Task { [weak self] in
            for await event in actions {
                guard !Task.isCancelled else { return }
                self?.receive(event: event, connectionID: connectionID)
            }
        }
        frameFreshnessTask = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(nanoseconds: 500_000_000) }
                catch { return }
                guard let self, self.connectionID == connectionID else { return }
                guard let lastFrame = self.previousFrameReceiptTime else { continue }
                let now = DispatchTime.now().uptimeNanoseconds
                if now >= lastFrame, now - lastFrame > 1_500_000_000, !self.isStreamStale {
                    self.isStreamStale = true
                    self.previewUpdatesPerSecond = 0
                }
            }
        }
    }

    func disconnect() {
        resetConnection(keepingWindows: false)
    }

    private func resetConnection(keepingWindows: Bool) {
        connectionID = nil
        previewRevision &+= 1
        frameTask?.cancel()
        actionTask?.cancel()
        frameFreshnessTask?.cancel()
        actionPulseTask?.cancel()
        scootResetTask?.cancel()
        gestureResetTask?.cancel()
        switchErrorTask?.cancel()
        switchErrorTask = nil
        switchingTarget = nil
        switchError = nil
        frameTask = nil
        actionTask = nil
        frameFreshnessTask = nil
        actionPulseTask = nil
        scootResetTask = nil
        gestureResetTask = nil
        if !keepingWindows {
            session = nil
            isPinned = false
            windowCards.removeAll()
            windowNames.removeAll()
            recentTargets = []
            isEnlarged = false
            isCollapsed = false
        }
        targetName = nil
        frame = nil
        image = nil
        contentAspectRatio = nil
        previewUpdatesPerSecond = 0
        isStreamStale = false
        cursorPoint = nil
        desktopPointer = nil
        dragStartPoint = nil
        cursorGesture = .idle
        cursorMotion = .init()
        actionLabel = "Waiting for an agent session"
        actionKind = "idle"
        actionPhase = .completed
        showsActionPulse = false
        showsDragPath = false
        currentEvent = nil
        lastScreenPoint = nil
        dragProgressActionID = nil
        pendingFrameActions.removeAll(keepingCapacity: true)
        previousFrameReceiptTime = nil
        cadenceStart = nil
        cadenceCount = 0
    }

    func updateTargetName(_ name: String?, sessionID: String, generation: UInt64? = nil) {
        guard let session, session.id == sessionID, let name,
              generation == nil || generation == session.targetGeneration else { return }
        targetName = name
        windowNames[session.target.previewLabel] = name
        if let index = windowCards.firstIndex(where: { $0.target == session.target }) {
            windowCards[index].title = name
        }
    }

    func beginTargetSwitch(to target: CaptureTarget) -> AgentSession? {
        guard let session, canSwitchTarget, target != session.target,
              windowCards.contains(where: { $0.target == target }) else { return nil }
        switchErrorTask?.cancel()
        switchingTarget = target
        switchError = nil
        return session
    }

    func targetSwitchFailed(_ error: Error, in previous: AgentSession) {
        guard previous == session, switchingTarget != nil else { return }
        switchingTarget = nil
        previewOpenFailed(error, in: previous)
    }

    func previewOpenFailed(_ error: Error, in previous: AgentSession) {
        guard previous == session else { return }
        switchError = error.localizedDescription
        switchErrorTask?.cancel()
        switchErrorTask = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(4)) } catch { return }
            self?.switchError = nil
        }
    }

    /// Poll the existing capture pool only. No window is opened, raised or
    /// captured on behalf of this strip. Stable order keeps buttons under the
    /// same pointer even if the capture pool reorders entries on selection.
    func updateWindowCards(_ sources: [WindowPreview], for expected: AgentSession) async {
        guard self.session == expected, !Task.isCancelled,
              sources.contains(where: { $0.target == expected.target }) else { return }
        previewRevision &+= 1
        let revision = previewRevision
        let previous = windowCards
        var targets = previous.map(\.target).filter { old in sources.contains { $0.target == old } }
        for source in sources where !targets.contains(source.target) { targets.append(source.target) }
        windowNames = windowNames.filter { item in targets.contains { $0.previewLabel == item.key } }
        guard targets.count > 1 else {
            if !windowCards.isEmpty { windowCards = [] }
            return
        }
        let changed = sources.filter { source in
            source.target != expected.target &&
            !previous.contains(where: { $0.target == source.target && $0.frameID == source.frame.id && $0.image != nil })
        }
        let decoded = await Task.detached(priority: .utility) {
            var results: [String: CGImage] = [:]
            for source in changed {
                results[source.target.previewLabel] = Self.decodeCGImage(source.frame.jpeg, limit: 640)
            }
            return results
        }.value
        guard !Task.isCancelled, self.session == expected, previewRevision == revision else { return }
        windowCards = targets.compactMap { target in
            guard let source = sources.first(where: { $0.target == target }) else { return nil }
            let key = target.previewLabel
            // Keep the last complete picture during promotion. A new frame ID can
            // arrive before the active decoder returns. Never tag the cached image
            // with the newer ID or use it as an input coordinate frame.
            let image = (target == expected.target ? self.image : nil)
                ?? decoded[key].map { NSImage(cgImage: $0, size: .zero) }
            if image == nil, let cached = previous.first(where: { $0.target == target && $0.image != nil }) {
                return cached
            }
            return PreviewWindowCard(target: target, title: windowNames[key] ?? key,
                                     image: image, frameID: source.frame.id,
                                     capturedAt: source.frame.capturedAtMonotonicNanoseconds, sourceAspect: source.frame.previewAspect)
        }
    }

    private func receive(frame newFrame: FrameSnapshot, image newImage: NSImage, connectionID: UUID) {
        guard self.connectionID == connectionID else { return }
        let receivedAt = DispatchTime.now().uptimeNanoseconds
        if let cadenceStart, receivedAt > cadenceStart, !isStreamStale {
            cadenceCount += 1
            let elapsed = Double(receivedAt - cadenceStart) / 1_000_000_000
            if elapsed >= 0.5 {
                previewUpdatesPerSecond = Double(cadenceCount) / elapsed
                self.cadenceStart = receivedAt
                cadenceCount = 0
            }
        } else {
            cadenceStart = receivedAt
            cadenceCount = 0
        }
        previousFrameReceiptTime = receivedAt
        if isStreamStale { isStreamStale = false }
        // Only the geometry matters for re-projecting the pointer; frames arrive
        // at ~20 fps and re-applying the last event on every one of them made
        // `cursorPoint` publish continuously.
        let geometryChanged = newFrame.logicalBounds != frame?.logicalBounds
            || newFrame.contentRectPixels != frame?.contentRectPixels
            || newFrame.pixelWidth != frame?.pixelWidth || newFrame.pixelHeight != frame?.pixelHeight
        frame = newFrame
        image = newImage
        let nextRatio = newImage.size.height > 0 ? newImage.size.width / newImage.size.height : 0
        if nextRatio.isFinite, nextRatio > 0 {
            if let existing = contentAspectRatio {
                if abs(nextRatio - existing) > 0.015 {
                    contentAspectRatio = nextRatio
                }
            } else {
                contentAspectRatio = nextRatio
            }
        }

        let capturedAt = newFrame.capturedAtMonotonicNanoseconds
        let reachedFrame = pendingFrameActions.filter { $0.emittedAt <= capturedAt }
        pendingFrameActions.removeAll { $0.emittedAt <= capturedAt }
        if !reachedFrame.isEmpty {
            let samples = reachedFrame.flatMap { action in
                [
                    PerformanceSample(
                    operation: "action_event_to_frame_capture",
                    elapsedMilliseconds: Double(capturedAt - action.emittedAt) / 1_000_000,
                    success: true
                    ),
                    PerformanceSample(
                        operation: "action_event_to_pip_model_update",
                        elapsedMilliseconds: Double(receivedAt >= action.emittedAt
                                                    ? receivedAt - action.emittedAt : 0) / 1_000_000,
                        success: true
                    ),
                ]
            }
            Task {
                for sample in samples { await performance.record(sample) }
            }
        }
        if geometryChanged, let currentEvent { apply(currentEvent) }
    }

    private func receive(event: ActionEvent, connectionID: UUID) {
        guard self.connectionID == connectionID, event.sessionID == session?.id,
              event.targetGeneration == nil || event.targetGeneration == session?.targetGeneration else { return }
        if let currentEvent, currentEvent.actionID == event.actionID {
            guard event.emittedAtMonotonicNanoseconds >= currentEvent.emittedAtMonotonicNanoseconds else { return }
            if currentEvent.phase.isTerminal {
                guard event.phase == currentEvent.phase, event.effect != currentEvent.effect else { return }
            }
        }
        currentEvent = event
        lastActionID = event.actionID
        actionKind = event.kind.rawValue
        actionPhase = event.phase
        actionPulseTask?.cancel()
        gestureResetTask?.cancel()
        cursorGesture = PIPCursorEffects.classify(event: event)
        if event.phase.isTerminal {
            scheduleGestureReset(for: event.actionID)
        }
        let verdictPrefix: String = switch event.effect {
        case .verified?: "Verified · "
        case .mismatch?: "Unverified · "
        default: ""
        }
        switch event.phase {
        case .started:
            dragProgressActionID = nil
            actionLabel = "In progress · \(event.label)"
            // Feedback belongs to the moment of dispatch. Waiting for .completed
            // adds the input round trip (and, for a batch, every remaining step)
            // before the viewer sees anything happen.
            showsActionPulse = Self.hasActionPulse(event.kind)
            // The drag path still appears only once the pointer actually moves.
            showsDragPath = false
            if Self.hasActionPulse(event.kind) { scheduleActionPulseReset(for: event.actionID) }
            pendingFrameActions.append((event.actionID, event.emittedAtMonotonicNanoseconds))
            if pendingFrameActions.count > 128 {
                pendingFrameActions.removeFirst(pendingFrameActions.count - 128)
            }
        case .progress:
            if event.kind == .drag { dragProgressActionID = event.actionID }
            actionLabel = "In progress · \(event.label)"
            showsActionPulse = false
            showsDragPath = event.kind == .drag
        case .completed:
            let status = verdictPrefix.isEmpty
                ? (event.kind == .wait ? "Done · " : "Sent · ")
                : verdictPrefix
            actionLabel = status + event.label
            showsActionPulse = Self.hasActionPulse(event.kind)
            showsDragPath = event.kind == .drag
            if Self.hasTimedFeedback(event.kind) { scheduleActionPulseReset(for: event.actionID) }
        case .failed, .unconfirmed:
            actionLabel = (event.phase == .unconfirmed ? "Unconfirmed · " : "Failed · ") + event.label
            showsActionPulse = false
            showsDragPath = event.kind == .drag && dragProgressActionID == event.actionID
            if Self.hasTimedFeedback(event.kind) { scheduleActionPulseReset(for: event.actionID) }
        }
        apply(event)
    }

    private func apply(_ event: ActionEvent) {
        if let point = event.screenPoint {
            lastScreenPoint = event.kind == .drag && event.phase == .started ? event.startScreenPoint ?? point : point
        }
        // Compare before assigning: `@Published` fires on every set, even when
        // the value is unchanged, and the panel reacts to each emission.
        let previousCursor = cursorPoint
        let nextCursor = lastScreenPoint.flatMap { Self.normalized($0, in: frame) }
        if nextCursor != cursorPoint {
            let motion = PIPCursorMotion.compute(from: previousCursor, to: nextCursor)
            cursorPoint = nextCursor
            if motion.stretch > 1.005 || abs(motion.tiltRadians) > 0.005 {
                cursorMotion = motion
                scootResetTask?.cancel()
                scootResetTask = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(170)) }
                    catch { return }
                    guard let self else { return }
                    self.cursorMotion = .init()
                }
            }
        }
        let nextDragStart = event.startScreenPoint.flatMap { Self.normalized($0, in: frame) }
        if nextDragStart != dragStartPoint { dragStartPoint = nextDragStart }
        if let session, let lastScreenPoint, let frame, nextCursor != nil,
           frame.logicalBounds.contains(lastScreenPoint), event.screenPoint != nil, event.phase != .failed {
            let next = DesktopPointerSample(sessionID: session.id, generation: session.targetGeneration,
                                            target: session.target, bounds: frame.logicalBounds, point: lastScreenPoint,
                                            emittedAt: event.emittedAtMonotonicNanoseconds, gesture: cursorGesture)
            if desktopPointer != next { desktopPointer = next }
        } else if event.phase == .failed || nextCursor == nil {
            desktopPointer = nil
        }
    }

    private func scheduleGestureReset(for actionID: String) {
        gestureResetTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(1300)) }
            catch { return }
            guard let self, self.lastActionID == actionID else { return }
            if self.actionKind != "hold" {
                self.cursorGesture = .idle
            }
        }
    }

    private func scheduleActionPulseReset(for actionID: String) {
        actionPulseTask = Task { [weak self] in
            do { try await Task.sleep(for: .milliseconds(500)) }
            catch { return }
            guard let self, self.lastActionID == actionID else { return }
            self.showsActionPulse = false
            self.showsDragPath = false
        }
    }

    private static func hasActionPulse(_ kind: ActionVisualKind) -> Bool {
        kind == .click || kind == .release
    }

    private static func hasTimedFeedback(_ kind: ActionVisualKind) -> Bool {
        hasActionPulse(kind) || kind == .drag
    }

    private static func normalized(_ point: ScreenPoint, in frame: FrameSnapshot?) -> CGPoint? {
        // Use exactly the transform used by the screenshot/cursor MCP tools.
        guard let frame, let pixel = try? CoordinateMapper.pixelPoint(screenPoint: point, in: frame),
              pixel.x >= 0, pixel.x < Double(frame.pixelWidth),
              pixel.y >= 0, pixel.y < Double(frame.pixelHeight) else { return nil }
        return CGPoint(x: pixel.x / Double(frame.pixelWidth), y: pixel.y / Double(frame.pixelHeight))
    }

    nonisolated private static func decodeCGImage(_ data: Data, limit: Int? = nil) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        if let limit {
            return CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceShouldCacheImmediately: true,
                kCGImageSourceThumbnailMaxPixelSize: limit
            ] as CFDictionary)
        }
        return CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCacheImmediately: true] as CFDictionary)
    }
}

private extension FrameSnapshot {
    var previewAspect: CGFloat? {
        guard pixelWidth > 0, pixelHeight > 0 else { return nil }
        return CGFloat(pixelWidth) / CGFloat(pixelHeight)
    }
}
