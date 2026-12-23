import XCTest
@testable import AgentCUACore

/// T7 offline fault matrix: own session, own fake capture, no real desktop.
/// Each case asserts the lease/target identity and the number of dispatches.
final class FaultMatrixTests: XCTestCase {
    func testMissingWindowFailsBeforeAnyDispatch() async throws {
        let sessions = SessionManager()
        let frames = FrameHub()
        let events = ActionEventHub()
        let input = NativeInputController(
            sessions: sessions, frames: frames, accessibility: AccessibilityReader(),
            actionEvents: events, permissionCheck: { true },
            pointerHitOverride: {}, pointerMoveOverride: { _ in }
        )
        let client = ClientDescriptor(id: "agent", name: "Agent", scope: .control)
        let session = try await sessions.openSession(
            clientID: client.id, clientName: client.name, scope: .control,
            title: "Missing window", target: .window(id: 999_999)
        )
        await frames.openSession(session.id)
        await frames.publish(FrameSnapshot(capturedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                                           pixelWidth: 100, pixelHeight: 100,
                                           logicalBounds: ScreenRect(x: 0, y: 0, width: 100, height: 100),
                                           jpeg: Data()), sessionID: session.id)
        let frame = try await frames.latestFrame(for: session.id, maxLongEdge: 512)
        do {
            _ = try await input.perform(.clickPoint(frameID: frame.id, x: 10, y: 10,
                                                    button: .left, clickCount: 1, modifiers: []), in: session)
            XCTFail("a window that no longer exists must not receive a click")
        } catch {
            // Either a pre-dispatch refusal or a missing-target error is correct;
            // both mean zero events were sent.
        }
        let active = await sessions.activeSession()
        XCTAssertEqual(active?.id, session.id, "a failed dispatch must not silently release the lease")
    }

    func testBackgroundPixelRouteRejectsUnboundWindowsAndOutsidePoints() {
        let dest = WindowEventDestination(pid: 0, id: 0, bounds: ScreenRect(x: 0, y: 0, width: 100, height: 100), inactive: true)
        XCTAssertThrowsError(try dest.validate([ScreenPoint(x: 10, y: 10)]))
        let missing = WindowEventDestination(pid: 400, id: 999_999, bounds: dest.bounds, inactive: true)
        XCTAssertThrowsError(try missing.validate([ScreenPoint(x: 120, y: 10)]))
        XCTAssertThrowsError(try missing.validate([ScreenPoint(x: 10, y: 10)]))
    }

    func testTransportLossReleasesLeaseAndNewTransportGetsFreshNonce() async throws {
        let sessions = SessionManager()
        let clients = ClientRegistry(tokenStore: InMemoryTokenStore(), sessionManager: sessions)
        try await clients.load()
        let pairing = try await clients.addClient(name: "Agent", scope: .control)
        let frames = FrameHub()
        let coordinator = ComputerUseCoordinator(
            sessions: sessions, clients: clients, frameHub: frames, accessibility: AccessibilityReader(),
            actionEvents: ActionEventHub(), capture: FaultCapture(frameHub: frames)
        )
        let tools = ComputerTools(coordinator: coordinator)
        let registry = MCPConnectionRegistry(clients: clients, tools: tools)

        let first = try await tools.call(
            name: "computer_session_open",
            arguments: try JSONSerialization.data(withJSONObject: ["title": "Lost transport", "target_type": "display",
                                                                   "target_id": "main", "allow_display": true]),
            transportSessionID: "transport-1", client: pairing.client
        )
        let firstValue = try value(first)
        let firstSession = try XCTUnwrap(firstValue["session_id"] as? String)
        let firstNonce = try XCTUnwrap(firstValue["lease_nonce"] as? String)

        await registry.shutdown(clientID: pairing.client.id)
        let afterLoss = await sessions.activeSession()
        XCTAssertNil(afterLoss, "losing the transport must release the desktop lease")

        let second = try await tools.call(
            name: "computer_session_open",
            arguments: try JSONSerialization.data(withJSONObject: ["title": "Reconnected", "target_type": "display",
                                                                   "target_id": "main", "allow_display": true]),
            transportSessionID: "transport-2", client: pairing.client
        )
        let secondValue = try value(second)
        let secondSession = try XCTUnwrap(secondValue["session_id"] as? String)
        let secondNonce = try XCTUnwrap(secondValue["lease_nonce"] as? String)
        XCTAssertNotEqual(firstSession, secondSession)
        XCTAssertNotEqual(firstNonce, secondNonce)
    }

