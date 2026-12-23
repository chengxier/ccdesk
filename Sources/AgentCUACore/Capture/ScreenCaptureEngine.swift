import AppKit
import CoreGraphics
import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

public enum ScreenCaptureError: Error, Equatable, LocalizedError, Sendable {
    case permissionMissing
    case targetNotFound
    case noDisplays
    case alreadyCapturing
    case streamFailure(String)

    public var errorDescription: String? {
        switch self {
        case .permissionMissing: "Screen Recording permission is required. Enable it in System Settings, then restart Computer Use."
        case .targetNotFound: "The selected window or display is no longer available."
        case .noDisplays: "macOS did not return an available display."
        case .alreadyCapturing: "A desktop session is already being captured."
        case .streamFailure(let message): "Screen capture failed: \(message)"
        }
    }
}

public enum ScreenCapturePermission {
    public static func isGranted() -> Bool { CGPreflightScreenCaptureAccess() }
    @discardableResult public static func request() -> Bool { CGRequestScreenCaptureAccess() }
}

public protocol ScreenCaptureManaging: Sendable {
    func start(target: CaptureTarget, sessionID: String, framesPerSecond: Int, maxLongEdge: Int, jpegQuality: Double) async throws
    func stop() async
    func captureZoom(from frame: FrameSnapshot, region: ScreenRect) async throws -> ZoomSnapshot
}

public extension ScreenCaptureManaging {
    func captureZoom(from frame: FrameSnapshot, region: ScreenRect) async throws -> ZoomSnapshot {
        try ZoomSnapshot.crop(frame, sourceRegionPixels: region)
    }
}

