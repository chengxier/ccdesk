import XCTest
@testable import AgentCUACore

final class TargetCatalogTests: XCTestCase {
    func testDisplayPixelDimensionsUseScreenCapturePointPixelScale() {
        let pixels = TargetCatalog.pixelDimensions(width: 1512, height: 982, pointPixelScale: 2)

        XCTAssertEqual(pixels.width, 3024)
        XCTAssertEqual(pixels.height, 1964)
    }

    func testInvalidScaleFallsBackToLogicalDimensions() {
        let pixels = TargetCatalog.pixelDimensions(width: 1512, height: 982, pointPixelScale: .nan)

        XCTAssertEqual(pixels.width, 1512)
        XCTAssertEqual(pixels.height, 982)
    }
}