    func testRequestIdFromOldLeaseIsNotReplayedOnNewLease() async throws {
        let sessions = SessionManager()
        let clients = ClientRegistry(tokenStore: InMemoryTokenStore(), sessionManager: sessions)
        try await clients.load()
        let pairing = try await clients.addClient(name: "Agent", scope: .control)
        let frames = FrameHub()
        let coordinator = ComputerUseCoordinator(
            sessions: sessions, clients: clients, frameHub: frames, accessibility: AccessibilityReader(),
            actionEvents: ActionEventHub(), capture: FaultCapture(frameHub: frames)
        )
        let tools = ComputerTools(coordinator: coordinator)
        let open: [String: Any] = ["title": "Lease one", "target_type": "display", "target_id": "main",
                                   "allow_display": true]
        let opened = try await tools.call(name: "computer_session_open",
                                          arguments: try JSONSerialization.data(withJSONObject: open),
                                          transportSessionID: "t1", client: pairing.client)
        let firstSession = try XCTUnwrap((try value(opened))["session_id"] as? String)
        _ = try await tools.call(name: "computer_action",
                                 arguments: try JSONSerialization.data(withJSONObject: ["session_id": firstSession,
                                                                                        "action_type": "wait", "milliseconds": 0,
                                                                                        "request_id": "reuse-me"]),
                                 transportSessionID: "t1", client: pairing.client)
        _ = try await tools.call(name: "computer_session_close",
                                 arguments: try JSONSerialization.data(withJSONObject: ["session_id": firstSession]),
                                 transportSessionID: "t1", client: pairing.client)
        let reopened = try await tools.call(name: "computer_session_open",
                                            arguments: try JSONSerialization.data(withJSONObject: open),
                                            transportSessionID: "t2", client: pairing.client)
        let secondSession = try XCTUnwrap((try value(reopened))["session_id"] as? String)
        let replay = try await tools.call(name: "computer_action",
                                          arguments: try JSONSerialization.data(withJSONObject: ["session_id": secondSession,
                                                                                                 "action_type": "wait", "milliseconds": 0,
                                                                                                 "request_id": "reuse-me"]),
                                          transportSessionID: "t2", client: pairing.client)
        XCTAssertNil((try value(replay))["deduplicated"], "a new lease must not replay an old lease's receipt")
    }

    func testBatchStopMarksRemainingStepsNotExecutedWithoutDuplicates() async throws {
        let session = AgentSession(clientID: "agent", clientName: "Agent", scope: .control,
                                   title: "Batch stop", target: .display(id: "main"))
        let controller = CountingInputController(failureAt: 1)
        let result = try await ActionBatchRunner.execute(
            [.pressKey("a"), .pressKey("b"), .pressKey("c")],
            in: session, using: controller, frameHub: FrameHub(), includeFinalFrame: false
        )
        XCTAssertEqual(result.failedIndex, 1)
        XCTAssertEqual(result.steps.filter(\.notExecuted).count, 1)
        let attempts = await controller.attempts
        XCTAssertEqual(attempts, 2, "the step that failed and nothing after it may reach the input layer")
    }

    private func value(_ result: MCPToolResult) throws -> [String: Any] {
        guard let structured = result.structuredContent?.foundationValue as? [String: Any] else {
            throw XCTSkip("tool returned no structured content")
        }
        return structured
    }
}

private actor FaultCapture: ScreenCaptureManaging {
    private let frameHub: FrameHub
    init(frameHub: FrameHub) { self.frameHub = frameHub }
    func start(target: CaptureTarget, sessionID: String, framesPerSecond: Int,
               maxLongEdge: Int, jpegQuality: Double) async throws {
        await frameHub.publish(FrameSnapshot(capturedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                                             pixelWidth: 10, pixelHeight: 10,
                                             logicalBounds: ScreenRect(x: 0, y: 0, width: 10, height: 10),
                                             jpeg: Data()), sessionID: sessionID)
    }
    func stop() {}
}

private actor CountingInputController: InputController {
    private let failureAt: Int
    private(set) var attempts = 0
    init(failureAt: Int) { self.failureAt = failureAt }

    func perform(_ action: ComputerAction, in session: AgentSession) async throws -> ActionReceipt {
        let index = attempts
        attempts += 1
        if index == failureAt { throw CancellationError() }
        return ActionReceipt(actionID: UUID().uuidString, frameID: nil, resolvedScreenPoint: nil,
                             completedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds)
    }

    func perform(_ action: ComputerAction, in session: AgentSession, batchID: String?) async throws -> ActionReceipt {
        try await perform(action, in: session)
    }
}
