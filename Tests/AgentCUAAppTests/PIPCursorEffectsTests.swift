import AppKit
import XCTest
import AgentCUACore
@testable import AgentCUAApp

@MainActor
final class PIPCursorEffectsTests: XCTestCase {
    func testGestureClassificationCoversAllOperations() {
        XCTAssertEqual(PIPCursorEffects.classify(event: makeEvent(kind: .click, label: "Click — Left ×1")), .singleClick)
        XCTAssertEqual(PIPCursorEffects.classify(event: makeEvent(kind: .click, label: "Click — Left ×2")), .doubleClick)
        XCTAssertEqual(PIPCursorEffects.classify(event: makeEvent(kind: .click, label: "Click — Right ×1")), .rightClick)
        XCTAssertEqual(PIPCursorEffects.classify(event: makeEvent(kind: .drag, label: "Drag")), .dragging)
        XCTAssertEqual(PIPCursorEffects.classify(event: makeEvent(kind: .hold, label: "Hold mouse — left")), .dragging)
        XCTAssertEqual(PIPCursorEffects.classify(event: makeEvent(kind: .move, label: "Drag — Left")), .dragging)
        XCTAssertEqual(PIPCursorEffects.classify(event: makeEvent(kind: .move, label: "Move pointer")), .move)
        XCTAssertEqual(PIPCursorEffects.classify(event: makeEvent(kind: .scroll, label: "Scroll up")), .scrolling(.up))
        XCTAssertEqual(PIPCursorEffects.classify(event: makeEvent(kind: .scroll, label: "Scroll down")), .scrolling(.down))
        XCTAssertEqual(PIPCursorEffects.classify(event: makeEvent(kind: .scroll, label: "Scroll left")), .scrolling(.left))
        XCTAssertEqual(PIPCursorEffects.classify(event: makeEvent(kind: .scroll, label: "Scroll right")), .scrolling(.right))
        XCTAssertEqual(PIPCursorEffects.classify(event: makeEvent(kind: .type, label: "Type 12 characters")), .typing)
        XCTAssertEqual(PIPCursorEffects.classify(event: makeEvent(kind: .wait, label: "Wait 500 ms")), .waiting)
        XCTAssertEqual(PIPCursorEffects.classify(event: makeEvent(kind: .click, label: "Click — Left ×1", phase: .failed)), .failed)
    }

    func testCodexAgentCursorShapeGeometryAndTipAlignment() {
        let shape = CodexAgentCursorShape()
        let path = shape.path(in: CGRect(x: 0, y: 0, width: 18.85, height: 20.0))
        XCTAssertFalse(path.isEmpty)
        let bounds = path.boundingRect
        XCTAssertGreaterThan(bounds.width, 16.0)
        XCTAssertGreaterThan(bounds.height, 18.0)

        let narrow = CodexAgentCursorShape.pointerSize(in: CGRect(x: 0, y: 0, width: 150, height: 260))
        let wide = CodexAgentCursorShape.pointerSize(in: CGRect(x: 0, y: 0, width: 600, height: 400))
        XCTAssertEqual(narrow.height, 6.0, accuracy: 0.001)
        XCTAssertEqual(wide.height, 14.5, accuracy: 0.001)
        XCTAssertEqual(wide.width / wide.height, 18.85 / 20.0, accuracy: 0.0001)

        let tip = CGPoint(x: 210.0, y: 140.0)
        let center = CodexAgentCursorShape.centerPosition(forTip: tip, size: wide)
        let frameTopLeft = CGPoint(x: center.x - wide.width / 2, y: center.y - wide.height / 2)
        let resolvedTip = CGPoint(
            x: frameTopLeft.x + wide.width * CodexAgentCursorShape.tipAnchor.x,
            y: frameTopLeft.y + wide.height * CodexAgentCursorShape.tipAnchor.y
        )
        XCTAssertEqual(resolvedTip.x, tip.x, accuracy: 0.0001)
        XCTAssertEqual(resolvedTip.y, tip.y, accuracy: 0.0001)
    }

