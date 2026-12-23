import XCTest
@testable import AgentCUACore

final class CoordinateMapperTests: XCTestCase {
    func testWindowGeometryRejectsMovedOrResizedScreenshot() throws {
        let captured = ScreenRect(x: 100, y: 200, width: 800, height: 600)
        XCTAssertNoThrow(try CoordinateMapper.validateWindowGeometry(captured: captured, current: captured))
        XCTAssertNoThrow(try CoordinateMapper.validateWindowGeometry(
            captured: captured, current: ScreenRect(x: 100.5, y: 200, width: 800, height: 600)))
        for changed in [ScreenRect(x: 103, y: 200, width: 800, height: 600),
                        ScreenRect(x: 100, y: 200, width: 803, height: 600)] {
            XCTAssertThrowsError(try CoordinateMapper.validateWindowGeometry(captured: captured, current: changed)) {
                XCTAssertEqual($0 as? CoordinateMappingError, .windowGeometryChanged)
            }
        }
        XCTAssertThrowsError(try CoordinateMapper.validateWindowGeometry(
            captured: captured, current: ScreenRect(x: .nan, y: 200, width: 800, height: 600)))
    }
    func testMapsRetinaPixelsIntoNonzeroScreenBounds() throws {
        let frame = FrameSnapshot(
            capturedAtMonotonicNanoseconds: 1,
            pixelWidth: 1456,
            pixelHeight: 1068,
            logicalBounds: ScreenRect(x: 322, y: 345, width: 728, height: 534),
            jpeg: Data()
        )
        let point = try CoordinateMapper.screenPoint(pixelX: 700, pixelY: 600, in: frame)
        XCTAssertEqual(point.x, 672, accuracy: 0.0001)
        XCTAssertEqual(point.y, 645, accuracy: 0.0001)
    }

    func testMapsScaledFrameAndRejectsOutOfBoundsPoints() throws {
        let frame = FrameSnapshot(
            capturedAtMonotonicNanoseconds: 1,
            pixelWidth: 1500,
            pixelHeight: 900,
            logicalBounds: ScreenRect(x: -1200, y: 100, width: 1000, height: 600),
            jpeg: Data()
        )
        let point = try CoordinateMapper.screenPoint(pixelX: 750, pixelY: 450, in: frame)
        XCTAssertEqual(point, ScreenPoint(x: -700, y: 400))
        XCTAssertThrowsError(try CoordinateMapper.screenPoint(pixelX: 1500, pixelY: 0, in: frame))
        XCTAssertThrowsError(try CoordinateMapper.screenPoint(pixelX: .nan, pixelY: 1, in: frame))
    }

    func testMapsBothFrameCorners() throws {
        let frame = FrameSnapshot(
            capturedAtMonotonicNanoseconds: 1,
            pixelWidth: 800,
            pixelHeight: 600,
            logicalBounds: ScreenRect(x: 0, y: 0, width: 800, height: 600),
            jpeg: Data()
        )
        XCTAssertEqual(try CoordinateMapper.screenPoint(pixelX: 0, pixelY: 0, in: frame), ScreenPoint(x: 0, y: 0))
        XCTAssertEqual(try CoordinateMapper.screenPoint(pixelX: 799, pixelY: 599, in: frame), ScreenPoint(x: 799, y: 599))
    }

    func testConvertsCursorPointBackThroughPaddedContentRectangle() throws {
        let frame = FrameSnapshot(
            capturedAtMonotonicNanoseconds: 1,
            pixelWidth: 1800,
            pixelHeight: 1200,
            logicalBounds: ScreenRect(x: -900, y: 80, width: 900, height: 600),
            contentRectPixels: ScreenRect(x: 100, y: 150, width: 1600, height: 800),
            jpeg: Data()
        )
        let pixel = try CoordinateMapper.pixelPoint(screenPoint: ScreenPoint(x: -450, y: 380), in: frame)
        XCTAssertEqual(pixel, ScreenPoint(x: 900, y: 550))
        XCTAssertEqual(try CoordinateMapper.screenPoint(pixelX: pixel.x, pixelY: pixel.y, in: frame),
                       ScreenPoint(x: -450, y: 380))
        XCTAssertThrowsError(try CoordinateMapper.pixelPoint(screenPoint: ScreenPoint(x: 1, y: 700), in: frame))
    }
}