public actor ScreenCaptureEngine: WindowCaptureSource {
    private var pendingStart: UUID?
    private var streamSize: (width: Int, height: Int) = (1, 1)
    private var windowIdentity: (id: UInt32, pid: pid_t?)?
    private var requestedRate = 0
    private var configuredRate = 0
    private var updatingRate = false
    private var stream: SCStream?
    private var output: CaptureFrameOutput?
    private var activeSessionID: String?
    private var activeFilter: SCContentFilter?
    private var activeNativeScale = 1.0
    private let frameHub: FrameHub
    private let sessions: SessionManager
    private let performance: PerformanceRecorder

    public init(frameHub: FrameHub, sessions: SessionManager, performance: PerformanceRecorder = PerformanceRecorder()) {
        self.frameHub = frameHub
        self.sessions = sessions
        self.performance = performance
    }

    public func start(
        target: CaptureTarget,
        sessionID: String,
        framesPerSecond: Int = 20,
        maxLongEdge: Int = 2048,
        jpegQuality: Double = 0.68
    ) async throws {
        guard stream == nil, pendingStart == nil else { throw ScreenCaptureError.alreadyCapturing }
        guard ScreenCapturePermission.isGranted() else { throw ScreenCaptureError.permissionMissing }
        let request = UUID()
        pendingStart = request
        defer { if pendingStart == request { pendingStart = nil } }
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard pendingStart == request else { throw SessionError.notFound }
        try Task.checkCancellation()
        let selectedFilter: SCContentFilter
        let logicalBounds: ScreenRect
        let targetWindowID: UInt32?
        switch target {
        case .browserTab: throw BrowserError.wrongSession
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id && $0.isOnScreen }) else {
                throw ScreenCaptureError.targetNotFound
            }
            selectedFilter = SCContentFilter(desktopIndependentWindow: window)
            logicalBounds = ScreenRect(x: window.frame.origin.x, y: window.frame.origin.y,
                                       width: window.frame.width, height: window.frame.height)
            targetWindowID = id
            windowIdentity = (id, window.owningApplication?.processID)
        case .display(let id):
            guard let displayID = UInt32(id), let display = content.displays.first(where: { $0.displayID == displayID }) else {
                throw ScreenCaptureError.targetNotFound
            }
            let ownApplications = content.applications.filter { $0.bundleIdentifier == Bundle.main.bundleIdentifier }
            selectedFilter = SCContentFilter(display: display, excludingApplications: ownApplications, exceptingWindows: [])
            logicalBounds = ScreenRect(x: display.frame.origin.x, y: display.frame.origin.y,
                                       width: display.frame.width, height: display.frame.height)
            targetWindowID = nil
            windowIdentity = nil
        }

        let sourceScale: Double
        if #available(macOS 14.0, *) {
            sourceScale = Double(selectedFilter.pointPixelScale)
        } else {
            sourceScale = Self.displayPixelScale(for: logicalBounds, displays: content.displays)
        }
        let nativeScale = sourceScale.isFinite && sourceScale > 0 ? sourceScale : 1
        let scale = CaptureFrameGeometry.outputPointPixelScale(
            logicalBounds: logicalBounds,
            nativePointPixelScale: nativeScale,
            maxLongEdge: maxLongEdge
        )
        streamSize = (max(1, Int((logicalBounds.width * scale).rounded())),
                      max(1, Int((logicalBounds.height * scale).rounded())))
        requestedRate = min(max(framesPerSecond, 1), 60)
        configuredRate = requestedRate
        let config = configuration(rate: configuredRate)

        let frameOutput = CaptureFrameOutput(sessionID: sessionID, logicalBounds: logicalBounds,
                                             windowID: targetWindowID,
                                             fallbackPointPixelScale: scale,
                                             quality: min(max(jpegQuality, 0.25), 0.92), frameHub: frameHub,
                                             performance: performance,
                                             onStreamFailure: { [weak self] failedSessionID in
                                                 Task { await self?.handleStreamFailure(failedSessionID) }
                                             })
        let captureStream = SCStream(filter: selectedFilter, configuration: config, delegate: frameOutput)
        try captureStream.addStreamOutput(frameOutput, type: .screen,
                                          sampleHandlerQueue: DispatchQueue(label: "agentcua.capture.frames", qos: .userInteractive))
        // Delegate failures can arrive while startCapture is suspended. Register
        // ownership first so the failure callback cannot discard an early failure.
        output = frameOutput
        stream = captureStream
        activeSessionID = sessionID
        activeFilter = selectedFilter
        activeNativeScale = nativeScale
        do {
            try await captureStream.startCapture()
        } catch {
            if stream === captureStream {
                await handleStreamFailure(sessionID)
            }
            throw ScreenCaptureError.streamFailure(error.localizedDescription)
        }
        // A delegate failure or stop may have cleared ownership during the await.
        guard stream === captureStream, activeSessionID == sessionID else {
            throw ScreenCaptureError.streamFailure("Capture stopped during startup.")
        }
    }

    private func configuration(rate: Int) -> SCStreamConfiguration {
        let config = SCStreamConfiguration()
        config.width = streamSize.width
        config.height = streamSize.height
        config.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(rate))
        config.queueDepth = 3
        config.showsCursor = false
        config.pixelFormat = kCVPixelFormatType_32BGRA
        config.scalesToFit = true
        if #available(macOS 14.0, *), windowIdentity != nil {
            // AX and CGWindowBounds both exclude the drop shadow. Preserve
            // those coordinates even when part of a window is off the display.
            config.ignoreShadowsSingleWindow = true
            config.ignoreGlobalClipSingleWindow = true
        }
        return config
    }

    func isStillAvailable() -> Bool {
        guard stream != nil, activeSessionID != nil else { return false }
        guard let identity = windowIdentity, let owner = identity.pid else { return true }
        return TargetCatalog.ownerPID(ofWindow: identity.id) == owner
    }

    /// Rate changes do not hold up an already-warm handoff. Serialize SCK
    /// updates and coalesce rapid A → B → A changes to the last requested rate.
    func setFrameRate(_ framesPerSecond: Int) {
        requestedRate = min(max(framesPerSecond, 1), 60)
        guard !updatingRate, configuredRate != requestedRate, stream != nil else { return }
        updatingRate = true
        Task { await applyFrameRate() }
    }

    private func applyFrameRate() async {
        defer { updatingRate = false }
        while let current = stream, configuredRate != requestedRate {
            let next = requestedRate
            do {
                try await current.updateConfiguration(configuration(rate: next))
                guard stream === current else { return }
                configuredRate = next
            } catch {
                // Keep the working stream. A later selection can retry the rate
                // adjustment without disturbing the first frame or input.
                await performance.record(PerformanceSample(operation: "capture_rate_change", elapsedMilliseconds: 0, success: false))
                return
            }
        }
    }

    public func stop() async {
        pendingStart = nil
        guard let activeStream = stream else { return }
        stream = nil
        output = nil
        activeSessionID = nil
        activeFilter = nil
        do { try await activeStream.stopCapture() } catch { }
    }

    public func captureZoom(from frame: FrameSnapshot, region: ScreenRect) async throws -> ZoomSnapshot {
        guard activeSessionID != nil, let filter = activeFilter else {
            throw ZoomSnapshotError.unavailable
        }
        let logicalBounds = frame.logicalBounds
        let crop = try Self.cropRect(region, in: frame, logicalBounds: logicalBounds)
        guard #available(macOS 14.0, *) else {
            return try ZoomSnapshot.crop(frame, sourceRegionPixels: region)
        }
        let nativeWidth = max(1, Int((logicalBounds.width * activeNativeScale).rounded()))
        let nativeHeight = max(1, Int((logicalBounds.height * activeNativeScale).rounded()))
        let capScale = min(1, 8192 / Double(max(nativeWidth, nativeHeight)))
        let outputWidth = max(1, Int((Double(nativeWidth) * capScale).rounded()))
        let outputHeight = max(1, Int((Double(nativeHeight) * capScale).rounded()))
        let configuration = SCStreamConfiguration()
        configuration.width = outputWidth
        configuration.height = outputHeight
        configuration.showsCursor = false
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.scalesToFit = true
        if windowIdentity != nil {
            configuration.ignoreShadowsSingleWindow = true
            configuration.ignoreGlobalClipSingleWindow = true
        }
        let captureMode = (outputWidth == nativeWidth && outputHeight == nativeHeight)
            ? "native_single_frame" : "high_resolution_capped"
        return try await withCheckedThrowingContinuation { continuation in
            SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration) { image, error in
                if let error {
                    continuation.resume(throwing: ScreenCaptureError.streamFailure(error.localizedDescription))
                    return
                }
                guard let image else {
                    continuation.resume(throwing: ZoomSnapshotError.encodingFailed)
                    return
                }
                let pixelCrop = CGRect(x: crop.minX * Double(image.width), y: crop.minY * Double(image.height),
                                       width: crop.width * Double(image.width), height: crop.height * Double(image.height))
                guard let snapshot = try? ZoomSnapshot.crop(image, sourceFrameID: frame.id,
                                                            sourceRegionPixels: region, cropRect: pixelCrop,
                                                            captureMode: captureMode) else {
                    continuation.resume(throwing: ZoomSnapshotError.encodingFailed)
                    return
                }
                continuation.resume(returning: snapshot)
            }
        }
    }

    private func handleStreamFailure(_ sessionID: String) async {
        guard activeSessionID == sessionID else { return }
        activeSessionID = nil
        output = nil
        activeFilter = nil
        let failedStream = stream
        stream = nil
        await frameHub.closeSession(sessionID)
        if let failedStream { try? await failedStream.stopCapture() }
        await sessions.stopSession(ifMatching: sessionID)
    }

    private static func displayPixelScale(for bounds: ScreenRect, displays: [SCDisplay]) -> Double {
        let target = CGRect(x: bounds.x, y: bounds.y, width: bounds.width, height: bounds.height)
        guard let display = displays.max(by: { overlapArea($0.frame, target) < overlapArea($1.frame, target) }),
              overlapArea(display.frame, target) > 0 else { return 1 }
        let horizontalScale = Double(CGDisplayPixelsWide(display.displayID)) / Double(max(display.width, 1))
        let verticalScale = Double(CGDisplayPixelsHigh(display.displayID)) / Double(max(display.height, 1))
        let scale = min(horizontalScale, verticalScale)
        return scale.isFinite && scale > 0 ? scale : 1
    }

    private static func cropRect(_ region: ScreenRect, in frame: FrameSnapshot,
                                 logicalBounds: ScreenRect) throws -> CGRect {
        guard [region.x, region.y, region.width, region.height].allSatisfy(\.isFinite),
              region.x >= 0, region.y >= 0, region.width >= 1, region.height >= 1,
              region.x + region.width <= Double(frame.pixelWidth),
              region.y + region.height <= Double(frame.pixelHeight) else {
            throw ZoomSnapshotError.invalidRegion
        }
        let leftTop = try CoordinateMapper.screenPoint(pixelX: region.x, pixelY: region.y, in: frame)
        let rightBottom = try CoordinateMapper.screenPoint(pixelX: region.x + region.width - 0.001,
                                                           pixelY: region.y + region.height - 0.001, in: frame)
        guard logicalBounds.width > 0, logicalBounds.height > 0 else { throw ZoomSnapshotError.invalidRegion }
        let minX = (leftTop.x - logicalBounds.x) / logicalBounds.width
        let minY = (leftTop.y - logicalBounds.y) / logicalBounds.height
        let maxX = (rightBottom.x - logicalBounds.x) / logicalBounds.width
        let maxY = (rightBottom.y - logicalBounds.y) / logicalBounds.height
        guard [minX, minY, maxX, maxY].allSatisfy(\.isFinite), minX >= 0, minY >= 0,
              maxX <= 1, maxY <= 1, maxX > minX, maxY > minY else {
            throw ZoomSnapshotError.invalidRegion
        }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }

    private static func overlapArea(_ lhs: CGRect, _ rhs: CGRect) -> Double {
        let intersection = lhs.intersection(rhs)
        guard !intersection.isNull, !intersection.isEmpty else { return 0 }
        return Double(intersection.width * intersection.height)
    }
}