    func testScootMotionCapsStretchAndTiltAndIgnoresMicroJitters() {
        let jitter = PIPCursorMotion.compute(from: CGPoint(x: 0.50, y: 0.50),
                                             to: CGPoint(x: 0.508, y: 0.508))
        XCTAssertEqual(jitter.stretch, 1.0, accuracy: 0.0001)
        XCTAssertEqual(jitter.tiltRadians, 0.0, accuracy: 0.0001)
        XCTAssertEqual(jitter.squashY, 1.0, accuracy: 0.0001)

        let jump = PIPCursorMotion.compute(from: CGPoint(x: 0.1, y: 0.2),
                                           to: CGPoint(x: 0.9, y: 0.2))
        XCTAssertGreaterThan(jump.stretch, 1.05)
        XCTAssertLessThanOrEqual(jump.stretch, 1.16)
        XCTAssertLessThan(jump.squashY, 1.0)
        XCTAssertGreaterThan(jump.tiltRadians, 0.0)
        XCTAssertLessThanOrEqual(abs(jump.tiltRadians), 0.16)

        let leftJump = PIPCursorMotion.compute(from: CGPoint(x: 0.9, y: 0.2),
                                               to: CGPoint(x: 0.1, y: 0.2))
        XCTAssertLessThan(leftJump.tiltRadians, 0.0)
        XCTAssertLessThanOrEqual(abs(leftJump.tiltRadians), 0.16)
    }

    func testPresentationModelAppliesScootAndGestureThenDecays() async throws {
        let model = PIPPresentationModel(performance: PerformanceRecorder())
        let session = AgentSession(clientID: "test", clientName: "Test", scope: .control,
                                   title: "Preview", target: .window(id: 1))
        let (frames, frameSink) = AsyncStream<FrameSnapshot>.makeStream()
        let (events, eventSink) = AsyncStream<ActionEvent>.makeStream()
        model.connect(session: session, frames: frames, actions: events)
        defer { frameSink.finish(); eventSink.finish(); model.disconnect() }

        let rep = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: 100, pixelsHigh: 100,
                                                 bitsPerSample: 8, samplesPerPixel: 3, hasAlpha: false,
                                                 isPlanar: false, colorSpaceName: .deviceRGB,
                                                 bytesPerRow: 0, bitsPerPixel: 0))
        let jpg = try XCTUnwrap(rep.representation(using: .jpeg, properties: [:]))
        frameSink.yield(FrameSnapshot(capturedAtMonotonicNanoseconds: 1, pixelWidth: 100, pixelHeight: 100,
                                      logicalBounds: ScreenRect(x: 0, y: 0, width: 100, height: 100), jpeg: jpg))
        for _ in 0..<50 where model.frame == nil {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertNotNil(model.frame)

        eventSink.yield(ActionEvent(actionID: "a1", sessionID: session.id, label: "Click — Left ×1",
                                    screenPoint: ScreenPoint(x: 15, y: 50), emittedAtMonotonicNanoseconds: 2,
                                    kind: .click, phase: .completed))
        for _ in 0..<50 where model.lastActionID != "a1" {
            try await Task.sleep(for: .milliseconds(10))
        }

        eventSink.yield(ActionEvent(actionID: "a2", sessionID: session.id, label: "Click — Left ×2",
                                    screenPoint: ScreenPoint(x: 80, y: 50), emittedAtMonotonicNanoseconds: 3,
                                    kind: .click, phase: .started))
        for _ in 0..<50 where model.lastActionID != "a2" {
            try await Task.sleep(for: .milliseconds(10))
        }

        XCTAssertGreaterThan(model.cursorMotion.stretch, 1.0)
        XCTAssertLessThanOrEqual(model.cursorMotion.stretch, 1.16)
        XCTAssertEqual(model.cursorGesture, .doubleClick)

        try await Task.sleep(for: .milliseconds(250))
        XCTAssertEqual(model.cursorMotion, PIPCursorMotion())
    }

    private func makeEvent(kind: ActionVisualKind, label: String, phase: ActionEventPhase = .started) -> ActionEvent {
        ActionEvent(actionID: UUID().uuidString, sessionID: "s1", label: label,
                    screenPoint: nil, emittedAtMonotonicNanoseconds: 1, kind: kind, phase: phase)
    }
}
