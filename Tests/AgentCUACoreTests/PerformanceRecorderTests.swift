import XCTest
@testable import AgentCUACore

final class PerformanceRecorderTests: XCTestCase {
    func testEmptySummaryHasNoPercentiles() async {
        let recorder = PerformanceRecorder()
        let summary = await recorder.summary(operation: "input_dispatch")

        XCTAssertEqual(summary.count, 0)
        XCTAssertNil(summary.p50)
        XCTAssertNil(summary.p95)
        XCTAssertEqual(summary.successCount, 0)
        XCTAssertEqual(summary.failureCount, 0)
    }

    func testSummaryReportsNearestRankPercentilesAndFailures() async {
        let recorder = PerformanceRecorder()
        for value in 1...20 {
            await recorder.record(PerformanceSample(operation: "input_dispatch",
                                                    elapsedMilliseconds: Double(value),
                                                    success: value != 4 && value != 20))
        }

        let summary = await recorder.summary(operation: "input_dispatch")
        XCTAssertEqual(summary.count, 20)
        XCTAssertEqual(summary.successCount, 18)
        XCTAssertEqual(summary.failureCount, 2)
        XCTAssertEqual(summary.p50, 10)
        XCTAssertEqual(summary.p95, 19)
        XCTAssertEqual(summary.minimum, 1)
        XCTAssertEqual(summary.maximum, 20)
    }

    func testSampleLimitAppliesIndependentlyToEachOperation() async {
        let recorder = PerformanceRecorder(sampleLimit: 3)
        for value in 1...5 {
            await recorder.record(PerformanceSample(operation: "frame", elapsedMilliseconds: Double(value), success: true))
        }
        await recorder.record(PerformanceSample(operation: "input", elapsedMilliseconds: 40, success: false))

        let frame = await recorder.summary(operation: "frame")
        let input = await recorder.summary(operation: "input")
        XCTAssertEqual(frame.count, 3)
        XCTAssertEqual(frame.minimum, 3)
        XCTAssertEqual(frame.maximum, 5)
        XCTAssertEqual(input.count, 1)
        XCTAssertEqual(input.failureCount, 1)
    }

    func testResetClearsEveryOperation() async {
        let recorder = PerformanceRecorder()
        await recorder.record(PerformanceSample(operation: "capture", elapsedMilliseconds: 4, success: true))
        await recorder.record(PerformanceSample(operation: "input", elapsedMilliseconds: 8, success: false))
        await recorder.reset()

        let summaries = await recorder.summaries()
        XCTAssertTrue(summaries.isEmpty)
    }

    func testInvalidDurationsAreIgnored() async {
        let recorder = PerformanceRecorder()
        await recorder.record(PerformanceSample(operation: "capture", elapsedMilliseconds: .nan, success: true))
        await recorder.record(PerformanceSample(operation: "capture", elapsedMilliseconds: -.infinity, success: false))

        let summary = await recorder.summary(operation: "capture")
        XCTAssertEqual(summary.count, 0)
    }
}
