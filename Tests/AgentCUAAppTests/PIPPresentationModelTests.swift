import AppKit
import Combine
import XCTest
import AgentCUACore
@testable import AgentCUAApp

@MainActor
final class PIPPresentationModelTests: XCTestCase {
    func testTemporaryZoomRoundTripAtEverySavedScale() async {
        let model = PIPPresentationModel(performance: PerformanceRecorder())
        for scale: CGFloat in [0.75, 1, 1.25, 1.5, 2] {
            model.baseCardScale = scale
            let before = model.stackLayout
            model.isEnlarged.toggle()
            XCTAssertEqual(model.stackLayout.size.width, scale == 2 ? 200 : 400)
            model.isEnlarged.toggle()
            XCTAssertEqual(model.stackLayout, before)
            XCTAssertEqual(model.baseCardScale, scale)
        }
    }

    func testAppKitEndResizeAloneDoesNotSaveZoom() async {
        let model = PIPPresentationModel(performance: PerformanceRecorder())
        let controller = PIPWindowController(presentation: model, onStop: {})
        model.baseCardScale = 1.25
        model.isEnlarged = true
        controller.windowDidEndLiveResize(Notification(name: NSWindow.didEndLiveResizeNotification))
        XCTAssertTrue(model.isEnlarged)
        XCTAssertEqual(model.baseCardScale, 1.25)
    }

    /// Feedback belongs to the moment of dispatch: waiting for .completed added
    /// the whole input round trip (and, for a batch, every remaining step) before
    /// the viewer saw anything.
    func testClickPulseAppearsAtDispatchAndClearsOnFailure() async throws {
        let model = PIPPresentationModel(performance: PerformanceRecorder())
        let session = AgentSession(clientID: "test", clientName: "Test", scope: .control,
                                   title: "Preview", target: .window(id: 1))
        let (frames, frameSink) = AsyncStream<FrameSnapshot>.makeStream()
        let (events, eventSink) = AsyncStream<ActionEvent>.makeStream()
        model.connect(session: session, frames: frames, actions: events)
        defer { frameSink.finish(); eventSink.finish(); model.disconnect() }
        frameSink.yield(frame(bounds: ScreenRect(x: 0, y: 0, width: 100, height: 100), image: try jpeg(), time: 1))
        try await waitUntil { model.frame != nil }
        let started = ActionEvent(actionID: "click", sessionID: session.id, label: "Click", screenPoint: nil,
                                  emittedAtMonotonicNanoseconds: 1, kind: .click, phase: .started)
        eventSink.yield(started)
        try await waitUntil { model.lastActionID == "click" }
        XCTAssertTrue(model.showsActionPulse)
        eventSink.yield(started.withUpdate(.failed, screenPoint: nil, emittedAtMonotonicNanoseconds: 2))
        try await waitUntil { model.actionPhase == .failed }
        XCTAssertFalse(model.showsActionPulse)
        let sent = ActionEvent(actionID: "sent", sessionID: session.id, label: "Click",
                               screenPoint: ScreenPoint(x: 30, y: 40), emittedAtMonotonicNanoseconds: 3,
                               kind: .click, phase: .completed)
        eventSink.yield(sent)
        try await waitUntil { model.lastActionID == "sent" }
        XCTAssertTrue(model.showsActionPulse)
        XCTAssertEqual(model.cursorPoint?.x ?? -1, 0.3, accuracy: 0.001)
    }
    func testDelayedTargetNameCannotChangeAnotherSession() {
        let model = PIPPresentationModel(performance: PerformanceRecorder())
        let session = AgentSession(clientID: "test", clientName: "Test", scope: .control,
                                   title: "Preview", target: .window(id: 1))
        let (frames, frameSink) = AsyncStream<FrameSnapshot>.makeStream()
        let (events, eventSink) = AsyncStream<ActionEvent>.makeStream()
        model.connect(session: session, frames: frames, actions: events)
        defer { frameSink.finish(); eventSink.finish(); model.disconnect() }
        model.updateTargetName("Old window", sessionID: "old-session")
        XCTAssertEqual(model.targetLabel, "Window 1")
        model.updateTargetName("Current window", sessionID: session.id)
        XCTAssertEqual(model.targetLabel, "Current window")
    }

