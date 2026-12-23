import XCTest
@testable import AgentCUACore

final class FrameHubTests: XCTestCase {
    func testClosingSessionEndsFrameWaitPromptly() async throws {
        let hub = FrameHub()
        await hub.openSession("session")
        let waiter = Task {
            try await hub.frame(after: 1, sessionID: "session", maxLongEdge: 1000, timeoutMilliseconds: 700)
        }
        try await Task.sleep(for: .milliseconds(30))
        let closedAt = DispatchTime.now().uptimeNanoseconds
        await hub.closeSession("session")
        do {
            _ = try await waiter.value
            XCTFail("a closed session must end its pending frame wait")
        } catch let error as SessionError {
            XCTAssertEqual(error, .notFound)
        }
        let elapsed = DispatchTime.now().uptimeNanoseconds - closedAt
        XCTAssertLessThan(elapsed, 400_000_000)
    }
    func testLateFrameAfterCloseDoesNotRepopulateSession() async throws {
        let hub = FrameHub()
        await hub.openSession("session")
        await hub.publish(makeFrame(id: "before-close"), sessionID: "session")
        await hub.closeSession("session")
        await hub.publish(makeFrame(id: "late-frame", timestamp: 2), sessionID: "session")
        do {
            _ = try await hub.latestFrame(for: "session", maxLongEdge: 1000)
            XCTFail("a late capture callback must not restore a closed session's frame")
        } catch let error as FrameHubError {
            XCTAssertEqual(error, .noFrame)
        }
    }

    func testLatestFrameIsIsolatedBySessionAndClosedSessionIsCleared() async throws {
        let hub = FrameHub()
        let first = makeFrame(id: "frame-one")
        let other = makeFrame(id: "frame-other")
        await hub.openSession("session-one")
        await hub.openSession("session-two")
        await hub.publish(first, sessionID: "session-one")
        await hub.publish(other, sessionID: "session-two")

        let actual = try await hub.latestFrame(for: "session-one", maxLongEdge: 1000)
        XCTAssertEqual(actual.id, first.id)
        await hub.closeSession("session-one")
        do {
            _ = try await hub.latestFrame(for: "session-one", maxLongEdge: 1000)
            XCTFail("closed session must not retain a readable frame")
        } catch let error as FrameHubError {
            XCTAssertEqual(error, .noFrame)
        }
    }

    func testFrameStreamYieldsCurrentAndFutureFrames() async throws {
        let hub = FrameHub()
        let initial = makeFrame(id: "initial")
        await hub.openSession("session")
        await hub.publish(initial, sessionID: "session")
        let stream = await hub.frames(sessionID: "session")
        var iterator = stream.makeAsyncIterator()
        let initialFrame = await iterator.next()
        XCTAssertEqual(initialFrame?.id, "initial")

        let next = makeFrame(id: "next", timestamp: 2)
        await hub.publish(next, sessionID: "session")
        let nextFrame = await iterator.next()
        XCTAssertEqual(nextFrame?.id, "next")
        await hub.closeSession("session")
    }

    func testOutOfOrderPublishDoesNotRegressLatestFrame() async throws {
        let hub = FrameHub()
        let newer = makeFrame(id: "newer", timestamp: 20)
        let delayedOlder = makeFrame(id: "older", timestamp: 10)
        await hub.openSession("session")

        await hub.publish(newer, sessionID: "session")
        await hub.publish(delayedOlder, sessionID: "session")

        let actual = try await hub.latestFrame(for: "session", maxLongEdge: 1000)
        XCTAssertEqual(actual.id, "newer")
    }

    func testWaitForFreshFramePropagatesCancellation() async throws {
        let hub = FrameHub()
        await hub.openSession("session")
        let waiter = Task {
            try await hub.frame(after: DispatchTime.now().uptimeNanoseconds + 1_000_000_000,
                                sessionID: "session", maxLongEdge: 2048, timeoutMilliseconds: 500)
        }
        try await Task.sleep(for: .milliseconds(20))
        waiter.cancel()

        do {
            _ = try await waiter.value
            XCTFail("a cancelled frame wait should stop promptly")
        } catch is CancellationError {
            // Expected: cancellation must not turn the polling loop into a busy wait.
        }
    }

    private func makeFrame(id: String, timestamp: UInt64 = 1) -> FrameSnapshot {
        FrameSnapshot(id: id, capturedAtMonotonicNanoseconds: timestamp, pixelWidth: 10, pixelHeight: 10,
                      logicalBounds: ScreenRect(x: 0, y: 0, width: 10, height: 10), jpeg: Data([1]))
    }
}
