import CoreGraphics
import XCTest
@testable import AgentCUACore

final class ZoomSnapshotTests: XCTestCase {
    func testCropPreservesSourceCoordinatesAndReportsOutputPixels() throws {
        let source = try makeImage(width: 16, height: 12)
        let region = ScreenRect(x: 300, y: 200, width: 240, height: 160)

        let zoom = try ZoomSnapshot.crop(source, sourceFrameID: "source-frame", sourceRegionPixels: region,
                                        cropRect: CGRect(x: 2, y: 3, width: 8, height: 5),
                                        captureMode: "native_single_frame")

        XCTAssertEqual(zoom.sourceFrameID, "source-frame")
        XCTAssertEqual(zoom.sourceRegionPixels, region)
        XCTAssertEqual(zoom.pixelWidth, 8)
        XCTAssertEqual(zoom.pixelHeight, 5)
        XCTAssertEqual(zoom.captureMode, "native_single_frame")
        XCTAssertFalse(zoom.jpeg.isEmpty)
    }

    func testCropRejectsAnEmptyRegion() throws {
        let source = try makeImage(width: 16, height: 12)
        XCTAssertThrowsError(try ZoomSnapshot.crop(source, sourceFrameID: "frame",
                                                   sourceRegionPixels: ScreenRect(x: 0, y: 0, width: 0, height: 0),
                                                   cropRect: .zero))
    }

    private func makeImage(width: Int, height: Int) throws -> CGImage {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: 0, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let image = context.makeImage() else {
            throw ImageError.creationFailed
        }
        return image
    }
}

private enum ImageError: Error { case creationFailed }