    func testDragProgressAndFrameChangesTrackPostedPosition() async throws {
        let model = PIPPresentationModel(performance: PerformanceRecorder())
        let session = AgentSession(clientID: "test", clientName: "Test", scope: .control,
                                   title: "Preview", target: .window(id: 1))
        let (frames, frameSink) = AsyncStream<FrameSnapshot>.makeStream()
        let (events, eventSink) = AsyncStream<ActionEvent>.makeStream()
        model.connect(session: session, frames: frames, actions: events)
        defer { frameSink.finish(); eventSink.finish(); model.disconnect() }
        let image = try jpeg()
        frameSink.yield(frame(bounds: ScreenRect(x: 0, y: 0, width: 100, height: 100), image: image, time: 1))
        try await waitUntil { model.frame != nil }

        let previous = event(session: session.id, id: "previous", phase: .completed,
                             point: ScreenPoint(x: 25, y: 50), start: nil)
        eventSink.yield(previous)
        try await waitUntil { model.lastActionID == "previous" }
        XCTAssertEqual(model.cursorPoint?.x ?? -1, 0.25, accuracy: 0.001)

        let started = event(session: session.id, id: "drag", phase: .started,
                            point: nil, start: ScreenPoint(x: 25, y: 50))
        eventSink.yield(started)
        try await waitUntil { model.lastActionID == "drag" }
        XCTAssertEqual(model.cursorPoint?.x ?? -1, 0.25, accuracy: 0.001)
        XCTAssertFalse(model.showsDragPath)

        frameSink.yield(frame(bounds: ScreenRect(x: 10, y: 0, width: 100, height: 100), image: image, time: 2))
        try await waitUntil { model.frame?.capturedAtMonotonicNanoseconds == 2 }
        XCTAssertEqual(model.cursorPoint?.x ?? -1, 0.15, accuracy: 0.001)

        eventSink.yield(started.withUpdate(.progress, screenPoint: ScreenPoint(x: 50, y: 50), emittedAtMonotonicNanoseconds: 3))
        try await waitUntil { model.actionPhase == .progress }
        XCTAssertTrue(model.showsDragPath)
        XCTAssertEqual(model.cursorPoint?.x ?? -1, 0.4, accuracy: 0.001)

        eventSink.yield(started.withUpdate(.failed, screenPoint: ScreenPoint(x: 50, y: 50), emittedAtMonotonicNanoseconds: 4))
        try await waitUntil { model.actionPhase == .failed }
        XCTAssertEqual(model.cursorPoint?.x ?? -1, 0.4, accuracy: 0.001)
        XCTAssertTrue(model.showsDragPath)

        let blocked = event(session: session.id, id: "blocked", phase: .started,
                            point: nil, start: ScreenPoint(x: 70, y: 50))
        eventSink.yield(blocked)
        try await waitUntil { model.lastActionID == "blocked" }
        eventSink.yield(blocked.withUpdate(.failed, screenPoint: nil, emittedAtMonotonicNanoseconds: 5))
        try await waitUntil { model.actionPhase == .failed }
        XCTAssertFalse(model.showsDragPath)
        XCTAssertEqual(model.cursorPoint?.x ?? -1, 0.4, accuracy: 0.001)
    }

    private func event(session: String, id: String, phase: ActionEventPhase,
                       point: ScreenPoint?, start: ScreenPoint?) -> ActionEvent {
        ActionEvent(actionID: id, sessionID: session, label: "Drag", screenPoint: point,
                    startScreenPoint: start, emittedAtMonotonicNanoseconds: 1, kind: .drag, phase: phase)
    }

    private func frame(bounds: ScreenRect, image: Data, time: UInt64) -> FrameSnapshot {
        FrameSnapshot(capturedAtMonotonicNanoseconds: time, pixelWidth: 100, pixelHeight: 100,
                      logicalBounds: bounds, jpeg: image)
    }

    /// The panel acts on every `cursorPoint` emission. Re-projecting the last
    /// event on each 20 fps frame made it re-emit continuously, which the window
    /// controller then read as "the pointer moved" roughly once a second.
    func testIdleFramesDoNotRepublishCursorPoint() async throws {
        let model = PIPPresentationModel(performance: PerformanceRecorder())
        let session = AgentSession(clientID: "test", clientName: "Test", scope: .control,
                                   title: "Preview", target: .window(id: 1))
        let (frames, frameSink) = AsyncStream<FrameSnapshot>.makeStream()
        let (events, eventSink) = AsyncStream<ActionEvent>.makeStream()
        model.connect(session: session, frames: frames, actions: events)
        defer { frameSink.finish(); eventSink.finish(); model.disconnect() }

        let bounds = ScreenRect(x: 0, y: 0, width: 100, height: 100)
        let image = try jpeg()
        frameSink.yield(frame(bounds: bounds, image: image, time: 1))
        try await waitUntil { model.frame != nil }
        eventSink.yield(ActionEvent(actionID: "sent", sessionID: session.id, label: "Click",
                                    screenPoint: ScreenPoint(x: 30, y: 40), emittedAtMonotonicNanoseconds: 2,
                                    kind: .click, phase: .completed))
        try await waitUntil { model.cursorPoint != nil }

        var emissions = 0
        let token = model.$cursorPoint.dropFirst().sink { _ in emissions += 1 }
        defer { token.cancel() }
        for index in 2...8 {
            frameSink.yield(frame(bounds: bounds, image: image, time: UInt64(index)))
        }
        try await Task.sleep(for: .milliseconds(300))
        XCTAssertEqual(emissions, 0, "Idle frames must not republish the pointer position")
    }

