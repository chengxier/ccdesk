import XCTest
@testable import AgentCUACore

final class BackgroundHitWarmupTests: XCTestCase {
    func testElapsedCaptureTimeCountsTowardColdWindowBudget() {
        var warmup = BackgroundHitWarmup()
        let start = ContinuousClock.now
        warmup.record(17, sessionID: "a", now: start)
        XCTAssertEqual(warmup.remaining(17, sessionID: "a", now: start + .milliseconds(25)), .milliseconds(17))
        XCTAssertEqual(warmup.remaining(17, sessionID: "a", now: start + .seconds(1)), .zero)
    }

    func testNoCrossWindowOrSessionCredit() {
        var warmup = BackgroundHitWarmup()
        let start = ContinuousClock.now
        warmup.record(17, sessionID: "a", now: start)
        let later = start + .seconds(1)
        XCTAssertEqual(warmup.remaining(18, sessionID: "a", now: later), BackgroundHitWarmup.budget)
        XCTAssertEqual(warmup.remaining(17, sessionID: "b", now: later), BackgroundHitWarmup.budget)
        warmup.record(17, sessionID: "b", now: later)
        XCTAssertEqual(warmup.remaining(17, sessionID: "a", now: later), BackgroundHitWarmup.budget)
    }
}
