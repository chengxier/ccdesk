import XCTest
@testable import AgentCUAApp

final class PIPPlacementTests: XCTestCase {
    func testRememberedFrameStaysAtUserPosition() {
        let screen = CGRect(x: -1512, y: 30, width: 1512, height: 900)
        let saved = CGRect(x: -980, y: 211, width: 560, height: 380)
        XCTAssertEqual(PIPPlacement.constrained(saved, to: screen), saved)
    }

    func testDisconnectedDisplayClampsToNearestVisibleEdge() {
        let screen = CGRect(x: 0, y: 32, width: 1512, height: 900)
        let saved = CGRect(x: -980, y: 211, width: 560, height: 380)
        XCTAssertEqual(PIPPlacement.constrained(saved, to: screen), CGRect(x: 0, y: 211, width: 560, height: 380))
    }

    func testFittedFrameMatchesContentAspectRatioAcrossTargets() {
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 900)
        let current = CGRect(x: 928, y: 28, width: 560, height: 358)
        let ratios: [CGFloat] = [460.0 / 816.0, 1804.0 / 1488.0, 3024.0 / 1964.0]
        for ratio in ratios {
            let size = PreviewStackLayout(aspects: [ratio]).size
            let fitted = PIPPlacement.anchoredRect(from: current, newSize: size, in: visible)
            let previewRatio = fitted.width / fitted.height
            XCTAssertEqual(previewRatio, ratio, accuracy: 0.02, "Ratio mismatch for \(ratio)")
            XCTAssertTrue(visible.contains(fitted))
        }
    }

    func testClearForegroundDragAcrossNegativeOriginDisplay() throws {
        let visible = CGRect(x: -1200, y: -20, width: 1200, height: 760)
        let panel = CGRect(x: -230, y: 500, width: 200, height: 150)
        let path = [CGPoint(x: -470, y: 580), CGPoint(x: -10, y: 580)]
        let moved = try XCTUnwrap(PIPPlacement.clearing(path, frame: panel, in: visible))
        XCTAssertFalse(moved.intersects(CGRect(x: -470, y: 579, width: 460, height: 2)))
        XCTAssertTrue(visible.contains(moved))
        XCTAssertNil(PIPPlacement.clearing([visible.origin, CGPoint(x: 0, y: 740)], frame: panel, in: visible))
        XCTAssertEqual(PIPPlacement.clearing([visible.origin], frame: panel, in: visible), panel)
    }

    func testAnchoredRectPinsCornerByQuadrant() {
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 900)
        let bottomRight = CGRect(x: 928, y: 28, width: 560, height: 358)
        let resizedBR = PIPPlacement.anchoredRect(from: bottomRight, newSize: CGSize(width: 276, height: 506), in: visible)
        XCTAssertEqual(resizedBR.maxX, bottomRight.maxX, accuracy: 0.01)
        XCTAssertEqual(resizedBR.minY, bottomRight.minY, accuracy: 0.01)

        let topLeft = CGRect(x: 24, y: 500, width: 560, height: 358)
        let resizedTL = PIPPlacement.anchoredRect(from: topLeft, newSize: CGSize(width: 400, height: 300), in: visible)
        XCTAssertEqual(resizedTL.minX, topLeft.minX, accuracy: 0.01)
        XCTAssertEqual(resizedTL.maxY, topLeft.maxY, accuracy: 0.01)
    }

    func testAspectLockedSizePreservesContentRatioDuringManualResize() {
        let visible = CGRect(x: 0, y: 0, width: 1512, height: 900)
        let ratio: CGFloat = 1804.0 / 1488.0
        let start = CGSize(width: 405, height: 414)

        let wider = PIPPlacement.aspectLockedSize(from: start, proposed: CGSize(width: 520, height: 420),
                                                 aspectRatio: ratio, in: visible)
        XCTAssertEqual(wider.width / wider.height, ratio, accuracy: 0.02)

        let taller = PIPPlacement.aspectLockedSize(from: start, proposed: CGSize(width: 410, height: 520),
                                                  aspectRatio: ratio, in: visible)
        XCTAssertEqual(taller.width / taller.height, ratio, accuracy: 0.02)
        XCTAssertGreaterThanOrEqual(taller.width, PIPPlacement.minimumWidth)
    }
}
