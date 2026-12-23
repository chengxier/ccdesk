import XCTest
@testable import AgentCUAApp

@MainActor
final class PreviewSetupGateTests: XCTestCase {
    func testCancelledSetupCannotPresentAfterDelayedWorkReturns() async throws {
        let gate = PreviewSetupGate<String>()
        let delayed = DelayedPreparation()
        var shown: [String] = []
        gate.start { await delayed.wait(); return "old" } present: { shown.append($0) }
        try await waitUntil { delayed.entered }
        gate.cancel()
        delayed.release()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertTrue(shown.isEmpty)
    }

    func testNewSessionSupersedesDelayedSetup() async throws {
        let gate = PreviewSetupGate<String>()
        let delayed = DelayedPreparation()
        var shown: [String] = []
        gate.start { await delayed.wait(); return "old" } present: { shown.append($0) }
        try await waitUntil { delayed.entered }
        gate.start { "new" } present: { shown.append($0) }
        try await waitUntil { shown == ["new"] }
        delayed.release()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(shown, ["new"])
    }

    private func waitUntil(_ predicate: @MainActor () -> Bool) async throws {
        for _ in 0..<100 {
            if predicate() { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Timed out waiting for setup")
        throw CancellationError()
    }
}

@MainActor
private final class DelayedPreparation {
    var entered = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        entered = true
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { continuation?.resume(); continuation = nil }
}