    private func jpeg(width: Int = 100, height: Int = 100) throws -> Data {
        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: width, pixelsHigh: height,
                                                 bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                                                 isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        return try XCTUnwrap(rep.representation(using: .jpeg, properties: [:]))
    }

    private func waitUntil(_ predicate: @MainActor () -> Bool) async throws {
        for _ in 0..<100 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for preview state")
        throw CancellationError()
    }
    func testCompletedEventShowsPostconditionVerdictInsteadOfBareSent() async throws {
        let model = PIPPresentationModel(performance: PerformanceRecorder())
        let session = AgentSession(clientID: "test", clientName: "Test", scope: .control,
                                   title: "Preview", target: .window(id: 1))
        let (frames, frameSink) = AsyncStream<FrameSnapshot>.makeStream()
        let (events, eventSink) = AsyncStream<ActionEvent>.makeStream()
        model.connect(session: session, frames: frames, actions: events)
        defer { frameSink.finish(); eventSink.finish(); model.disconnect() }
        let verified = ActionEvent(actionID: "verified", sessionID: session.id, label: "Click 点击计数",
                                   screenPoint: nil, emittedAtMonotonicNanoseconds: 1,
                                   kind: .click, phase: .completed, effect: .verified)
        eventSink.yield(verified)
        try await waitUntil { model.lastActionID == "verified" }
        XCTAssertTrue(model.actionLabel.hasPrefix("Verified · "), model.actionLabel)
        let mismatch = ActionEvent(actionID: "mismatch", sessionID: session.id, label: "Click 点击计数",
                                   screenPoint: nil, emittedAtMonotonicNanoseconds: 2,
                                   kind: .click, phase: .completed, effect: .mismatch)
        eventSink.yield(mismatch)
        try await waitUntil { model.lastActionID == "mismatch" }
        XCTAssertTrue(model.actionLabel.hasPrefix("Unverified · "), model.actionLabel)
        let unknown = ActionEvent(actionID: "unknown", sessionID: session.id, label: "Click 点击计数",
                                  screenPoint: nil, emittedAtMonotonicNanoseconds: 3,
                                  kind: .click, phase: .completed, effect: .unknown)
        eventSink.yield(unknown)
        try await waitUntil { model.lastActionID == "unknown" }
        XCTAssertTrue(model.actionLabel.hasPrefix("Sent · "), model.actionLabel)
    }

    func testContentAspectRatioTracksPortraitToLandscapeIgnoresJitterAndResets() async throws {
        let model = PIPPresentationModel(performance: PerformanceRecorder())
        let session = AgentSession(clientID: "test", clientName: "Test", scope: .control,
                                   title: "Preview", target: .window(id: 1))
        let (frames, frameSink) = AsyncStream<FrameSnapshot>.makeStream()
        let (events, eventSink) = AsyncStream<ActionEvent>.makeStream()
        model.connect(session: session, frames: frames, actions: events)
        defer { frameSink.finish(); eventSink.finish(); model.disconnect() }

        var emissions = 0
        let token = model.$contentAspectRatio.dropFirst().sink { _ in emissions += 1 }
        defer { token.cancel() }

        let portrait = try jpeg(width: 460, height: 816)
        frameSink.yield(FrameSnapshot(capturedAtMonotonicNanoseconds: 1, pixelWidth: 460, pixelHeight: 816,
                                      logicalBounds: ScreenRect(x: 0, y: 0, width: 230, height: 408), jpeg: portrait))
        try await waitUntil { model.contentAspectRatio != nil }
        XCTAssertEqual(model.contentAspectRatio ?? 0, 460.0 / 816.0, accuracy: 0.001)
        XCTAssertEqual(emissions, 1)

        let jitter = try jpeg(width: 461, height: 816)
        frameSink.yield(FrameSnapshot(capturedAtMonotonicNanoseconds: 2, pixelWidth: 461, pixelHeight: 816,
                                      logicalBounds: ScreenRect(x: 0, y: 0, width: 230, height: 408), jpeg: jitter))
        try await waitUntil { model.frame?.capturedAtMonotonicNanoseconds == 2 }
        XCTAssertEqual(emissions, 1)

        let landscape = try jpeg(width: 1804, height: 1488)
        frameSink.yield(FrameSnapshot(capturedAtMonotonicNanoseconds: 3, pixelWidth: 1804, pixelHeight: 1488,
                                      logicalBounds: ScreenRect(x: 0, y: 0, width: 902, height: 744), jpeg: landscape))
        try await waitUntil { (model.contentAspectRatio ?? 0) > 1.0 }
        XCTAssertEqual(model.contentAspectRatio ?? 0, 1804.0 / 1488.0, accuracy: 0.001)
        XCTAssertEqual(emissions, 2)

        model.disconnect()
        XCTAssertNil(model.contentAspectRatio)
    }

}
