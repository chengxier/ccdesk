import Foundation

/// The ID on a preview is private to the source. Only a screenshot read
/// through the active session's FrameHub can authorize a coordinate action.
public struct WindowPreview: Sendable {
    public let target: CaptureTarget
    public let frame: FrameSnapshot

    public init(target: CaptureTarget, frame: FrameSnapshot) {
        self.target = target
        self.frame = frame
    }
}

protocol WindowCaptureSource: ScreenCaptureManaging {
    func setFrameRate(_ framesPerSecond: Int) async
    func isStillAvailable() async -> Bool
}

/// Each selected window owns its stream and a private hub. The input
/// controller and main preview see one generation of one stream at a time.
public actor WindowCapturePool: ScreenCaptureManaging {
    private struct Slot: Sendable {
        let id = UUID().uuidString
        let target: CaptureTarget
        let hub: FrameHub
        let source: any WindowCaptureSource
        var reader: Task<Void, Never>?
        var frame: FrameSnapshot?
        var ready = false
        var lastUsed = ContinuousClock.now

        func close() async {
            reader?.cancel()
            await hub.closeSession(id)
            await source.stop()
        }
    }

    private struct Relay: Sendable {
        let sessionID: String
        let sourceID: String
        let generation = UUID()
    }

    private let frameHub: FrameHub
    private let sessions: SessionManager
    private let makeSource: @Sendable (FrameHub) -> any WindowCaptureSource
    private var slots: [Slot] = []
    private var webProfile: BrowserProfile?
    private var sessionID: String?
    private var relay: Relay?
    private var frameRate = 30
    private var standbyRate: Int { min(4, frameRate) }
    private var maxEdge = 2048
    private var quality = 0.62
    public static let capacity = 5

    public init(frameHub: FrameHub, sessions: SessionManager, performance: PerformanceRecorder = PerformanceRecorder()) {
        self.init(frameHub: frameHub, sessions: sessions) { hub in
            // A failure on a standby stream must not end the desktop lease.
            // The pool observes its private hub and decides what to release.
            ScreenCaptureEngine(frameHub: hub, sessions: SessionManager(), performance: performance)
        }
    }

    init(frameHub: FrameHub, sessions: SessionManager,
         makeSource: @escaping @Sendable (FrameHub) -> any WindowCaptureSource) {
        self.frameHub = frameHub
        self.sessions = sessions
        self.makeSource = makeSource
    }

    public func start(target: CaptureTarget, sessionID: String, framesPerSecond: Int = 30,
                      maxLongEdge: Int = 2048, jpegQuality: Double = 0.62) async throws {
        guard self.sessionID == nil else { throw ScreenCaptureError.alreadyCapturing }
        self.sessionID = sessionID
        frameRate = min(60, max(1, framesPerSecond))
        maxEdge = min(2560, max(320, maxLongEdge))
        quality = jpegQuality
        do {
            try await prepare(target: target, sessionID: sessionID)
            try await activate(target: target, sessionID: sessionID)
        } catch {
            if self.sessionID == sessionID { await stop() }
            throw error
        }
    }

    /// Prepare without touching the selected input target or its frame history.
    /// Keep insertion order stable for the preview strip, even when LRU changes.
    public func prepare(target: CaptureTarget, sessionID: String) async throws {
        guard self.sessionID == sessionID else { throw SessionError.notFound }
        try Task.checkCancellation()
        if let existing = slots.first(where: { $0.target == target }) {
            guard existing.ready else { throw ScreenCaptureError.alreadyCapturing }
            let available = await existing.source.isStillAvailable()
            guard let index = index(of: existing.id) else { throw ScreenCaptureError.targetNotFound }
            if available, let frame = slots[index].frame, Self.isRecent(frame) {
                slots[index].lastUsed = .now
                return
            }
            // A hidden tab is stateful. Never destroy and silently reload it
            // when its renderer is busy producing a fresh frame.
            if target.tabID != nil { throw FrameHubError.noFrame }
            // A minimized or destroyed window can stop producing frames
            // before the delegate reports termination. Never promote a stale
            // thumbnail or attach an old window ID to a new process.
            guard relay?.sourceID != existing.id else { throw ScreenCaptureError.targetNotFound }
            let expired = slots.remove(at: index)
            await expired.close()
            guard available else { throw ScreenCaptureError.targetNotFound }
        }

        guard self.sessionID == sessionID else { throw SessionError.notFound }
        guard !slots.contains(where: { $0.target == target }) else { throw ScreenCaptureError.alreadyCapturing }
        if target.tabID != nil && slots.count >= Self.capacity { throw BrowserError.capacity }
        var evicted: Slot?
        if slots.count >= Self.capacity {
            guard let victim = slots.indices.filter({ slots[$0].ready && slots[$0].id != relay?.sourceID })
                .min(by: { slots[$0].lastUsed < slots[$1].lastUsed }) else {
                throw ScreenCaptureError.alreadyCapturing
            }
            evicted = slots.remove(at: victim)
        }
        let hub = FrameHub(historyLimit: 2)
        let source: any WindowCaptureSource
        if case .browserTab = target {
            let profile = webProfile ?? BrowserProfile()
            webProfile = profile
            source = await BrowserTab(hub: hub, profile: profile)
            guard self.sessionID == sessionID else { throw SessionError.notFound }
        } else {
            source = makeSource(hub)
        }
        let slot = Slot(target: target, hub: hub, source: source)
        let sourceID = slot.id
        let fps = slots.isEmpty ? frameRate : standbyRate
        slots.append(slot)
        await evicted?.close()
        do {
            guard index(of: sourceID) != nil else { throw SessionError.notFound }
            await hub.openSession(sourceID)
            let stream = await hub.frames(sessionID: sourceID)
            guard let index = index(of: sourceID) else { throw SessionError.notFound }
            slots[index].reader = Task { [weak self] in
                for await frame in stream {
                    guard !Task.isCancelled else { return }
                    await self?.receive(frame, sourceID: sourceID)
                }
                if !Task.isCancelled { await self?.sourceEnded(sourceID) }
            }
            try await source.start(target: target, sessionID: sourceID, framesPerSecond: fps,
                                   maxLongEdge: maxEdge, jpegQuality: quality)
            guard let first = try await hub.frame(after: 0, sessionID: sourceID, maxLongEdge: maxEdge,
                                                  timeoutMilliseconds: 1_500) else { throw FrameHubError.noFrame }
            try Task.checkCancellation()
            guard let ready = self.index(of: sourceID) else { throw SessionError.notFound }
            if slots[ready].frame == nil { slots[ready].frame = first }
            slots[ready].ready = true
        } catch {
            if let index = index(of: sourceID) {
                let failed = slots.remove(at: index)
                await failed.close()
            } else {
                // Stop may have arrived before the async source had a stream.
                await slot.close()
            }
            throw error
        }
    }

    func tab(_ id: String, sessionID: String, activeOnly: Bool = true) throws -> BrowserTab {
        guard self.sessionID == sessionID,
              let slot = slots.first(where: { $0.target.tabID == id && $0.ready }),
              (!activeOnly || relay?.sourceID == slot.id),
              let tab = slot.source as? BrowserTab else { throw BrowserError.tabNotFound }
        return tab
    }

    func removeStandbyTab(_ id: String, sessionID: String) async throws {
        guard self.sessionID == sessionID, let i = slots.firstIndex(where: { $0.target.tabID == id }),
              slots[i].id != relay?.sourceID else { throw BrowserError.tabNotFound }
        let tab = slots.remove(at: i)
        await tab.close()
    }

    public func pauseForwarding() async {
        guard let previous = relay else { return }
        relay = nil
        let source = slots.first { $0.id == previous.sourceID }?.source
        await frameHub.detachSource(previous.generation, sessionID: previous.sessionID)
        await source?.setFrameRate(standbyRate)
    }

    public func activate(target: CaptureTarget, sessionID: String) async throws {
        guard self.sessionID == sessionID else { throw SessionError.notFound }
        try Task.checkCancellation()
        if relay != nil { await pauseForwarding() }
        guard let index = slots.firstIndex(where: { $0.target == target && $0.ready }),
              let first = slots[index].frame, Self.isRecent(first) else { throw ScreenCaptureError.targetNotFound }
        let slot = slots[index]
        let next = Relay(sessionID: sessionID, sourceID: slot.id)
        relay = next
        slots[index].lastUsed = .now
        do {
            try await frameHub.attachSource(next.generation, sessionID: sessionID, initial: Self.reissued(first))
            await slot.source.setFrameRate(frameRate)
            // An entire desktop should never keep streaming as a thumbnail
            // once the user has switched to an individual window.
            if let old = slots.firstIndex(where: { candidate in
                if case .display = candidate.target { return candidate.id != slot.id }
                return false
            }) {
                let display = slots.remove(at: old)
                await display.close()
            }
            guard relay?.generation == next.generation else { throw SessionError.notFound }
        } catch {
            if relay?.generation == next.generation { await pauseForwarding() }
            throw error
        }
    }

    public func previews(sessionID: String) async -> [WindowPreview] {
        guard self.sessionID == sessionID else { return [] }
        return slots.compactMap { slot in
            guard slot.ready, let frame = slot.frame else { return nil }
            return WindowPreview(target: slot.target, frame: frame)
        }
    }

    public func captureZoom(from frame: FrameSnapshot, region: ScreenRect) async throws -> ZoomSnapshot {
        guard let current = relay, let index = index(of: current.sourceID) else { throw ZoomSnapshotError.unavailable }
        let source = slots[index].source
        _ = try await frameHub.frame(id: frame.id, sessionID: current.sessionID)
        guard relay?.generation == current.generation else { throw FrameHubError.staleFrame }
        let zoom = try await source.captureZoom(from: frame, region: region)
        guard relay?.generation == current.generation else { throw FrameHubError.staleFrame }
        return zoom
    }

    public func stop() async { await shutDown(endLease: false) }

    private func shutDown(endLease: Bool) async {
        let closing = slots
        let previous = relay
        slots.removeAll()
        webProfile = nil
        sessionID = nil
        relay = nil
        if let previous {
            if endLease {
                // Invalidate input before waiting for native streams to stop.
                await frameHub.closeSession(previous.sessionID)
                await sessions.stopSession(ifMatching: previous.sessionID)
            } else {
                await frameHub.detachSource(previous.generation, sessionID: previous.sessionID)
            }
        }
        await withTaskGroup(of: Void.self) { group in
            for slot in closing { group.addTask { await slot.close() } }
        }
    }

    private func receive(_ frame: FrameSnapshot, sourceID: String) async {
        guard let index = index(of: sourceID) else { return }
        if let prior = slots[index].frame,
           prior.capturedAtMonotonicNanoseconds >= frame.capturedAtMonotonicNanoseconds { return }
        slots[index].frame = frame
        guard let relay, relay.sourceID == sourceID else { return }
        await frameHub.publish(Self.reissued(frame), sessionID: relay.sessionID, generation: relay.generation)
    }

    private func sourceEnded(_ sourceID: String) async {
        guard let index = index(of: sourceID) else { return }
        if relay?.sourceID == sourceID {
            // Never fall through to another application's window.
            await shutDown(endLease: true)
        } else {
            let lost = slots.remove(at: index)
            await lost.close()
        }
    }

    private func index(of sourceID: String) -> Int? { slots.firstIndex { $0.id == sourceID } }

    private static func isRecent(_ frame: FrameSnapshot) -> Bool {
        let now = DispatchTime.now().uptimeNanoseconds
        let stamp = frame.capturedAtMonotonicNanoseconds
        return stamp <= now && now - stamp <= 1_500_000_000
    }

    private static func reissued(_ frame: FrameSnapshot) -> FrameSnapshot {
        FrameSnapshot(capturedAtMonotonicNanoseconds: frame.capturedAtMonotonicNanoseconds,
                      pixelWidth: frame.pixelWidth, pixelHeight: frame.pixelHeight,
                      logicalBounds: frame.logicalBounds, contentRectPixels: frame.contentRectPixels,
                      jpeg: frame.jpeg)
    }
}
