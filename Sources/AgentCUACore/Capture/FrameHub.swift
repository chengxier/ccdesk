import CoreGraphics
import Foundation
import ImageIO

public enum FrameHubError: Error, Equatable, LocalizedError, Sendable {
    case noFrame
    case staleFrame
    case invalidMaxLongEdge
    case invalidFrameWait

    public var errorDescription: String? {
        switch self {
        case .noFrame: "No current frame is available for this session."
        case .staleFrame: "This screenshot is older than 30 seconds or has expired; request a fresh screenshot before acting."
        case .invalidMaxLongEdge: "Image size must be between 320 and 2560 pixels."
        case .invalidFrameWait: "The post-action screenshot wait must be between 1 and 5,000 milliseconds."
        }
    }
}

public actor FrameHub {
    private let historyLimit: Int
    // A target switch reuses the session ID. Bind publishers and pending
    // screenshot waits to one incarnation of that ID, including A → B → A.
    private var generations: [String: UUID] = [:]
    private struct PendingFrame {
        let after: UInt64
        let continuation: CheckedContinuation<Bool, Error>
        let timeout: Task<Void, Never>
    }
    private var pending: [String: [UUID: PendingFrame]] = [:]
    private var latest: [String: FrameSnapshot] = [:]
    private var history: [String: [String: FrameSnapshot]] = [:]
    private var order: [String: [String]] = [:]
    private var resizedFrames: [String: [Int: FrameSnapshot]] = [:]
    private var resizedFrameOrder: [String: [Int]] = [:]
    private var continuations: [String: [UUID: AsyncStream<FrameSnapshot>.Continuation]] = [:]
    /// Capture cadence per session, used to report what the floating preview is
    /// actually receiving rather than what the stream was configured to send.
    private var publishStamps: [String: [UInt64]] = [:]
    private var publishedCounts: [String: Int] = [:]

    public struct PublishStats: Codable, Sendable {
        public let framesTotal: Int
        public let framesPerSecond: Double
        public let lastFrameAgeMilliseconds: Double?
        public let gapMillisecondsP95: Double?
    }

    public func publishStats(sessionID: String, windowMilliseconds: Double = 2000) -> PublishStats {
        let stamps = publishStamps[sessionID] ?? []
        let total = publishedCounts[sessionID] ?? 0
        let now = DispatchTime.now().uptimeNanoseconds
        let lastAge = stamps.last.map { Double(now >= $0 ? now - $0 : 0) / 1_000_000 }
        guard !stamps.isEmpty else {
            return PublishStats(framesTotal: total, framesPerSecond: 0, lastFrameAgeMilliseconds: nil,
                                gapMillisecondsP95: nil)
        }
        let duration = UInt64(min(60_000, max(0, windowMilliseconds)) * 1_000_000)
        let windowStart = now >= duration ? now - duration : 0
        let recent = stamps.filter { $0 >= windowStart }
        let span = recent.count > 1 ? Double(recent.last! - recent[0]) / 1_000_000_000 : 0
        let fps = span > 0 ? Double(recent.count - 1) / span : 0
        let gaps = zip(recent, recent.dropFirst()).map { Double($1 &- $0) / 1_000_000 }.sorted()
        let p95 = gaps.isEmpty ? nil : gaps[min(gaps.count - 1, Int(Double(gaps.count) * 0.95))]
        return PublishStats(framesTotal: total, framesPerSecond: (fps * 10).rounded() / 10,
                            lastFrameAgeMilliseconds: lastAge.map { ($0 * 10).rounded() / 10 },
                            gapMillisecondsP95: p95.map { ($0 * 10).rounded() / 10 })
    }

    public init(historyLimit: Int = 32) {
        self.historyLimit = max(2, historyLimit)
    }

    public func openSession(_ sessionID: String) {
        if generations[sessionID] == nil { generations[sessionID] = UUID() }
    }

    /// Change source and publish its first frame in one hop. Do not keep
    /// frame IDs, cadence measurements or resize caches of the old source.
    func attachSource(_ generation: UUID, sessionID: String, initial: FrameSnapshot) throws {
        guard generations[sessionID] != nil else { throw SessionError.notFound }
        generations[sessionID] = generation
        discardFrames(sessionID)
        publish(initial, sessionID: sessionID, generation: generation)
    }

    func detachSource(_ generation: UUID, sessionID: String) {
        guard generations[sessionID] == generation else { return }
        generations[sessionID] = UUID()
        discardFrames(sessionID)
    }

    public func latestFrame(for sessionID: String, maxLongEdge: Int) throws -> FrameSnapshot {
        guard (320...2560).contains(maxLongEdge) else { throw FrameHubError.invalidMaxLongEdge }
        guard let frame = latest[sessionID] else { throw FrameHubError.noFrame }
        return rememberAndResize(frame, sessionID: sessionID, maxLongEdge: maxLongEdge)
    }

    /// Waits for a frame captured after an input batch completed. Returning an
    /// older frame would make a successful batch look as if the UI never changed.
    public func frame(
        after timestamp: UInt64,
        sessionID: String,
        maxLongEdge: Int,
        timeoutMilliseconds: Int = 750
    ) async throws -> FrameSnapshot? {
        guard (320...2560).contains(maxLongEdge) else { throw FrameHubError.invalidMaxLongEdge }
        guard (1...5_000).contains(timeoutMilliseconds) else { throw FrameHubError.invalidFrameWait }
        guard let generation = generations[sessionID] else { throw SessionError.notFound }
        try Task.checkCancellation()
        if let frame = latest[sessionID], frame.capturedAtMonotonicNanoseconds > timestamp {
            return rememberAndResize(frame, sessionID: sessionID, maxLongEdge: maxLongEdge)
        }
        // Wake on the first eligible publish. Resizing stays on the reader's
        // path, and cancellation, closure and timeout all remove the same ID.
        let id = UUID()
        let signaled: Bool = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard !Task.isCancelled else { continuation.resume(throwing: CancellationError()); return }
                guard generations[sessionID] == generation else {
                    continuation.resume(throwing: SessionError.notFound)
                    return
                }
                if let frame = latest[sessionID], frame.capturedAtMonotonicNanoseconds > timestamp {
                    continuation.resume(returning: true)
                    return
                }
                let timeout = Task { [weak self] in
                    do { try await Task.sleep(for: .milliseconds(timeoutMilliseconds)) }
                    catch { return }
                    await self?.finishWait(id, sessionID: sessionID, result: .success(false))
                }
                pending[sessionID, default: [:]][id] = PendingFrame(
                    after: timestamp, continuation: continuation, timeout: timeout
                )
            }
        } onCancel: {
            Task { await self.finishWait(id, sessionID: sessionID, result: .failure(CancellationError())) }
        }
        try Task.checkCancellation()
        guard generations[sessionID] == generation else { throw SessionError.notFound }
        guard signaled, let frame = latest[sessionID] else { return nil }
        return rememberAndResize(frame, sessionID: sessionID, maxLongEdge: maxLongEdge)
    }

    private func finishWait(_ id: UUID, sessionID: String, result: Result<Bool, Error>) {
        guard let wait = pending[sessionID]?.removeValue(forKey: id) else { return }
        if pending[sessionID]?.isEmpty == true { pending.removeValue(forKey: sessionID) }
        wait.timeout.cancel()
        wait.continuation.resume(with: result)
    }

    public func frame(id: String, sessionID: String) throws -> FrameSnapshot {
        guard let frame = history[sessionID]?[id] else { throw FrameHubError.staleFrame }
        let now = DispatchTime.now().uptimeNanoseconds
        guard now >= frame.capturedAtMonotonicNanoseconds,
              now - frame.capturedAtMonotonicNanoseconds <= 30_000_000_000 else { throw FrameHubError.staleFrame }
        return frame
    }

    public func publish(_ frame: FrameSnapshot, sessionID: String) {
        guard let generation = generations[sessionID] else { return }
        publish(frame, sessionID: sessionID, generation: generation)
    }

    func publish(_ frame: FrameSnapshot, sessionID: String, generation: UUID) {
        // Encoding and relay tasks can complete after a stop or switch.
        guard generations[sessionID] == generation else { return }
        // Sample callbacks create independent Tasks before hopping to this actor.
        // A delayed task must never replace a newer frame or wake consumers with
        // an older image carrying an earlier capture timestamp.
        if let current = latest[sessionID],
           frame.capturedAtMonotonicNanoseconds <= current.capturedAtMonotonicNanoseconds {
            return
        }
        latest[sessionID] = frame
        publishedCounts[sessionID, default: 0] += 1
        var stamps = publishStamps[sessionID] ?? []
        stamps.append(frame.capturedAtMonotonicNanoseconds)
        if stamps.count > 240 { stamps.removeFirst(stamps.count - 240) }
        publishStamps[sessionID] = stamps
        resizedFrames[sessionID] = [:]
        resizedFrameOrder[sessionID] = []
        if let waits = pending[sessionID] {
            for (id, wait) in waits where frame.capturedAtMonotonicNanoseconds > wait.after {
                finishWait(id, sessionID: sessionID, result: .success(true))
            }
        }
        if let activeContinuations = continuations[sessionID] {
            for continuation in activeContinuations.values { continuation.yield(frame) }
        }
    }

    public func frames(sessionID: String) -> AsyncStream<FrameSnapshot> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<FrameSnapshot>.makeStream(bufferingPolicy: .bufferingNewest(1))
        if let frame = latest[sessionID] { continuation.yield(frame) }
        continuations[sessionID, default: [:]][id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id, sessionID: sessionID) }
        }
        return stream
    }

    private func discardFrames(_ sessionID: String) {
        if let waits = pending.removeValue(forKey: sessionID) {
            for wait in waits.values {
                wait.timeout.cancel()
                wait.continuation.resume(throwing: SessionError.notFound)
            }
        }
        publishStamps.removeValue(forKey: sessionID)
        publishedCounts.removeValue(forKey: sessionID)
        latest.removeValue(forKey: sessionID)
        history.removeValue(forKey: sessionID)
        order.removeValue(forKey: sessionID)
        resizedFrames.removeValue(forKey: sessionID)
        resizedFrameOrder.removeValue(forKey: sessionID)
    }

    public func closeSession(_ sessionID: String) {
        generations.removeValue(forKey: sessionID)
        discardFrames(sessionID)
        let activeContinuations = continuations.removeValue(forKey: sessionID).map { Array($0.values) } ?? []
        activeContinuations.forEach { $0.finish() }
    }

    private func removeContinuation(_ id: UUID, sessionID: String) {
        continuations[sessionID]?.removeValue(forKey: id)
        if continuations[sessionID]?.isEmpty == true { continuations.removeValue(forKey: sessionID) }
    }

    private func remember(_ frame: FrameSnapshot, sessionID: String) {
        history[sessionID, default: [:]][frame.id] = frame
        var ids = order[sessionID, default: []].filter { $0 != frame.id }
        ids.append(frame.id)
        while ids.count > historyLimit {
            let expired = ids.removeFirst()
            history[sessionID]?.removeValue(forKey: expired)
        }
        order[sessionID] = ids
    }

    private func rememberAndResize(_ frame: FrameSnapshot, sessionID: String, maxLongEdge: Int) -> FrameSnapshot {
        guard max(frame.pixelWidth, frame.pixelHeight) > maxLongEdge,
              let resized = resizedFrames[sessionID]?[maxLongEdge] ?? Self.resized(frame, maxLongEdge: maxLongEdge) else {
            remember(frame, sessionID: sessionID)
            return frame
        }
        if resizedFrames[sessionID]?[maxLongEdge] == nil {
            resizedFrames[sessionID, default: [:]][maxLongEdge] = resized
            var sizes = resizedFrameOrder[sessionID, default: []].filter { $0 != maxLongEdge }
            sizes.append(maxLongEdge)
            while sizes.count > 4 {
                let oldest = sizes.removeFirst()
                resizedFrames[sessionID]?.removeValue(forKey: oldest)
            }
            resizedFrameOrder[sessionID] = sizes
        }
        remember(resized, sessionID: sessionID)
        return resized
    }

    nonisolated static func resized(_ frame: FrameSnapshot, maxLongEdge: Int) -> FrameSnapshot? {
        guard let source = CGImageSourceCreateWithData(frame.jpeg as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxLongEdge,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output as CFMutableData, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.72] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return nil }
        let scaleX = Double(image.width) / Double(frame.pixelWidth)
        let scaleY = Double(image.height) / Double(frame.pixelHeight)
        let resizedContentRect = frame.contentRectPixels.map {
            ScreenRect(x: $0.x * scaleX, y: $0.y * scaleY,
                       width: $0.width * scaleX, height: $0.height * scaleY)
        }
        return FrameSnapshot(
            capturedAtMonotonicNanoseconds: frame.capturedAtMonotonicNanoseconds,
            pixelWidth: image.width,
            pixelHeight: image.height,
            logicalBounds: frame.logicalBounds,
            contentRectPixels: resizedContentRect,
            jpeg: output as Data
        )
    }
}
