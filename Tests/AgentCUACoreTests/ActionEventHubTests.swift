import XCTest
@testable import AgentCUACore

final class ActionEventHubTests: XCTestCase {
    func testLateSubscriberReceivesLatestEventAndClosedSessionClearsIt() async throws {
        let hub = ActionEventHub()
        let started = makeEvent(id: "action", phase: .started)
        let completed = makeEvent(id: "action", phase: .completed)
        await hub.publish(started)
        await hub.publish(completed)

        let stream = await hub.events(sessionID: "session")
        var iterator = stream.makeAsyncIterator()
        let replayed = await iterator.next()

        XCTAssertEqual(replayed, completed)
        await hub.closeSession("session")
        let ended = await iterator.next()
        XCTAssertNil(ended)

        let reopenedStream = await hub.events(sessionID: "session")
        var reopenedIterator = reopenedStream.makeAsyncIterator()
        let fresh = makeEvent(id: "fresh", phase: .started)
        await hub.publish(fresh)
        let firstAfterClose = await reopenedIterator.next()
        XCTAssertEqual(firstAfterClose, fresh)
        await hub.closeSession("session")
    }

    func testBufferRetainsAllEventsFromOneMaximumSizeBatch() async throws {
        let hub = ActionEventHub()
        let stream = await hub.events(sessionID: "session")
        var iterator = stream.makeAsyncIterator()
        let expected = (0..<53).map { makeEvent(id: "event-\($0)", phase: $0.isMultiple(of: 2) ? .started : .completed) }

        for event in expected { await hub.publish(event) }

        var actual: [ActionEvent] = []
        for _ in expected {
            let event = await iterator.next()
            actual.append(try XCTUnwrap(event))
        }
        XCTAssertEqual(actual, expected)
        await hub.closeSession("session")
    }

    func testBufferRetainsProgressEventsForMaximumDragBatch() async throws {
        let hub = ActionEventHub()
        let stream = await hub.events(sessionID: "session")
        var iterator = stream.makeAsyncIterator()
        let expected = (0..<25).flatMap { action -> [ActionEvent] in
            let base = ActionEvent(actionID: "drag-\(action)", sessionID: "session", label: "Drag",
                                   screenPoint: nil, startScreenPoint: ScreenPoint(x: 0, y: 0),
                                   emittedAtMonotonicNanoseconds: 1, kind: .drag, phase: .started)
            let progress = (0...6).map { step in
                base.withUpdate(.progress, screenPoint: ScreenPoint(x: Double(step), y: 0),
                                emittedAtMonotonicNanoseconds: UInt64(step + 2))
            }
            return [base] + progress + [base.withUpdate(.completed, screenPoint: ScreenPoint(x: 6, y: 0),
                                                          emittedAtMonotonicNanoseconds: 10)]
        }
        for event in expected { await hub.publish(event) }
        var actual: [ActionEvent] = []
        for _ in expected { if let event = await iterator.next() { actual.append(event) } }
        XCTAssertEqual(actual, expected)
        await hub.closeSession("session")
    }

    private func makeEvent(id: String, phase: ActionEventPhase) -> ActionEvent {
        ActionEvent(actionID: id, sessionID: "session", label: "Click",
                    screenPoint: ScreenPoint(x: 20, y: 40), emittedAtMonotonicNanoseconds: 1,
                    kind: .click, phase: phase)
    }
}
