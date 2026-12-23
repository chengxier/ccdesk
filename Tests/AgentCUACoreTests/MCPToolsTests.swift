import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import AgentCUACore

final class MCPToolsTests: XCTestCase {
    func testBatchItemsDescribeEverySupportedActionParameter() throws {
        let single = try XCTUnwrap(ComputerToolCatalog.definitions.first { $0.name == "computer_action" })
        let batch = try XCTUnwrap(ComputerToolCatalog.definitions.first { $0.name == "computer_batch" })
        let singleSchema = try XCTUnwrap(single.inputSchema.foundationValue as? [String: Any])
        let batchSchema = try XCTUnwrap(batch.inputSchema.foundationValue as? [String: Any])
        let batchProperties = try XCTUnwrap(batchSchema["properties"] as? [String: Any])
        let actions = try XCTUnwrap(batchProperties["actions"] as? [String: Any])
        let item = try XCTUnwrap(actions["items"] as? [String: Any])
        var expected = try XCTUnwrap(singleSchema["properties"] as? [String: Any])
        expected.removeValue(forKey: "session_id")
        // expect is a tool-level postcondition, not an action field; batch items
        // only describe the action itself.
        expected.removeValue(forKey: "expect")
        let actual = try XCTUnwrap(item["properties"] as? [String: Any])
        XCTAssertTrue(NSDictionary(dictionary: actual).isEqual(to: expected))
        XCTAssertEqual(item["required"] as? [String], ["action_type"])
        XCTAssertEqual(item["additionalProperties"] as? Bool, false)
    }
    func testScreenshotWaitsBrieflyForPostActionFrame() async throws {
        let stack = try await makeStack()
        let transport = try await stack.initialize()
        let opened = await stack.registry.handle(stack.request(body: ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": [
            "name": "computer_session_open", "arguments": ["title": "Fresh frame", "target_type": "display", "target_id": "main", "allow_display": true]
        ]], transportID: transport))
        let session = try XCTUnwrap((try toolResult(opened)["structuredContent"] as? [String: Any])?["session_id"] as? String)
        let action = await stack.registry.handle(stack.request(body: ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": [
            "name": "computer_action", "arguments": ["session_id": session, "action_type": "wait", "milliseconds": 0]
        ]], transportID: transport))
        let completion = try XCTUnwrap((try toolResult(action)["structuredContent"] as? [String: Any])?["completed_at_monotonic_ns"] as? NSNumber).uint64Value
        let publisher = Task {
            try await Task.sleep(for: .milliseconds(30))
            await stack.frameHub.publish(FrameSnapshot(id: "fresh", capturedAtMonotonicNanoseconds: completion + 1_000_000,
                pixelWidth: 1, pixelHeight: 1, logicalBounds: ScreenRect(x: 0, y: 0, width: 1, height: 1), jpeg: Data()), sessionID: session)
        }
        let shot = await stack.registry.handle(stack.request(body: ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": [
            "name": "computer_screenshot", "arguments": ["session_id": session]
        ]], transportID: transport))
        try await publisher.value
        let metadata = try XCTUnwrap(try toolResult(shot)["structuredContent"] as? [String: Any])
        XCTAssertEqual(metadata["frame_id"] as? String, "fresh")
        XCTAssertEqual(metadata["captured_before_last_action"] as? Bool, false)
        await stack.registry.shutdown()
    }
    func testScreenshotMarksFrameOlderThanLastAction() async throws {
        let stack = try await makeStack()
        let transport = try await stack.initialize()
        let opened = await stack.registry.handle(stack.request(body: ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": [
            "name": "computer_session_open", "arguments": ["title": "Freshness", "target_type": "display", "target_id": "main", "allow_display": true]
        ]], transportID: transport))
        let session = try XCTUnwrap((try toolResult(opened)["structuredContent"] as? [String: Any])?["session_id"] as? String)
        let action = await stack.registry.handle(stack.request(body: ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": [
            "name": "computer_action", "arguments": ["session_id": session, "action_type": "wait", "milliseconds": 0]
        ]], transportID: transport))
        let actionData = try toolResult(action)
        XCTAssertNotEqual(actionData["isError"] as? Bool, true)
        let screenshot = await stack.registry.handle(stack.request(body: ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": [
            "name": "computer_screenshot", "arguments": ["session_id": session]
        ]], transportID: transport))
        let metadata = try XCTUnwrap(try toolResult(screenshot)["structuredContent"] as? [String: Any])
        XCTAssertEqual(metadata["captured_before_last_action"] as? Bool, true)
        XCTAssertNotNil(metadata["freshness_warning"] as? String)
        let completion = try XCTUnwrap((actionData["structuredContent"] as? [String: Any])?["completed_at_monotonic_ns"] as? NSNumber).uint64Value
        await stack.frameHub.publish(FrameSnapshot(capturedAtMonotonicNanoseconds: completion + 1_000_000,
            pixelWidth: 1, pixelHeight: 1, logicalBounds: ScreenRect(x: 0, y: 0, width: 1, height: 1), jpeg: Data()), sessionID: session)
        let newer = await stack.registry.handle(stack.request(body: ["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": [
            "name": "computer_screenshot", "arguments": ["session_id": session]
        ]], transportID: transport))
        let newerMetadata = try XCTUnwrap(try toolResult(newer)["structuredContent"] as? [String: Any])
        XCTAssertEqual(newerMetadata["captured_before_last_action"] as? Bool, false)
        XCTAssertNil(newerMetadata["freshness_warning"])
        await stack.registry.shutdown()
    }
    func testTransportDeletedWhileSessionOpensReleasesDesktop() async throws {
        let sessions = SessionManager()
        let clients = ClientRegistry(tokenStore: InMemoryTokenStore(), sessionManager: sessions)
        try await clients.load()
        let pairing = try await clients.addClient(name: "Test Agent", scope: .control)
        let frames = FrameHub()
        let capture = DelayedCapture(frameHub: frames)
        let coordinator = ComputerUseCoordinator(sessions: sessions, clients: clients, frameHub: frames,
            accessibility: AccessibilityReader(), actionEvents: ActionEventHub(), capture: capture)
        let stack = TestMCPStack(registry: MCPConnectionRegistry(clients: clients, tools: ComputerTools(coordinator: coordinator)),
                                 bearerToken: pairing.bearerToken, frameHub: frames)
        let transport = try await stack.initialize()
        let request = stack.request(body: ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": [
            "name": "computer_session_open", "arguments": ["title": "Delayed", "target_type": "display", "target_id": "main", "allow_display": true]
        ]], transportID: transport)
        let open = Task { await stack.registry.handle(request) }
        for _ in 0..<100 {
            if await capture.started { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let started = await capture.started
        XCTAssertTrue(started)
        let deletion = MCPHTTPRequest(method: "DELETE", path: "/mcp", headers: [
            "Host": "127.0.0.1:43671", "Authorization": "Bearer \(pairing.bearerToken)", "Mcp-Session-Id": transport
        ], body: Data())
        let deleted = await stack.registry.handle(deletion)
        XCTAssertEqual(deleted.status, 200)
        await capture.resume()
        let opened = await open.value
        XCTAssertEqual(opened.status, 404)
        let active = await sessions.activeSession()
        XCTAssertNil(active)
        let stopped = await capture.stopped
        XCTAssertTrue(stopped)
        await stack.registry.shutdown()
    }
    func testInitializeAndToolListExposeAllTools() async throws {
        let stack = try await makeStack()
        let initialized = await stack.registry.handle(stack.request(body: [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "Test", "version": "1"]],
        ]))
        XCTAssertEqual(initialized.status, 200)
        let transportID = try XCTUnwrap(initialized.headers["Mcp-Session-Id"])
        let initResponse = try jsonObject(initialized.body)
        XCTAssertEqual((initResponse["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-11-25")

        let listed = await stack.registry.handle(stack.request(
            body: ["jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": [:]],
            transportID: transportID
        ))
        let response = try jsonObject(listed.body)
        let result = try XCTUnwrap(response["result"] as? [String: Any])
        let tools = try XCTUnwrap(result["tools"] as? [[String: Any]])
        XCTAssertEqual(Set(tools.compactMap { $0["name"] as? String }), Set([
            "computer_session_open", "computer_session_close", "computer_session_target", "computer_list_windows",
            "computer_screenshot", "computer_observe", "computer_zoom", "computer_cursor_position",
            "computer_accessibility_tree", "computer_action", "computer_batch",
            "computer_preview_stats", "computer_window_previews", "computer_browser", "computer_run",
        ]))
        let zoomTool = try XCTUnwrap(tools.first { ($0["name"] as? String) == "computer_zoom" })
        let zoomSchema = try XCTUnwrap(zoomTool["inputSchema"] as? [String: Any])
        XCTAssertEqual((zoomSchema["required"] as? [String])?.sorted(), ["frame_id", "region", "session_id"])
        let zoomProperties = try XCTUnwrap(zoomSchema["properties"] as? [String: Any])
        XCTAssertEqual((zoomProperties["region"] as? [String: Any])?["type"] as? String, "array")
        let actionTool = try XCTUnwrap(tools.first { ($0["name"] as? String) == "computer_action" })
        let actionSchema = try XCTUnwrap(actionTool["inputSchema"] as? [String: Any])
        let actionProperties = try XCTUnwrap(actionSchema["properties"] as? [String: Any])
        let actionType = try XCTUnwrap(actionProperties["action_type"] as? [String: Any])
        XCTAssertTrue((actionType["enum"] as? [String])?.contains("hold_key") == true)
        XCTAssertTrue((actionType["enum"] as? [String])?.contains("mouse_up") == true)
        XCTAssertEqual(listed.headers["Mcp-Protocol-Version"], "2025-11-25")
    }

    func testZoomUsesFullFrameCornerCoordinatesAndReturnsImageMetadata() async throws {
        let stack = try await makeStack()
        let transportID = try await stack.initialize()
        let opened = await stack.registry.handle(stack.request(body: [
            "jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": ["name": "computer_session_open", "arguments": [
                "title": "Zoom crop", "target_type": "display", "target_id": "main", "allow_display": true,
            ]],
        ], transportID: transportID))
        let openResult = try toolResult(opened)
        let sessionID = try XCTUnwrap((openResult["structuredContent"] as? [String: Any])?["session_id"] as? String)
        let frame = FrameSnapshot(capturedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                                  pixelWidth: 10, pixelHeight: 10,
                                  logicalBounds: ScreenRect(x: 0, y: 0, width: 10, height: 10),
                                  jpeg: try makeJPEG(width: 10, height: 10))
        await stack.frameHub.publish(frame, sessionID: sessionID)
        let screenshot = await stack.registry.handle(stack.request(body: [
            "jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": ["name": "computer_screenshot", "arguments": [
                "session_id": sessionID,
            ]],
        ], transportID: transportID))
        let screenshotResult = try toolResult(screenshot)
        let sourceFrameID = try XCTUnwrap((screenshotResult["structuredContent"] as? [String: Any])?["frame_id"] as? String)

        let zoomResponse = await stack.registry.handle(stack.request(body: [
            "jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": ["name": "computer_zoom", "arguments": [
                "session_id": sessionID, "frame_id": sourceFrameID, "region": [1, 2, 5, 7],
            ]],
        ], transportID: transportID))
        let zoomResult = try toolResult(zoomResponse)
        let metadata = try XCTUnwrap(zoomResult["structuredContent"] as? [String: Any])
        XCTAssertEqual(metadata["source_frame_id"] as? String, sourceFrameID)
        XCTAssertEqual((metadata["pixel_width"] as? NSNumber)?.intValue, 4)
        XCTAssertEqual((metadata["pixel_height"] as? NSNumber)?.intValue, 5)
        XCTAssertEqual(metadata["coordinate_note"] as? String,
                       "Input coordinates remain in the full source screenshot's pixel space.")
        XCTAssertEqual((zoomResult["content"] as? [[String: Any]])?.last?["type"] as? String, "image")
    }

    func testObserveOnlySessionRejectsInputAndSecondSessionGetsBusyError() async throws {
        let stack = try await makeStack(scope: .observe)
        let firstTransport = try await stack.initialize()
        let opened = await stack.registry.handle(stack.request(
            body: ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": [
                "name": "computer_session_open", "arguments": ["title": "Read screen", "target_type": "display", "target_id": "main", "allow_display": true],
            ]], transportID: firstTransport
        ))
        let openResult = try toolResult(opened)
        let sessionID = try XCTUnwrap((openResult["structuredContent"] as? [String: Any])?["session_id"] as? String)

        let denied = await stack.registry.handle(stack.request(
            body: ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": [
                "name": "computer_action", "arguments": [
                    "session_id": sessionID, "action_type": "click", "frame_id": "stale", "x": 1, "y": 1,
                ],
            ]], transportID: firstTransport
        ))
        let deniedResult = try toolResult(denied)
        XCTAssertEqual(deniedResult["isError"] as? Bool, true)

        let secondTransport = try await stack.initialize()
        let busy = await stack.registry.handle(stack.request(
            body: ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": [
                "name": "computer_session_open", "arguments": ["title": "Another task", "target_type": "display", "target_id": "main", "allow_display": true],
            ]], transportID: secondTransport
        ))
        let busyResult = try toolResult(busy)
        XCTAssertEqual(busyResult["isError"] as? Bool, true)
        let busyMessage = (busyResult["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
        XCTAssertTrue(busyMessage.lowercased().contains("in use"))
    }

    func testInvalidOriginAndForeignTransportSessionAreRejected() async throws {
        let stack = try await makeStack()
        let badOrigin = await stack.registry.handle(stack.request(
            body: ["jsonrpc": "2.0", "id": 1, "method": "initialize", "params": ["protocolVersion": "2025-11-25"]],
            origin: "https://attacker.example"
        ))
        XCTAssertEqual(badOrigin.status, 403)

        let transport = try await stack.initialize()
        let foreign = await stack.registry.handle(stack.request(
            body: ["jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": [:]],
            transportID: "not-a-session"
        ))
        XCTAssertEqual(foreign.status, 404)
        _ = transport
    }

    func testActionSchemaOffersPostconditionExpectation() throws {
        let action = try XCTUnwrap(ComputerToolCatalog.definitions.first { $0.name == "computer_action" })
        let schema = try XCTUnwrap(action.inputSchema.foundationValue as? [String: Any])
        let properties = try XCTUnwrap(schema["properties"] as? [String: Any])
        let expectation = try XCTUnwrap(properties["expect"] as? [String: Any])
        let fields = try XCTUnwrap(expectation["properties"] as? [String: Any])
        XCTAssertEqual(Set(fields.keys), ["element_ref", "field_value", "selected", "sheet_visible"])
        let batch = try XCTUnwrap(ComputerToolCatalog.definitions.first { $0.name == "computer_batch" })
        let batchSchema = try XCTUnwrap(batch.inputSchema.foundationValue as? [String: Any])
        let batchProps = try XCTUnwrap(batchSchema["properties"] as? [String: Any])
        let actions = try XCTUnwrap(batchProps["actions"] as? [String: Any])
        let item = try XCTUnwrap(actions["items"] as? [String: Any])
        let itemProps = try XCTUnwrap(item["properties"] as? [String: Any])
        XCTAssertNil(itemProps["expect"], "batch items must not advertise a postcondition the runner does not evaluate")
    }

    func testReceiptVerdictKeepsIdentityAndCarriesEvidence() {
        let receipt = ActionReceipt(actionID: "act-1", requestID: "lease-1/1", targetGeneration: 3,
                                    frameID: "frame", resolvedScreenPoint: ScreenPoint(x: 10, y: 20),
                                    completedAtMonotonicNanoseconds: 7,
                                    route: .windowAXPress, dispatch: .sent, effect: .unknown,
                                    reason: "postcondition_not_evaluated", next: "observe")
        let verdict = receipt.withVerdict(effect: .verified, reason: nil, next: "none",
                                          evidence: ["ax_readback@sample2"])
        XCTAssertEqual(verdict.actionID, receipt.actionID)
        XCTAssertEqual(verdict.requestID, receipt.requestID)
        XCTAssertEqual(verdict.targetGeneration, receipt.targetGeneration)
        XCTAssertEqual(verdict.effect, .verified)
        XCTAssertNil(verdict.reason)
        XCTAssertEqual(verdict.next, "none")
        XCTAssertEqual(verdict.evidence, ["ax_readback@sample2"])
    }

    func testRequestIDRejectsDifferentArgumentsAndDeduplicatesIdenticalOnes() async throws {
        let stack = try await makeStack()
        let transport = try await stack.initialize()
        let opened = await stack.registry.handle(stack.request(body: ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": [
            "name": "computer_session_open", "arguments": ["title": "Idempotency", "target_type": "display", "target_id": "main", "allow_display": true]
        ]], transportID: transport))
        let session = try XCTUnwrap((try toolResult(opened)["structuredContent"] as? [String: Any])?["session_id"] as? String)
        let first = await stack.registry.handle(stack.request(body: ["jsonrpc": "2.0", "id": 3, "method": "tools/call", "params": [
            "name": "computer_action", "arguments": ["session_id": session, "action_type": "wait", "milliseconds": 0, "request_id": "r-1"]
        ]], transportID: transport))
        let firstValue = try toolResult(first)
        XCTAssertNotEqual(firstValue["isError"] as? Bool, true)
        let replay = await stack.registry.handle(stack.request(body: ["jsonrpc": "2.0", "id": 4, "method": "tools/call", "params": [
            "name": "computer_action", "arguments": ["session_id": session, "action_type": "wait", "milliseconds": 0, "request_id": "r-1"]
        ]], transportID: transport))
        let replayValue = try toolResult(replay)
        XCTAssertEqual((replayValue["structuredContent"] as? [String: Any])?["deduplicated"] as? Bool, true)
        let conflict = await stack.registry.handle(stack.request(body: ["jsonrpc": "2.0", "id": 5, "method": "tools/call", "params": [
            "name": "computer_action", "arguments": ["session_id": session, "action_type": "wait", "milliseconds": 10, "request_id": "r-1"]
        ]], transportID: transport))
        let conflictValue = try toolResult(conflict)
        XCTAssertEqual(conflictValue["isError"] as? Bool, true)
        let message = (conflictValue["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
        XCTAssertTrue(message.contains("request_id_reused"), message)
        await stack.registry.shutdown()
    }

    func testEvictedRequestIDIsNotDispatchedAgain() async throws {
        let stack = try await makeStack(receiptCapacity: 2)
        let transport = try await stack.initialize()
        let opened = await stack.registry.handle(stack.request(body: ["jsonrpc": "2.0", "id": 2, "method": "tools/call", "params": [
            "name": "computer_session_open", "arguments": ["title": "Eviction", "target_type": "display", "target_id": "main", "allow_display": true]
        ]], transportID: transport))
        let session = try XCTUnwrap((try toolResult(opened)["structuredContent"] as? [String: Any])?["session_id"] as? String)
        for (index, requestID) in ["a", "b", "c"].enumerated() {
            let response = await stack.registry.handle(stack.request(body: ["jsonrpc": "2.0", "id": 10 + index, "method": "tools/call", "params": [
                "name": "computer_action", "arguments": ["session_id": session, "action_type": "wait", "milliseconds": 0, "request_id": requestID]
            ]], transportID: transport))
            XCTAssertNotEqual(try toolResult(response)["isError"] as? Bool, true)
        }
        let retry = await stack.registry.handle(stack.request(body: ["jsonrpc": "2.0", "id": 20, "method": "tools/call", "params": [
            "name": "computer_action", "arguments": ["session_id": session, "action_type": "wait", "milliseconds": 0, "request_id": "a"]
        ]], transportID: transport))
        let retryValue = try toolResult(retry)
        XCTAssertEqual(retryValue["isError"] as? Bool, true)
        let message = (retryValue["content"] as? [[String: Any]])?.first?["text"] as? String ?? ""
        XCTAssertTrue(message.contains("receipt_expired"), message)
        // "b" is still cached and replays without a second dispatch.
        let cached = await stack.registry.handle(stack.request(body: ["jsonrpc": "2.0", "id": 21, "method": "tools/call", "params": [
            "name": "computer_action", "arguments": ["session_id": session, "action_type": "wait", "milliseconds": 0, "request_id": "b"]
        ]], transportID: transport))
        let cachedValue = try toolResult(cached)
        XCTAssertEqual((cachedValue["structuredContent"] as? [String: Any])?["deduplicated"] as? Bool, true)
        await stack.registry.shutdown()
    }

    func testWebNavigationRejectsCredentialsAndLocalFiles() throws {
        for u in ["file:///a", "test", "javascript:void(0)", "https://x:y@example.com", "data:text/html,no"] {
            XCTAssertThrowsError(try BrowserCommand.checkedURL(u))
        }
        XCTAssertEqual(try BrowserCommand.checkedURL("https://example.org/test").host, "example.org")
        XCTAssertEqual(try BrowserCommand.checkedURL("http://127.0.0.1:8765/").port, 8765)
    }

    func testHiddenTabRejectedBeforeRenderingForInvalidRequests() async throws {
        for scope: ClientScope in [.observe, .control] {
            let stack = try await makeStack(scope: scope)
            let transport = try await stack.initialize()
            var cases: [[String:Any]] = [
                ["operation":"open","url":"file:///a","title":"Invalid"],
                ["operation":"open","url":"https://example.org/","title":"Extra","script":"alert(1)"],
                ["operation":"new_tab","url":"https://example.org/"],
                ["operation":"state","session_id":"unknown"],
                ["operation":"click","ref":"a"],
                ["operation":"scroll","pixels":99999],
                ["operation":"select","tab_id":"unknown"],
            ]
            if scope == .observe { cases.append(["operation":"open","url":"https://example.org/","title":"No control"]) }
            for args in cases {
                let response = await stack.registry.handle(stack.request(body:[
                    "jsonrpc":"2.0","id":3,"method":"tools/call","params":["name":"computer_browser","arguments":args]
                ], transportID: transport))
                XCTAssertEqual(try toolResult(response)["isError"] as? Bool, true)
            }
            await stack.registry.shutdown()
        }
    }

    func testSessionWidgetIsServedOnlyForTheRegisteredURI() async throws {
        let stack = try await makeStack()
        let transport = try await stack.initialize()
        let list = await stack.registry.handle(stack.request(body: [
            "jsonrpc":"2.0","id":2,"method":"tools/list"
        ], transportID:transport))
        let tools = try XCTUnwrap(try toolResult(list)["tools"] as? [[String:Any]])
        let associated = tools.filter { $0["_meta"] != nil }
        XCTAssertEqual(associated.count, 1)
        let open = try XCTUnwrap(associated.first)
        XCTAssertEqual(open["name"] as? String, "computer_session_open")
        let meta = try XCTUnwrap(open["_meta"] as? [String:Any])
        let ui = try XCTUnwrap(meta["ui"] as? [String:Any])
        XCTAssertEqual(ui["resourceUri"] as? String, SessionWidget.uri)
        let read = await stack.registry.handle(stack.request(body:[
            "jsonrpc":"2.0","id":3,"method":"resources/read","params":["uri":SessionWidget.uri]
        ],transportID:transport))
        let content = try XCTUnwrap(try toolResult(read)["contents"] as? [[String:Any]])
        let resource = try XCTUnwrap(content.first)
        XCTAssertEqual(resource["mimeType"] as? String, "text/html;profile=mcp-app")
        let html = try XCTUnwrap(resource["text"] as? String)
        XCTAssertTrue(html.contains("preview_only:true"))
        XCTAssertFalse(html.contains("Authorization"))
        let wrong = await stack.registry.handle(stack.request(body:[
            "jsonrpc":"2.0","id":4,"method":"resources/read","params":["uri":"file:///nonexistent"]
        ],transportID:transport))
        let error = try XCTUnwrap(try jsonObject(wrong.body)["error"] as? [String:Any])
        XCTAssertEqual(error["code"] as? Int, -32002)
        await stack.registry.shutdown()
    }

    func testWidgetCanOnlyReadANamedWindowAtTheExpectedGeneration() async throws {
        let stack = try await makeStack()
        let transport = try await stack.initialize()
        let second = try await stack.initialize()
        let launch = await stack.registry.handle(stack.request(body:["jsonrpc":"2.0","id":2,"method":"tools/call",
            "params":["name":"computer_session_open","arguments":["title":"Widget","target_type":"window","target_id":"42"]]
        ], transportID:transport))
        let state = try XCTUnwrap(try toolResult(launch)["structuredContent"] as? [String:Any])
        let sid = try XCTUnwrap(state["session_id"] as? String)
        XCTAssertEqual(state["target_id"] as? String, "42")
        for (id, gen) in [(transport, nil), (second, 1), (transport, 2), (transport, 1)] as [(String, Int?)] {
            var args: [String:Any] = ["session_id":sid, "preview_only":true]
            args["target_generation"] = gen
            let response = await stack.registry.handle(stack.request(body:["jsonrpc":"2.0","id":3,"method":"tools/call",
                "params":["name":"computer_screenshot","arguments":args]
            ], transportID:id))
            let result = try toolResult(response)
            if id == transport && gen == 1 {
                let fields = try XCTUnwrap(result["structuredContent"] as? [String:Any])
                XCTAssertNil(fields["foreground_app"])
                XCTAssertNil(fields["frame_id"])
                XCTAssertEqual((fields["session_target"] as? [String:Any])?["window_id"] as? Int, 42)
            } else {
                XCTAssertEqual(result["isError"] as? Bool, true)
            }
        }
        // A widget cannot take an unlisted window, escalate to a display,
        // replay a stale choice, or operate through a different connection.
        for (id, kind, gen) in [(transport,"window",nil), (second,"window",1),
                                 (transport,"window",2), (transport,"display",1),
                                 (transport,"window",1)] as [(String,String,Int?)] {
            var args: [String:Any] = ["session_id":sid,"preview_only":true,"target_type":kind,"target_id":"43"]
            args["target_generation"] = gen
            let response = await stack.registry.handle(stack.request(body:["jsonrpc":"2.0","id":5,"method":"tools/call",
                "params":["name":"computer_session_target","arguments":args]
            ], transportID:id))
            XCTAssertEqual(try toolResult(response)["isError"] as? Bool, true)
        }
        await stack.registry.shutdown()
    }

    private func makeStack(scope: ClientScope = .control, receiptCapacity: Int = 200) async throws -> TestMCPStack {
        let sessions = SessionManager()
        let clients = ClientRegistry(tokenStore: InMemoryTokenStore(), sessionManager: sessions)
        try await clients.load()
        let pairing = try await clients.addClient(name: "Test Agent", scope: scope)
        let frameHub = FrameHub()
        let coordinator = ComputerUseCoordinator(
            sessions: sessions, clients: clients, frameHub: frameHub, accessibility: AccessibilityReader(),
            actionEvents: ActionEventHub(), capture: FakeCapture(frameHub: frameHub)
        )
        let tools = ComputerTools(coordinator: coordinator, receiptCapacity: receiptCapacity)
        return TestMCPStack(registry: MCPConnectionRegistry(clients: clients, tools: tools),
                            bearerToken: pairing.bearerToken, frameHub: frameHub)
    }

    private func makeJPEG(width: Int, height: Int) throws -> Data {
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let context = try XCTUnwrap(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                              bytesPerRow: 0, space: colorSpace,
                                              bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        let image = try XCTUnwrap(context.makeImage())
        let output = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(output as CFMutableData, "public.jpeg" as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        return output as Data
    }

    private func jsonObject(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private func toolResult(_ response: MCPHTTPResponse) throws -> [String: Any] {
        let envelope = try jsonObject(response.body)
        return try XCTUnwrap(envelope["result"] as? [String: Any])
    }
}

private struct TestMCPStack {
    let registry: MCPConnectionRegistry
    let bearerToken: String
    let frameHub: FrameHub

    func request(body: [String: Any], transportID: String? = nil,
                 origin: String? = "http://localhost") -> MCPHTTPRequest {
        var headers = [
            "Host": "127.0.0.1:43671",
            "Authorization": "Bearer \(bearerToken)",
            "Content-Type": "application/json; charset=utf-8",
            "Accept": "application/json, text/event-stream",
        ]
        if let transportID { headers["Mcp-Session-Id"] = transportID }
        if let origin { headers["Origin"] = origin }
        let data = (try? JSONSerialization.data(withJSONObject: body)) ?? Data()
        return MCPHTTPRequest(method: "POST", path: "/mcp", headers: headers, body: data)
    }

    func initialize() async throws -> String {
        let response = await registry.handle(request(body: [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "Test", "version": "1"]],
        ]))
        return try XCTUnwrap(response.headers["Mcp-Session-Id"])
    }
}

private actor FakeCapture: ScreenCaptureManaging {
    private let frameHub: FrameHub

    init(frameHub: FrameHub) { self.frameHub = frameHub }

    func start(target: CaptureTarget, sessionID: String, framesPerSecond: Int,
               maxLongEdge: Int, jpegQuality: Double) async throws {
        await frameHub.publish(
            FrameSnapshot(capturedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
                          pixelWidth: 1, pixelHeight: 1,
                          logicalBounds: ScreenRect(x: 0, y: 0, width: 1, height: 1), jpeg: Data()),
            sessionID: sessionID
        )
    }
    func stop() {}
}

private actor DelayedCapture: ScreenCaptureManaging {
    private let frameHub: FrameHub
    private(set) var started = false
    private(set) var stopped = false
    private var continuation: CheckedContinuation<Void, Never>?
    init(frameHub: FrameHub) { self.frameHub = frameHub }
    func start(target: CaptureTarget, sessionID: String, framesPerSecond: Int,
               maxLongEdge: Int, jpegQuality: Double) async throws {
        started = true
        await withCheckedContinuation { continuation = $0 }
        await frameHub.publish(FrameSnapshot(capturedAtMonotonicNanoseconds: DispatchTime.now().uptimeNanoseconds,
            pixelWidth: 1, pixelHeight: 1, logicalBounds: ScreenRect(x: 0, y: 0, width: 1, height: 1), jpeg: Data()), sessionID: sessionID)
    }
    func resume() { continuation?.resume(); continuation = nil }
    func stop() { stopped = true }
}
