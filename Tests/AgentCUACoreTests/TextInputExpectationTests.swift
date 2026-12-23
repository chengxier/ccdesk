import CoreFoundation
import XCTest
@testable import AgentCUACore

final class TextInputExpectationTests: XCTestCase {
    func testUTF16SelectionReplacesWholeEmojiAndPreservesSurroundingText() {
        XCTAssertEqual(TextInputExpectation.replacing(value: "A😀B", selection: CFRange(location: 1, length: 2),
                                                      with: "中文"), "A中文B")
        XCTAssertEqual(TextInputExpectation.replacing(value: "A😀B", selection: CFRange(location: 4, length: 0),
                                                      with: "!"), "A😀B!")
    }

    func testInvalidAndSplitSurrogateSelectionsAreNotUsedForVerification() {
        for range in [CFRange(location: -1, length: 0), CFRange(location: 0, length: 50),
                      CFRange(location: 2, length: 1), CFRange(location: Int.max, length: 1)] {
            XCTAssertNil(TextInputExpectation.replacing(value: "A😀B", selection: range, with: "x"))
        }
    }
}