enum CaptureFrameGeometry {
    static func outputPointPixelScale(logicalBounds: ScreenRect, nativePointPixelScale: Double,
                                      maxLongEdge: Int) -> Double {
        let nativeScale = nativePointPixelScale.isFinite && nativePointPixelScale > 0
            ? nativePointPixelScale : 1
        let outputLimit = Double(min(max(maxLongEdge, 320), 2560))
        let logicalLongEdge = max(logicalBounds.width, logicalBounds.height)
        return min(nativeScale, outputLimit / max(logicalLongEdge, 1))
    }

    /// After a resize, a window can be letterboxed in its original output
    /// surface. Prefer SCK's content offset when it fits. If metadata is absent
    /// or describes native pixels outside a downscaled buffer, reconstruct the
    /// centered aspect-fit rectangle using that buffer's actual dimensions.
    static func surfaceContentRect(reported: ScreenRect?, bounds: ScreenRect,
                                   width: Int, height: Int) -> ScreenRect? {
        guard width > 0, height > 0, bounds.width > 0, bounds.height > 0,
              bounds.width.isFinite, bounds.height.isFinite else { return nil }
        let w = Double(width), h = Double(height)
        if let r = reported, r.width > 0, r.height > 0, r.x >= -1, r.y >= -1,
           r.x + r.width <= w + 1, r.y + r.height <= h + 1 {
            let left = max(0, r.x), top = max(0, r.y)
            let right = min(w, r.x + r.width), bottom = min(h, r.y + r.height)
            if left < right, top < bottom {
                return ScreenRect(x: left, y: top, width: right - left, height: bottom - top)
            }
        }
        let scale = min(w / bounds.width, h / bounds.height)
        let fittedWidth = bounds.width * scale, fittedHeight = bounds.height * scale
        return ScreenRect(x: max(0, (w - fittedWidth) / 2), y: max(0, (h - fittedHeight) / 2),
                          width: fittedWidth, height: fittedHeight)
    }

