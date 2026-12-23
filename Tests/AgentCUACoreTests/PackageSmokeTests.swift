import XCTest
@testable import AgentCUACore

final class PackageSmokeTests: XCTestCase {
    func testVersion() {
        XCTAssertEqual(AgentCUACore.version, "0.6.0")
    }
}
