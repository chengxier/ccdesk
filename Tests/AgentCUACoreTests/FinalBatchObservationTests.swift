import Foundation
import XCTest
@testable import AgentCUACore

final class FinalBatchObservationTests: XCTestCase {
    func testFramePredatingSlowAccessibilityReadIsNotReturned() async throws {
        let hub = FrameHub()
        await hub.openSession("test")
        let publisher = Task {
            try await Task.sleep(for: .milliseconds(30))
            await hub.publish(Self.makeFrame("before-ui-read"), sessionID: "test")
            try await Task.sleep(for: .milliseconds(220))
            await hub.publish(Self.makeFrame("after-ui-read"), sessionID: "test")
        }
        let observation = await FinalBatchObservation.read(sessionID: "test", frameHub: hub, captureFrame: true) {
            try? await Task.sleep(for: .milliseconds(120))
            return (AccessibilitySnapshot(id: "updated-ui", sessionID: "test", nodes: []), nil)
        }
        try await publisher.value
        XCTAssertEqual(observation.accessibility?.id, "updated-ui")
        XCTAssertEqual(observation.frame?.id, "after-ui-read")
        XCTAssertNil(observation.frameWarning)
        await hub.closeSession("test")
    }

    func testClosedSessionDoesNotFallBackToOldFrame() async throws {
        let hub = FrameHub()
        await hub.openSession("test")
        await hub.publish(Self.makeFrame("old"), sessionID: "test")
        let observation = await FinalBatchObservation.read(sessionID: "test", frameHub: hub, captureFrame: true) {
            await hub.closeSession("test")
            return (nil, "UI unavailable")
        }
        XCTAssertNil(observation.frame)
        XCTAssertNotNil(observation.frameWarning)
        XCTAssertEqual(observation.accessibilityError, "UI unavailable")
    }

    private static func makeFrame(_ id: String) -> FrameSnapshot {
        FrameSnapshot(id: id, capturedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                      pixelWidth: 1, pixelHeight: 1,
                      logicalBounds: ScreenRect(x: 0, y: 0, width: 1, height: 1), jpeg: Data())
    }
}
