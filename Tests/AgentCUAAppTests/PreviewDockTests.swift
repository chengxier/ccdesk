import Foundation
import XCTest
@testable import AgentCUAApp

final class PreviewDockTests: XCTestCase {
    private let visible = CGRect(x: -1200, y: -26, width: 1200, height: 840)
    private let size = CGSize(width: 300, height: 240)

    func testEveryCornerLandsInsideTheCorrectDisplay() {
        for corner in PreviewCorner.allCases {
            let frame = CGRect(origin: corner.origin(size: size, visible: visible), size: size)
            XCTAssertTrue(visible.contains(frame))
            XCTAssertEqual(PreviewCorner.nearest(frame: frame, visible: visible, velocity: .zero), corner)
            let dx = corner.left ? frame.minX - visible.minX : visible.maxX - frame.maxX
            let dy = corner.top ? visible.maxY - frame.maxY : frame.minY - visible.minY
            XCTAssertEqual(dx + PreviewStackLayout.margin, 24)
            XCTAssertEqual(dy + PreviewStackLayout.margin, 24)
        }
    }

    func testReleaseUsesVerticalFlipAndMomentum() {
        let center = CGRect(x: -750, y: 274, width: 300, height: 240)
        for corner in PreviewCorner.allCases {
            let v = CGPoint(x: corner.left ? -900 : 900, y: corner.top ? -950 : 950)
            XCTAssertEqual(PreviewCorner.nearest(frame: center, visible: visible, velocity: v), corner)
        }
        let near = center.offsetBy(dx: 28, dy: 100)
        XCTAssertEqual(PreviewCorner.nearest(frame: near, visible: visible, velocity: .zero), .topRight)
        XCTAssertEqual(PreviewCorner.nearest(frame: near, visible: visible, velocity: CGPoint(x: -2000, y: 0)), .topLeft)
    }

    func testCurvedDockUsesClampedEndpointsAndSmoothstep() {
        let a = CGPoint.zero, b = CGPoint(x: 50, y: 200), c = CGPoint(x: 100, y: 0)
        func at(_ t: Double) -> CGPoint { PreviewCorner.travel(from: a, control: b, to: c, progress: t) }
        XCTAssertEqual(at(-1), a)
        XCTAssertEqual(at(0.25).x, 15.625, accuracy: 0.0001)
        XCTAssertEqual(at(0.5), CGPoint(x: 50, y: 100))
        XCTAssertEqual(at(1.1), c)
    }

    func testFiveCardsKeepPointSpacingAtBothSizesAndAllCorners() throws {
        for corner in PreviewCorner.allCases {
            for limit: CGFloat in [200, 400, 800] {
                let stack = PreviewStackLayout(aspects: [1,1,1,1,1,1], width: limit, corner: corner)
                XCTAssertEqual(stack.frames.count, 5)
                let front = try XCTUnwrap(stack.frames.first)
                let rear = try XCTUnwrap(stack.frames.last)
                XCTAssertEqual(rear.width, min(400, limit))
                XCTAssertEqual(rear.minX - front.minX, corner.left ? 112 : -112)
                XCTAssertEqual(rear.minY - front.minY, corner.top ? 88 : -88)
            }
        }
    }

    func testPortraitAndNonfiniteDimensionsAndFiveCardOverview() throws {
        let stack = PreviewStackLayout(aspects: [0.5, .nan, 1.5], width: .infinity)
        XCTAssertEqual(stack.frames[0].size, CGSize(width: 100, height: 200))
        XCTAssertEqual(stack.frames[1].size, CGSize(width: 200, height: 200))
        let grid = PreviewStackLayout(aspects: [0.6,1,1.5,1.4,1.2], overview: true)
        XCTAssertEqual(grid.frames.count, 5)
        for (i, f) in grid.frames.enumerated() {
            XCTAssertTrue(CGRect(origin: .zero, size: grid.size).contains(f))
            for other in grid.frames.dropFirst(i+1) { XCTAssertFalse(f.intersects(other)) }
        }
    }
}
