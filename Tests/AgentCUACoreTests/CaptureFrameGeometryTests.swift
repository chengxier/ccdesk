import CoreGraphics
import XCTest
@testable import AgentCUACore

final class CaptureFrameGeometryTests: XCTestCase {
    func testConvertsSurfacePointContentRectIntoFramePixels() {
        let pixels = CaptureFrameGeometry.contentRectPixels(
            fromSurfaceRect: CGRect(x: 0, y: 0, width: 600, height: 389.5),
            scaleFactor: 2,
            fallbackPointPixelScale: 1
        )

        XCTAssertEqual(pixels, ScreenRect(x: 0, y: 0, width: 1200, height: 779))
    }

    func testUsesNativePointPixelScaleWhenFrameScaleFactorIsMissing() {
        let pixels = CaptureFrameGeometry.contentRectPixels(
            fromSurfaceRect: CGRect(x: 8, y: 12, width: 400, height: 300),
            scaleFactor: nil,
            fallbackPointPixelScale: 1.5
        )

        XCTAssertEqual(pixels, ScreenRect(x: 12, y: 18, width: 600, height: 450))
    }

    func testFallsBackWhenFrameScaleFactorIsInvalid() {
        let pixels = CaptureFrameGeometry.contentRectPixels(
            fromSurfaceRect: CGRect(x: 1, y: 2, width: 300, height: 200),
            scaleFactor: .infinity,
            fallbackPointPixelScale: 2
        )

        XCTAssertEqual(pixels, ScreenRect(x: 2, y: 4, width: 600, height: 400))
    }

    func testDownscaledStreamFallbackMapsTheFullFrameToScreenBounds() throws {
        let bounds = ScreenRect(x: 0, y: 0, width: 1512, height: 982)
        let outputScale = CaptureFrameGeometry.outputPointPixelScale(
            logicalBounds: bounds,
            nativePointPixelScale: 2,
            maxLongEdge: 2048
        )
        let pixelWidth = Int(bounds.width * outputScale)
        let pixelHeight = Int(bounds.height * outputScale)
        let contentRect = try XCTUnwrap(CaptureFrameGeometry.contentRectPixels(
            fromSurfaceRect: CGRect(x: 0, y: 0, width: bounds.width, height: bounds.height),
            scaleFactor: nil,
            fallbackPointPixelScale: outputScale
        ))
        let frame = FrameSnapshot(
            id: "downscaled-fallback",
            capturedAtMonotonicNanoseconds: 1,
            pixelWidth: pixelWidth,
            pixelHeight: pixelHeight,
            logicalBounds: bounds,
            contentRectPixels: contentRect,
            jpeg: Data()
        )

        let mappedBottomRight = try CoordinateMapper.screenPoint(
            pixelX: Double(pixelWidth - 1),
            pixelY: Double(pixelHeight - 1),
            in: frame
        )

        XCTAssertLessThanOrEqual(contentRect.x + contentRect.width, Double(pixelWidth) + 1)
        XCTAssertLessThanOrEqual(contentRect.y + contentRect.height, Double(pixelHeight) + 1)
        XCTAssertGreaterThan(mappedBottomRight.x, bounds.x + bounds.width * 0.99)
        XCTAssertGreaterThan(mappedBottomRight.y, bounds.y + bounds.height * 0.99)
    }
}
