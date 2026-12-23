import XCTest
@testable import AgentCUAApp

final class PreviewGeometryTests: XCTestCase {
    func testArrowFrameStartsAtTheMappedActionPoint() {
        let target = CGPoint(x: 123.25, y: 98.5)
        let preview = CGRect(x: 0, y: 0, width: 700, height: 460)
        let rect = PreviewGeometry.cursorFrame(tip: target, in: preview)
        // Exercise the rounded arrow actually displayed by the preview.
        let hotspot = CodexAgentCursorShape.tipAnchor
        XCTAssertEqual(rect.minX + hotspot.x * rect.width, target.x, accuracy: 0.0001)
        XCTAssertEqual(rect.minY + hotspot.y * rect.height, target.y, accuracy: 0.0001)
        XCTAssertEqual(rect.width / rect.height, CodexAgentCursorShape.aspectRatio, accuracy: 0.0001)
        XCTAssertEqual(rect.size, CodexAgentCursorShape.pointerSize(in: preview))
    }

    func testPointerScalesWithThePreviewInsteadOfStayingScreenSized() {
        let small = PreviewGeometry.cursorFrame(tip: .zero, in: CGRect(x: 0, y: 0, width: 300, height: 200))
        let large = PreviewGeometry.cursorFrame(tip: .zero, in: CGRect(x: 0, y: 0, width: 900, height: 600))
        XCTAssertLessThan(small.width, large.width)
        XCTAssertGreaterThanOrEqual(small.width, 9)
        XCTAssertLessThanOrEqual(large.width, 15)
    }

    func testCursorMapsToImageInsteadOfHorizontalLetterboxing() {
        let rect = PreviewGeometry.fittedRect(imageSize: CGSize(width: 100, height: 100),
                                              container: CGSize(width: 300, height: 100))
        XCTAssertEqual(rect, CGRect(x: 100, y: 0, width: 100, height: 100))
        XCTAssertEqual(PreviewGeometry.point(CGPoint(x: 0, y: 0), in: rect), CGPoint(x: 100, y: 0))
        XCTAssertEqual(PreviewGeometry.point(CGPoint(x: 1, y: 1), in: rect), CGPoint(x: 200, y: 100))
    }

    func testCursorMapsToImageInsteadOfVerticalLetterboxing() {
        let rect = PreviewGeometry.fittedRect(imageSize: CGSize(width: 200, height: 100),
                                              container: CGSize(width: 200, height: 200))
        XCTAssertEqual(rect, CGRect(x: 0, y: 50, width: 200, height: 100))
        XCTAssertEqual(PreviewGeometry.point(CGPoint(x: 0.5, y: 0.5), in: rect), CGPoint(x: 100, y: 100))
        XCTAssertEqual(PreviewGeometry.point(CGPoint(x: 1, y: 1), in: rect), CGPoint(x: 200, y: 150))
    }

    func testEmptyGeometryIsNotMappedToAnInvalidRectangle() {
        XCTAssertEqual(PreviewGeometry.fittedRect(imageSize: .zero, container: CGSize(width: 100, height: 100)), .zero)
        XCTAssertEqual(PreviewGeometry.fittedRect(imageSize: CGSize(width: 100, height: 100), container: .zero), .zero)
    }
}