    static func contentRectPixels(fromSurfaceRect rect: CGRect?, scaleFactor: Double?,
                                  fallbackPointPixelScale: Double) -> ScreenRect? {
        guard let rect, !rect.isNull, !rect.isEmpty,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite else { return nil }
        let scale = scaleFactor.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
            ?? (fallbackPointPixelScale.isFinite && fallbackPointPixelScale > 0 ? fallbackPointPixelScale : 1)
        return ScreenRect(x: Double(rect.origin.x) * scale,
                          y: Double(rect.origin.y) * scale,
                          width: Double(rect.width) * scale,
                          height: Double(rect.height) * scale)
    }
}

private final class CaptureFrameOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private struct FrameWorkItem: @unchecked Sendable {
        let sampleBuffer: CMSampleBuffer
        let capturedAt: UInt64
        let receivedAt: UInt64
        let frameBounds: ScreenRect
        let contentRect: ScreenRect?
    }

    private let sessionID: String
    private let logicalBounds: ScreenRect
    private let windowID: UInt32?
    private let fallbackPointPixelScale: Double
    private let quality: Double
    private let frameHub: FrameHub
    private let performance: PerformanceRecorder
    private let onStreamFailure: @Sendable (String) -> Void
    private let context = CIContext(options: [.useSoftwareRenderer: false])
    private let encodeQueue = DispatchQueue(label: "agentcua.capture.encode", qos: .userInitiated)
    private let pendingFrameLock = NSLock()
    private var pendingFrame: FrameWorkItem?
    private var isEncoding = false
    private var cachedBounds: ScreenRect
    private var lastBoundsRefreshNanoseconds: UInt64 = 0

    init(sessionID: String, logicalBounds: ScreenRect, windowID: UInt32?, fallbackPointPixelScale: Double,
         quality: Double,
         frameHub: FrameHub, performance: PerformanceRecorder,
         onStreamFailure: @escaping @Sendable (String) -> Void) {
        self.sessionID = sessionID
        self.logicalBounds = logicalBounds
        self.windowID = windowID
        self.fallbackPointPixelScale = fallbackPointPixelScale
        self.quality = quality
        self.frameHub = frameHub
        self.performance = performance
        self.onStreamFailure = onStreamFailure
        self.cachedBounds = logicalBounds
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sampleBuffer.isValid else { return }
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]]
        if let rawStatus = attachments?.first?[.status] as? Int,
           let status = SCFrameStatus(rawValue: rawStatus), status != .complete {
            if status == .stopped { onStreamFailure(sessionID) }
            return
        }
        guard let buffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        // Use WindowServer's presentation timestamp, not the post-encode callback time.
        // Otherwise a queued frame captured before an action could be mislabeled as new.
        let callbackReceivedAt = DispatchTime.now().uptimeNanoseconds
        let displayTime = attachments?.first?[.displayTime] as? UInt64
        let capturedAt = displayTime.flatMap(Self.monotonicNanoseconds(fromMachAbsoluteTime:)) ?? callbackReceivedAt
        let attachedScreenRect: CGRect?
        if #available(macOS 13.1, *) {
            attachedScreenRect = Self.screenRect(from: attachments?.first?[.screenRect])
        } else {
            attachedScreenRect = nil
        }
        let frameBounds = attachedScreenRect.map {
            ScreenRect(x: $0.origin.x, y: $0.origin.y, width: $0.width, height: $0.height)
        } ?? currentWindowBounds()
        let frameScaleFactor = (attachments?.first?[.scaleFactor] as? NSNumber)?.doubleValue
        let reportedRect = CaptureFrameGeometry.contentRectPixels(
            fromSurfaceRect: Self.screenRect(from: attachments?.first?[.contentRect]),
            scaleFactor: frameScaleFactor,
            fallbackPointPixelScale: fallbackPointPixelScale
        )

        let contentRect = CaptureFrameGeometry.surfaceContentRect(
            reported: reportedRect, bounds: frameBounds,
            width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer)
        )
        enqueue(FrameWorkItem(sampleBuffer: sampleBuffer, capturedAt: capturedAt, receivedAt: callbackReceivedAt,
                              frameBounds: frameBounds, contentRect: contentRect))
    }

    private func enqueue(_ workItem: FrameWorkItem) {
        pendingFrameLock.lock()
        pendingFrame = workItem
        let shouldStartWorker = !isEncoding
        if shouldStartWorker { isEncoding = true }
        pendingFrameLock.unlock()

        guard shouldStartWorker else { return }
        encodeQueue.async { [weak self] in self?.drainLatestFrames() }
    }

    private func drainLatestFrames() {
        while true {
            pendingFrameLock.lock()
            guard let workItem = pendingFrame else {
                isEncoding = false
                pendingFrameLock.unlock()
                return
            }
            pendingFrame = nil
            pendingFrameLock.unlock()

            encodeAndPublish(workItem)
        }
    }

    private func encodeAndPublish(_ workItem: FrameWorkItem) {
        let encodeStartedAt = DispatchTime.now().uptimeNanoseconds
        var didEncode = false
        defer {
            let endedAt = DispatchTime.now().uptimeNanoseconds
            let encodeMilliseconds = elapsedMilliseconds(from: encodeStartedAt, to: endedAt)
            let queueMilliseconds = elapsedMilliseconds(from: workItem.receivedAt, to: encodeStartedAt)
            let success = didEncode
            Task {
                await performance.record(PerformanceSample(operation: "capture_encode",
                                                            elapsedMilliseconds: encodeMilliseconds,
                                                            success: success))
                await performance.record(PerformanceSample(operation: "capture_encode_queue_delay",
                                                            elapsedMilliseconds: queueMilliseconds,
                                                            success: true))
            }
        }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(workItem.sampleBuffer) else { return }
        let source = CIImage(cvPixelBuffer: pixelBuffer)
        let matte = CIImage(color: CIColor(red: 0.09, green: 0.09, blue: 0.105, alpha: 1)).cropped(to: source.extent)
        let image = source.composited(over: matte)
        guard let cgImage = context.createCGImage(image, from: image.extent) else { return }
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil) else { return }
        let outputQuality = cgImage.width * cgImage.height <= 1_300_000 ? max(quality, 0.84) : quality
        CGImageDestinationAddImage(destination, cgImage, [kCGImageDestinationLossyCompressionQuality: outputQuality] as CFDictionary)
        guard CGImageDestinationFinalize(destination) else { return }
        didEncode = true
        let encodeCompletedAt = DispatchTime.now().uptimeNanoseconds
        let frame = FrameSnapshot(
            capturedAtMonotonicNanoseconds: workItem.capturedAt,
            pixelWidth: cgImage.width,
            pixelHeight: cgImage.height,
            logicalBounds: workItem.frameBounds,
            contentRectPixels: workItem.contentRect,
            jpeg: data as Data
        )
        Task {
            await frameHub.publish(frame, sessionID: sessionID)
            let publishedAt = DispatchTime.now().uptimeNanoseconds
            await performance.record(PerformanceSample(
                operation: "capture_frame_publish",
                elapsedMilliseconds: elapsedMilliseconds(from: encodeCompletedAt, to: publishedAt),
                success: true
            ))
            await performance.record(PerformanceSample(
                operation: "capture_source_to_frame_available",
                elapsedMilliseconds: elapsedMilliseconds(from: workItem.capturedAt, to: publishedAt),
                success: true
            ))
        }
    }

    private func elapsedMilliseconds(from started: UInt64, to ended: UInt64) -> Double {
        Double(ended >= started ? ended - started : 0) / 1_000_000
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onStreamFailure(sessionID)
    }

    private static func monotonicNanoseconds(fromMachAbsoluteTime machTime: UInt64) -> UInt64? {
        let hostTime = CMClockMakeHostTimeFromSystemUnits(machTime)
        guard hostTime.isValid else { return nil }
        let nanoseconds = CMTimeConvertScale(hostTime, timescale: 1_000_000_000, method: .default)
        guard nanoseconds.isValid, nanoseconds.value >= 0 else { return nil }
        return UInt64(nanoseconds.value)
    }

    private func currentWindowBounds() -> ScreenRect {
        guard let windowID else { return logicalBounds }
        let now = DispatchTime.now().uptimeNanoseconds
        guard now < lastBoundsRefreshNanoseconds || now - lastBoundsRefreshNanoseconds >= 50_000_000 else {
            return cachedBounds
        }
        lastBoundsRefreshNanoseconds = now
        let rows = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(windowID)) as? [[String: Any]] ?? []
        guard let row = rows.first(where: { ($0[kCGWindowNumber as String] as? NSNumber)?.uint32Value == windowID }),
              let dictionary = row[kCGWindowBounds as String] as? [String: NSNumber] else { return cachedBounds }
        let rect = CGRect(x: dictionary["X"]?.doubleValue ?? 0, y: dictionary["Y"]?.doubleValue ?? 0,
                          width: dictionary["Width"]?.doubleValue ?? 0, height: dictionary["Height"]?.doubleValue ?? 0)
        guard rect.width.isFinite, rect.height.isFinite, rect.width > 0, rect.height > 0 else { return cachedBounds }
        cachedBounds = ScreenRect(x: rect.origin.x, y: rect.origin.y, width: rect.width, height: rect.height)
        return cachedBounds
    }

    private static func screenRect(from value: Any?) -> CGRect? {
        guard let value else { return nil }
        let rect: CGRect?
        if let dictionary = value as? NSDictionary {
            rect = CGRect(dictionaryRepresentation: dictionary as CFDictionary)
        } else if let numberValue = value as? NSValue {
            rect = numberValue.rectValue
        } else {
            rect = value as? CGRect
        }
        guard let rect, !rect.isNull, !rect.isEmpty,
              rect.origin.x.isFinite, rect.origin.y.isFinite,
              rect.width.isFinite, rect.height.isFinite else { return nil }
        return rect
    }
}
