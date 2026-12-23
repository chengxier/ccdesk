import CoreFoundation
import CryptoKit
import Foundation

public enum ComputerToolCatalog {
    public static let definitions: [MCPToolDefinition] = [
        MCPToolDefinition(
            name: "computer_run",
            description: "For known labels send the entire sequence now, without a separate read. One background call opens a window, runs ordered steps with fresh exact labels, and closes on completion or error. Use window_id or unique app plus optional window_title. Example steps [{\"expect\":\"Ready\"},{\"click\":\"Start\"},{\"expect\":\"Running\"}]. Stops on mismatch. Only verified labels prove the outcome. Do not replay uncertain input.",
            inputSchema: objectSchema(properties: [
                "request_id": stringProperty("New unique identifier per task. Reuse only for identical transport retries."),
                "window_id": integerProperty("Known on-screen window number.", minimum: 1, maximum: 4294967295),
                "app": stringProperty("Exact app name if window_id is unknown."),
                "window_title": stringProperty("Exact window title for disambiguation."),
                "title": stringProperty("Short purpose for the preview."),
                "steps": .object(["type": .string("array"), "minItems": .number(1), "maxItems": .number(16),
                    "items": objectSchema(properties: [
                        "expect": stringProperty("Verify a full label or a separately delimited numeric value. Prefer the full label, including its heading."),
                        "click": stringProperty("Click one exact unique label."),
                        "fill": stringProperty("Exact editable field label. Include text."),
                        "text": stringProperty("Full replacement value for fill."),
                        "read": .object(["type": .string("boolean"), "description": .string("true for compact visible labels.")]),
                        "window_id": integerProperty("Switch to this authorized window.", minimum: 1, maximum: 4294967295)
                    ], required: [])]),
                "keep_open": .object(["type": .string("boolean"), "description": .string("Omit for planned tasks. Only true for interactive follow-up. Continue on this same window or explicitly close.")])
            ], required: ["request_id", "steps"])
        ),
        MCPToolDefinition(
            name: "computer_browser",
            description: "Open an isolated hidden WebKit tab with a client-scoped preview. Use open with title and URL for a new lease. Read page.document for text and element refs. Use session_id for all subsequent calls, tab_id and target_generation for mutations. Pass the current tab_id to new_tab. At most five tabs share an ephemeral store within one session. A state replaces old element refs. new_tab opens and selects a tab. select takes the destination tab_id. close_tab closes an inactive tab. Use computer_session_close to discard all tabs. No access to existing browser profiles, local files or desktop input.",
            inputSchema: objectSchema(properties: [
                "operation": .object(["type":.string("string"), "enum": .array(BrowserCommand.Operation.allCases.map { .string($0.rawValue) })]),
                "title": stringProperty("Short purpose for the new browser session."),
                "url": stringProperty("HTTP or HTTPS URL for open, new_tab or navigate."),
                "session_id": stringProperty("Current browser session."),
                "tab_id": stringProperty("Active tab id, or the destination for select or close_tab."),
                "target_generation": integerProperty("Current session generation. Required for changes.", minimum: 1, maximum: 2147483647),
                "ref": stringProperty("Latest element ref for click, move, hover, fill, choose, check or uncheck. With scroll, target a scrollable ancestor. Do not replay an uncertain input."),
                "text": stringProperty("Text for fill, or an exact unique label or value for choose in a single select."),
                "pixels": integerProperty("Relative vertical scroll, positive down.", minimum: -8000, maximum: 8000),
            ], required: ["operation"])
        ),
        MCPToolDefinition(
            name: "computer_session_open",
            description: "Start a visible computer-use session for this agent. Only one agent session can own the Mac desktop at a time.",
            inputSchema: objectSchema(
                properties: [
                    "title": .object(["type": .string("string"), "description": .string("Short task title shown in the live PIP.")]),
                    "target_type": .object(["type": .string("string"), "enum": .array([.string("display"), .string("window")])]),
                    "target_id": .object(["type": .string("string"), "description": .string("Display ID or on-screen window ID from computer_list_windows.")]),
                    "delivery_mode": .object(["type": .string("string"), "enum": .array([.string("background"), .string("foreground")]),
                                              "description": .string("background (default) posts events straight to the target process without raising or activating it, so the user keeps their own frontmost window and watches in the live preview. foreground permits initial activation for this task. If the user switches away, wait for the target to regain focus.")]),
                    "allow_display": .object(["type": .string("boolean"),
                                              "description": .string("Required for target_type=display. A display session captures the whole screen, including whichever app the user has in front, so it is refused by default for tasks that name one application.")]),
                ], required: ["title", "target_type", "target_id"]
            )
        ),
        MCPToolDefinition(
            name: "computer_session_close",
            description: "End this agent's computer-use session and release the desktop lease.",
            inputSchema: objectSchema(properties: ["session_id": stringProperty("Application session identifier.")], required: ["session_id"])
        ),
        MCPToolDefinition(
            name: "computer_session_target",
            description: "Move this session to another window or display without giving up the lease. Held mouse buttons and keys are released, up to five window streams stay warm, and target_generation increases; frame IDs and element_refs from the old target become invalid, so observe again before acting. A display target needs allow_display=true.",
            inputSchema: objectSchema(
                properties: [
                    "session_id": stringProperty("Application session identifier."),
                    "preview_only": .object(["type": .string("boolean"), "description": .string("Widget only. Switch to a prewarmed background window without acknowledging it for the agent.")]),
                    "target_generation": integerProperty("Expected current generation. Required for widget switches.", minimum: 1, maximum: 2147483647),
                    "target_type": .object(["type": .string("string"), "enum": .array([.string("display"), .string("window")])]),
                    "target_id": .object(["type": .string("string"), "description": .string("Display ID or on-screen window ID from computer_list_windows.")]),
                    "allow_display": .object(["type": .string("boolean"),
                                              "description": .string("Required when target_type=display: a display target captures the whole screen, including whichever app the user has in front.")]),
                ], required: ["session_id", "target_type", "target_id"]
            )
        ),
        MCPToolDefinition(
            name: "computer_window_previews",
            description: "Keep up to four additional window IDs live beside the selected window in PiP. Returns thumbnails in order without changing the active input target. Switch with computer_session_target and observe before acting. Omit window_ids to list warm windows.",
            inputSchema: objectSchema(properties: [
                "session_id": stringProperty("Application session identifier."),
                "window_ids": .object(["type": .string("array"), "items": .object(["type": .string("integer")]),
                                       "maxItems": .number(Double(WindowCapturePool.capacity - 1)), "uniqueItems": .bool(true)]),
                "include_images": .object(["type": .string("boolean"), "description": .string("Include a small preview image per window (default true).")]),
            ], required: ["session_id"])
        ),
        MCPToolDefinition(
            name: "computer_list_windows",
            description: "Find a window ID when the target is ambiguous. Pass app to return only one application's windows; the full list is large. If another agent owns the desktop, the request is refused.",
            inputSchema: objectSchema(properties: [
                "session_id": stringProperty("Optional application session identifier when the session is already open."),
                "app": stringProperty("Optional application name filter (for example \"CUA Fixture\"). Case-insensitive substring match."),
            ], required: [])
        ),
        MCPToolDefinition(
            name: "computer_screenshot",
            description: "Return the latest captured image with frame ID and coordinate geometry.",
            inputSchema: objectSchema(properties: [
                "preview_only": .object(["type":.string("boolean"), "description":.string("Read-only session widget preview. Does not acknowledge a target switch.")]),
                "target_generation": integerProperty("Expected target generation, required for preview_only.", minimum: 1, maximum: 2147483647),
                "session_id": stringProperty("Application session identifier."),
                "max_long_edge": integerProperty("Maximum screenshot edge in pixels, from 320 to 2560.", minimum: 320, maximum: 2560),
            ], required: ["session_id"])
        ),
        MCPToolDefinition(
            name: "computer_observe",
            description: "Return the latest screenshot and actionable accessibility elements together. If screenshot.captured_before_last_action is true, observe again before using that image to verify the action. Prefer element_ref when the fresh tree unambiguously identifies the target; after acting, observe again and verify the requested change. If the tree clearly proves the outcome, no separate vision description is needed; use vision when the tree is missing, ambiguous or insufficient. A successful input receipt alone does not prove the UI changed. A window session reports only its window; a display session reports every visible application and each element names its app, so pass app to restrict the tree to the task's application.",
            inputSchema: objectSchema(properties: [
                "session_id": stringProperty("Application session identifier."),
                "max_long_edge": integerProperty("Maximum screenshot edge in pixels, from 320 to 2560.", minimum: 320, maximum: 2560),
                "max_elements": integerProperty("Maximum number of actionable accessibility elements, from 1 to 500.", minimum: 1, maximum: 500),
                "app": stringProperty("Optional application name filter (for example “Gemini”). Only elements owned by a matching app are returned; recommended whenever the session is display-scoped."),
            ], required: ["session_id"])
        ),
        MCPToolDefinition(
            name: "computer_preview_stats",
            description: "Report what the live preview stream is actually receiving for this session: total frames, frames per second over the last two seconds, age of the newest frame, and the p95 gap between frames.",
            inputSchema: objectSchema(properties: ["session_id": stringProperty("Application session identifier.")],
                                      required: ["session_id"])
        ),
        MCPToolDefinition(
            name: "computer_zoom",
            description: "Return a high-resolution crop of a region in a screenshot. region is [x0, y0, x1, y1] in full source screenshot pixels; later actions still use the source frame_id and full-image coordinates.",
            inputSchema: objectSchema(properties: [
                "session_id": stringProperty("Application session identifier."),
                "frame_id": stringProperty("Source screenshot frame ID."),
                "region": .object(["type": .string("array"), "description": .string("[x0, y0, x1, y1] in the full screenshot pixel space."),
                                    "items": .object(["type": .string("number")]),
                                    "minItems": .number(4), "maxItems": .number(4)]),
            ], required: ["session_id", "frame_id", "region"])
        ),
        MCPToolDefinition(
            name: "computer_cursor_position",
            description: "Return the independent window cursor (initially centered) or, for display sessions, the macOS pointer position in the latest screenshot's pixel coordinate space and its frame ID.",
            inputSchema: objectSchema(properties: [
                "session_id": stringProperty("Application session identifier."),
            ], required: ["session_id"])
        ),
        MCPToolDefinition(
            name: "computer_accessibility_tree",
            description: "Read visible, labeled, actionable accessibility elements for the active target. Element references expire when a newer tree is requested. A display-scoped session includes every visible application; each element names its app, and app restricts the result to one application.",
            inputSchema: objectSchema(properties: [
                "session_id": stringProperty("Application session identifier."),
                "max_elements": integerProperty("Maximum number of labeled elements to return.", minimum: 1, maximum: 500),
                "app": stringProperty("Optional application name filter (for example “Finder”). Only elements owned by a matching app are returned."),
            ], required: ["session_id"])
        ),
        MCPToolDefinition(
            name: "computer_action",
            description: "Perform one desktop action. Pass request_id to make retries idempotent: the same id with the same arguments returns the original receipt instead of dispatching again. Pass expect to have the server verify a postcondition after dispatch (field value, selected state or a visible sheet) and report effect=verified/mismatch instead of unknown. Moving while a mouse button is held continues that drag. Coordinate actions must use the frame_id of the screenshot they were planned from. delivery_mode overrides the session default for this one action, but only in the direction the session already opted into.",
            inputSchema: objectSchema(properties: actionProperties.merging([
                "session_id": stringProperty("Application session identifier."),
                "expect": .object([
                    "type": .string("object"),
                    "description": .string("Postcondition to read back after dispatch. The server polls the accessibility tree for up to 800 ms and reports effect=verified, mismatch or unknown; it never re-dispatches."),
                    "properties": .object([
                        "element_ref": stringProperty("Element reference to read (required for field_value/selected)."),
                        "field_value": stringProperty("Expected AXValue of that element."),
                        "selected": .object(["type": .string("boolean"), "description": .string("Expected AXSelected state of that element.")]),
                        "sheet_visible": stringProperty("Expected sheet/dialog title substring on the target window (empty string matches any sheet)."),
                    ]),
                ]),
            ]) { _, new in new }, required: ["session_id", "action_type"])
        ),
        MCPToolDefinition(
            name: "computer_batch",
            description: "Perform up to 25 ordered actions in one tool call. Stops at the first failure and marks remaining actions unexecuted. Set include_final_screenshot=true to return a fresh final screenshot plus final_accessibility text; if these clearly verify the requested result, no separate observe call is needed.",
            inputSchema: objectSchema(properties: [
                "session_id": stringProperty("Application session identifier."),
                "actions": .object(["type": .string("array"), "minItems": .number(1), "maxItems": .number(25),
                                    "items": objectSchema(properties: actionProperties, required: ["action_type"])]),
                "include_final_screenshot": .object(["type": .string("boolean")]),
                "request_id": .object(["type": .string("string"),
                                       "description": .string("Idempotency key for the whole batch: repeating it returns the first result instead of running the actions again.")]),
            ], required: ["session_id", "actions"])
        ),
    ]

    private static let actionProperties: [String: JSONValue] = [
                "request_id": .object(["type": .string("string"),
                                       "description": .string("Caller-chosen idempotency key. Retrying the same id on the same session returns the first receipt (deduplicated=true) instead of dispatching the input again.")]),
                "delivery_mode": .object(["type": .string("string"),
                                          "enum": .array([.string("background"), .string("foreground")]),
                                          "description": .string("Choose background for a window. Only sessions opened in foreground may take focus. A window click first tries AX and then window-addressed input when no AX action exists. Inactive pixel clicks can carry Command. Check the result.")]),
                "action_type": .object(["type": .string("string"), "enum": .array([
                    .string("click"), .string("move"), .string("type_text"), .string("press_key"),
                    .string("hold_key"), .string("scroll"), .string("drag"), .string("mouse_down"),
                    .string("mouse_up"), .string("wait"), .string("select_text"), .string("set_value"),
                    .string("secondary_action"), .string("paste"),
                ])]),
                "frame_id": stringProperty("Screenshot frame ID for coordinate actions."),
                "element_ref": stringProperty("Window-specific AX reference from observe. Use it to click a control or type directly into an editable field without activating the app."),
                "prefix": stringProperty("Text immediately preceding the select_text match."),
                "suffix": stringProperty("Text immediately following the select_text match."),
                "selection_type": .object(["type": .string("string"), "enum": .array([
                    .string("text"), .string("cursor_before"), .string("cursor_after")
                ])]),
                "action_name": stringProperty("For secondary_action, use an exact name from this element's secondary_actions."),
                "replace": .object(["type": .string("boolean"), "description": .string("For type_text in a window, replace the whole field and read it back. Defaults to inserting at the virtual selection.")]),
                "target_generation": integerProperty("Optional generation from the latest observation. Reject input if the preview changed windows.", minimum: 1, maximum: Int.max / 2),
                "x": numberProperty("Screenshot pixel X coordinate. Omit together with y and frame_id to use the current pointer for click/scroll/mouse_down/mouse_up."),
                "y": numberProperty("Screenshot pixel Y coordinate."),
                "from_x": numberProperty("Screenshot pixel start X for drag."),
                "from_y": numberProperty("Screenshot pixel start Y for drag."),
                "to_x": numberProperty("Screenshot pixel end X for drag."),
                "to_y": numberProperty("Screenshot pixel end Y for drag."),
                "delta_x": numberProperty("Horizontal scroll delta in points."),
                "delta_y": numberProperty("Vertical scroll delta in points."),
                "scroll_direction": .object(["type": .string("string"), "enum": .array([
                    .string("up"), .string("down"), .string("left"), .string("right"),
                ])]),
                "scroll_amount": numberProperty("Scroll lines, used with scroll_direction."),
                "button": .object(["type": .string("string"), "enum": .array([
                    .string("left"), .string("right"), .string("middle"),
                ])]),
                "click_count": integerProperty("Click count, from 1 to 3.", minimum: 1, maximum: 3),
                "modifiers": .object(["type": .string("array"), "items": .object(["type": .string("string")])]),
                "text": stringProperty("Text to type. Computer Use does not retain or log its content."),
                "key": stringProperty("Key or key chord, for example cmd+shift+t."),
                "repeat": integerProperty("Number of key press repetitions, from 1 to 100.", minimum: 1, maximum: 100),
                "milliseconds": integerProperty("Wait duration in milliseconds, from 0 to 300,000.", minimum: 0, maximum: 300_000),
                "hold_duration_ms": integerProperty("Held-key duration in milliseconds, from 1 to 300,000.", minimum: 1, maximum: 300_000),
                ]

    private static func stringProperty(_ description: String) -> JSONValue {
        .object(["type": .string("string"), "description": .string(description)])
    }

    private static func numberProperty(_ description: String) -> JSONValue {
        .object(["type": .string("number"), "description": .string(description)])
    }

    private static func integerProperty(_ description: String, minimum: Int, maximum: Int) -> JSONValue {
        .object(["type": .string("integer"), "description": .string(description),
                 "minimum": .number(Double(minimum)), "maximum": .number(Double(maximum))])
    }

    private static func objectSchema(properties: [String: JSONValue], required: [String]) -> JSONValue {
        .object(["type": .string("object"), "properties": .object(properties),
                 "required": .array(required.map(JSONValue.string)), "additionalProperties": .bool(false)])
    }
}

public actor ComputerTools {
    private let coordinator: ComputerUseCoordinator
    private var activeAppSessionByTransport: [String: String] = [:]
    /// Stable id for this app process; lets a host tell a reconnected service
    /// apart from the one that answered its previous call.
    public let instanceID = UUID().uuidString
    /// Receipts already returned for a caller-supplied request id, so a retried
    /// call reports the original outcome instead of acting a second time.
    // Only a plan that explicitly kept its own lease may be continued.
    // An unrelated interactive session must never be claimed or closed.
    private var retainedPlans: [String: AgentSession] = [:]
    private var runningPlans: Set<String> = []
    private var cancelledPlans: Set<String> = []
    private var pendingKeys: Set<String> = []
    private var requestReceipts: [String: JSONValue] = [:]
    private var requestReceiptOrder: [String] = []
    /// Canonical argument text per request key. Reusing an id with different
    /// arguments is a caller bug and must not replay an unrelated receipt.
    private var requestFingerprints: [String: String] = [:]
    /// Keys whose receipts were evicted. A retry after eviction must not
    /// dispatch again: the original outcome is unknowable.
    private var evictedRequestKeys: Set<String> = []
    private var evictedRequestOrder: [String] = []
    private let receiptCap: Int
    private static let evictionMemoryCap = 2_000
    // A click in the preview can change the destination independently of
    // MCP. Bind even key-only requests to the last window the caller saw.
    private var coldObservation: (session: String, generation: UInt64)?
    private var observedGeneration: [String: UInt64] = [:]
    private var lastActionCompletion: [String: UInt64] = [:]

    public init(coordinator: ComputerUseCoordinator, receiptCapacity: Int = 200) {
        self.coordinator = coordinator
        self.receiptCap = max(1, receiptCapacity)
    }

    public func call(name: String, arguments: Data, transportSessionID: String, client: ClientDescriptor, host: HostApplication? = nil, clientInfoName: String? = nil) async -> MCPToolResult {
        let started = DispatchTime.now().uptimeNanoseconds
        let knownName = ComputerToolCatalog.definitions.contains(where: { $0.name == name }) ? name : "unknown"
        let result: MCPToolResult
        do {
            let value = try JSONSerialization.jsonObject(with: arguments)
            guard let args = value as? [String: Any] else { throw ToolArgumentError.invalid("Arguments must be an object.") }
            result = try await run(name: name, args: args, transportSessionID: transportSessionID, client: client, host: host, clientInfoName: clientInfoName)
        } catch {
            result = errorResult(error)
        }
        await coordinator.recordMCPCall(knownName, startedAt: started, success: !result.isError)
        return result
    }

    public func closeTransportSession(_ transportSessionID: String, clientID: String) async {
        retainedPlans.removeValue(forKey: transportSessionID)
        if runningPlans.contains(transportSessionID) { cancelledPlans.insert(transportSessionID) }
        guard let appSessionID = activeAppSessionByTransport.removeValue(forKey: transportSessionID) else { return }
        lastActionCompletion.removeValue(forKey: appSessionID)
        forgetRequests(sessionID: appSessionID)
        try? await coordinator.closeSession(sessionID: appSessionID, clientID: clientID)
    }

    public func revokeClient(_ clientID: String) async {
        retainedPlans = retainedPlans.filter { $0.value.clientID != clientID }
        let matching = Array(activeAppSessionByTransport)
        for (transportID, appSessionID) in matching {
            if let session = await coordinator.activeSession(), session.id == appSessionID, session.clientID == clientID {
                activeAppSessionByTransport.removeValue(forKey: transportID)
                lastActionCompletion.removeValue(forKey: appSessionID)
                try? await coordinator.closeSession(sessionID: appSessionID, clientID: clientID)
            }
        }
    }

    private func run(name: String, args: [String: Any], transportSessionID: String, client: ClientDescriptor, host: HostApplication?, clientInfoName: String?) async throws -> MCPToolResult {
        if runningPlans.contains(transportSessionID) && name != "computer_run" {
            throw ComputerUseCoordinatorError.operationInProgress
        }
        if name != "computer_run" {
            // Entering the interactive API hands ownership to that flow.
            retainedPlans.removeValue(forKey: transportSessionID)
        }
        switch name {
        case "computer_run":
            let data = try JSONSerialization.data(withJSONObject: args, options: [.sortedKeys])
            let plan = try WindowRunPlan(JSONDecoder().decode([String: JSONValue].self, from: data))
            let digest = Data(SHA256.hash(data: data)).base64EncodedString()
            return try await runWindows(plan, fingerprint: digest, transport: transportSessionID, client: client,
                                        host: HostApplication.resolve(peer: host, clientName: clientInfoName))
        case "computer_browser":
            return try await browser(args, transportSessionID: transportSessionID, client: client,
                                     host: HostApplication.resolve(peer: host, clientName: clientInfoName))
        case "computer_session_open":
            let title = try string(args, "title")
            let targetType = try string(args, "target_type")
            let targetID = try string(args, "target_id")
            let target: CaptureTarget
            switch targetType {
            case "display":
                // A display session shows and reads whatever the user has in
                // front, which is not the application a task names. It has to be
                // asked for explicitly, and the error says what to use instead.
                guard (args["allow_display"] as? Bool) == true else {
                    let windows = (try? await coordinator.listWindows()) ?? []
                    let candidates = windows
                        .filter { !$0.appName.isEmpty }
                        .prefix(8)
                        .map { "\($0.appName) — window \($0.id) — \($0.title)" }
                        .joined(separator: "\n")
                    throw ToolArgumentError.invalid("""
                    Refusing a whole-screen session: it captures the entire display, including whichever application the user has in front, so it reads the wrong app for any task that names one.
                    Open a window session instead, using the id of the target app's window:
                    \(candidates.isEmpty ? "(call computer_list_windows to get window ids)" : candidates)
                    If the task genuinely needs the whole screen, repeat the call with allow_display: true.
                    """)
                }
                target = .display(id: targetID)
            case "window":
                guard let windowID = UInt32(targetID) else { throw ToolArgumentError.invalid("Window ID must be an unsigned integer.") }
                target = .window(id: windowID)
            default: throw ToolArgumentError.invalid("target_type must be display or window.")
            }
            guard let delivery = DeliveryMode(rawValue: try optionalString(args, "delivery_mode") ?? "background") else {
                throw ToolArgumentError.invalid("delivery_mode must be background or foreground.")
            }
            // Name the app that actually connected, not the pairing label: a
            // token called "Claude Code" can be used from Antigravity, and the
            // preview must follow the real host.
            // Fall back to what the client calls itself when the peer process
            // could not be resolved (sandboxed helpers hide their socket table).
            let resolvedHost = HostApplication.resolve(peer: host, clientName: clientInfoName)
            let session = try await coordinator.openSession(client: client, title: title, target: target,
                                                            delivery: delivery, host: resolvedHost)
            coldObservation = (session.id, session.targetGeneration)
            observedGeneration = [session.id: session.targetGeneration]
            lastActionCompletion.removeAll()
            activeAppSessionByTransport[transportSessionID] = session.id
            var opened: [String: JSONValue] = [
                "session_id": .string(session.id), "client": .string(session.clientName),
                "target_type": .string(targetType), "target_id": .string(targetID),
                "title": .string(session.title), "state": .string(session.state.rawValue),
                "scope": .string(session.scope.rawValue),
                "delivery_mode": .string(session.deliveryMode.rawValue),
                "target_generation": .number(Double(session.targetGeneration)),
                "contract_version": .string("2"),
                "instance_id": .string(instanceID),
                "lease_nonce": .string(session.leaseNonce),
                "features": .array([
                    .string("session_target"), .string("request_dedup"), .string("widget_window_switch"),
                    .string("receipt_eviction"), .string("expect"), .string("window_previews"),
                    .string("select_text"), .string("set_value"), .string("secondary_action"), .string("paste"),
                    .string("virtual_focus"), .string("field_write"), .string("target_generation_guard"),
                    .string(WindowEventDestination.supported ? "window_pointer" : "ax_only"),
                ]),
            ]
            if let opened_host = session.host {
                opened["host_app"] = .string(opened_host.name ?? opened_host.bundleID ?? "unknown")
                opened["host_bundle_id"] = opened_host.bundleID.map(JSONValue.string) ?? .null
            }
            return result(text: "Session opened: \(session.id)", object: .object(opened))

        case "computer_session_close":
            let sessionID = try string(args, "session_id")
            try requireOwnedTransportSession(sessionID, transportSessionID: transportSessionID)
            try await coordinator.closeSession(sessionID: sessionID, clientID: client.id)
            activeAppSessionByTransport.removeValue(forKey: transportSessionID)
            lastActionCompletion.removeValue(forKey: sessionID)
            forgetRequests(sessionID: sessionID)
            return result(text: "Session closed and desktop lease released.",
                          object: .object(["session_id": .string(sessionID), "state": .string("closed")]))

        case "computer_session_target":
            let sessionID = try string(args, "session_id")
            try requireOwnedTransportSession(sessionID, transportSessionID: transportSessionID)
            let targetType = try string(args, "target_type")
            let targetID = try string(args, "target_id")
            let target: CaptureTarget
            switch targetType {
            case "display":
                guard (args["allow_display"] as? Bool) == true else {
                    throw ToolArgumentError.invalid("Switching to a whole-screen target needs allow_display: true; a display target reads and drives whatever the user has in front.")
                }
                target = .display(id: targetID)
            case "window":
                guard let windowID = UInt32(targetID) else { throw ToolArgumentError.invalid("Window ID must be an unsigned integer.") }
                target = .window(id: windowID)
            default:
                throw ToolArgumentError.invalid("target_type must be display or window.")
            }
            if let value = args["preview_only"] {
                guard let n = value as? NSNumber, CFGetTypeID(n) == CFBooleanGetTypeID() else {
                    throw ToolArgumentError.invalid("preview_only must be a boolean.")
                }
            }
            let previewOnly = args["preview_only"] as? Bool == true
            let session = try await coordinator.switchTarget(sessionID: sessionID, clientID: client.id, target: target,
                generation: try expectedGeneration(args), previewOnly: previewOnly)
            lastActionCompletion.removeValue(forKey: sessionID)
            coldObservation = (session.id, session.targetGeneration)
            if !previewOnly { observedGeneration[sessionID] = session.targetGeneration }
            let switched: JSONValue = .object([
                "session_id": .string(session.id),
                "state": .string(session.state.rawValue),
                "delivery_mode": .string(session.deliveryMode.rawValue),
                "target_generation": .number(Double(session.targetGeneration)),
                "contract_version": .string("2"),
                "target_type": .string(targetType),
                "target_id": .string(targetID),
                "note": .string("Frame IDs and element_refs from the previous target are no longer valid. Observe before the next action."),
            ])
            return result(text: "Session target switched to \(targetType) \(targetID); target_generation is \(session.targetGeneration).", object: switched)

        case "computer_window_previews":
            let sessionID = try string(args, "session_id")
            try requireOwnedTransportSession(sessionID, transportSessionID: transportSessionID)
            let session = try await coordinator.requireSession(sessionID, clientID: client.id)
            guard !session.target.isDisplay else { throw ToolArgumentError.invalid("Open a window or browser session for PiP previews.") }
            let raw = args["window_ids"] ?? [Any]()
            guard let values = raw as? [Any], values.count < WindowCapturePool.capacity else {
                throw ToolArgumentError.invalid("Supply zero to four distinct window IDs.")
            }
            let ids = try values.map { raw -> UInt32 in
                guard let number = raw as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID(),
                      let id = UInt32(exactly: number.doubleValue), id > 0 else {
                    throw ToolArgumentError.invalid("Each window ID must be a positive integer.")
                }
                return id
            }
            guard Set(ids).count == ids.count else { throw ToolArgumentError.invalid("Duplicate window ID.") }
            let items = ids.isEmpty ? await coordinator.windowPreviews(sessionID: sessionID)
                : try await coordinator.prepareWindows(ids, sessionID: sessionID, clientID: client.id)
            var windows: [JSONValue] = []
            var images: [MCPContent] = []
            for item in items {
                let frame = item.frame
                var row: [String: JSONValue] = ["active": .bool(item.target == session.target),
                                                "bounds": rectValue(frame.logicalBounds)]
                switch item.target {
                case .window(let id): row["window_id"] = .number(Double(id))
                case .browserTab(let id): row["tab_id"] = .string(id)
                case .display: continue
                }
                if (args["include_images"] as? Bool) ?? true,
                   let thumbnail = FrameHub.resized(frame, maxLongEdge: 480) {
                    row["image_index"] = .number(Double(images.count))
                    images.append(.image(thumbnail.jpeg, mimeType: "image/jpeg"))
                }
                windows.append(.object(row))
            }
            guard try await coordinator.requireSession(sessionID, clientID: client.id).targetGeneration == session.targetGeneration else {
                throw FrameHubError.staleFrame
            }
            let result = JSONValue.object(["windows": .array(windows), "session_id":.string(sessionID), "target_generation": .number(Double(session.targetGeneration))])
            return MCPToolResult(content: [.text(jsonText(result))] + images, structuredContent: result)

        case "computer_list_windows":
            if let sessionID = args["session_id"] as? String, !sessionID.isEmpty {
                try requireOwnedTransportSession(sessionID, transportSessionID: transportSessionID)
                _ = try await coordinator.requireSession(sessionID, clientID: client.id)
            } else if let active = await coordinator.activeSession(), active.clientID != client.id {
                throw SessionError.busy(activeTitle: active.title)
            }
            let allWindows = try await coordinator.listWindows()
            let appFilter = (args["app"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let windows = appFilter.map { needle in
                allWindows.filter { $0.appName.localizedCaseInsensitiveContains(needle) }
            } ?? allWindows
            let displays = try await coordinator.listDisplays()
            let foreground = await TargetCatalog.foregroundApp()
            // Windows arrive front-to-back. Name the windows physically above each
            // one: two same-titled windows are otherwise a coin flip for a model.
            let coveredBy: [[UInt32]] = windows.indices.map { index in
                let window = windows[index]
                let target = window.bounds
                return windows[..<index].compactMap { above in
                    // Only same-titled siblings matter here; listing every
                    // overlapping window made the response enormous and told a
                    // model nothing it could act on.
                    guard above.appName == window.appName, above.title == window.title else { return nil }
                    let other = above.bounds
                    let overlaps = target.x < other.x + other.width && other.x < target.x + target.width
                        && target.y < other.y + other.height && other.y < target.y + target.height
                    return overlaps ? above.id : nil
                }
            }
            var listing: [String: JSONValue] = [
                "windows": .array(windows.enumerated().map { index, window in .object([
                    "id": .number(Double(window.id)), "app": .string(window.appName), "title": .string(window.title),
                    "bounds": rectValue(window.bounds), "on_screen": .bool(window.isOnScreen),
                    "frontmost_app": .bool(foreground?.name == window.appName),
                    "z_index": .number(Double(window.zIndex)),
                    "covered_by": .array(coveredBy[index].map { .number(Double($0)) }),
                    "is_covered": .bool(!coveredBy[index].isEmpty),
                ]) }),
                "displays": .array(displays.map { .object([
                    "id": .string($0.id), "name": .string($0.name), "bounds": rectValue($0.bounds),
                    "pixel_width": .number(Double($0.pixelWidth)), "pixel_height": .number(Double($0.pixelHeight)),
                ]) }),
            ]
            if let foreground {
                listing["frontmost_app"] = .object(["name": .string(foreground.name),
                                                    "pid": .number(Double(foreground.pid))])
            }
            listing["targeting_note"] = .string("Windows are listed front-to-back. z_index 0 is frontmost. covered_by lists overlapping windows with the same app and title that sit in front of this one; among two same-titled windows, the covered one is the one whose covered_by contains the other id. A display target captures the whole screen, including whichever app the user has in front, so it is the wrong choice when the task names one application.")
            let value = JSONValue.object(listing)
            return result(text: jsonText(value), object: value)

        case "computer_screenshot":
            let sessionID = try string(args, "session_id")
            try requireOwnedTransportSession(sessionID, transportSessionID: transportSessionID)
            let reading = try await coordinator.requireSession(sessionID, clientID: client.id)
            let previewOnly = args["preview_only"] as? Bool == true
            let generation = try expectedGeneration(args)
            if let generation, generation != reading.targetGeneration { throw FrameHubError.staleFrame }
            if previewOnly {
                guard generation != nil, case .window = reading.target else { throw FrameHubError.staleFrame }
            }
            let maxEdge = try optionalInt(args, "max_long_edge") ?? 2048
            let frame = try await coordinator.screenshot(sessionID: sessionID, clientID: client.id, maxLongEdge: maxEdge,
                                                         afterAction: lastActionCompletion[sessionID])
            var metadata = frameMetadata(frame, sessionID: sessionID)
            if previewOnly {
                let cursor = await coordinator.previewPointer(for: reading, frame: frame)
                let after = try await coordinator.requireSession(sessionID, clientID: client.id)
                guard after.targetGeneration == reading.targetGeneration, case .window(let id) = after.target,
                      case .object(let fields) = metadata else { throw FrameHubError.staleFrame }
                // A human inspecting a widget must not acknowledge a change of
                // target for the caller or receive desktop metadata.
                let safe: JSONValue = .object([
                    "cursor": cursor.map { .object(["x": .number($0.x), "y": .number($0.y)]) } ?? .null,
                    "session_id":.string(sessionID), "stale":fields["stale"] ?? .bool(true),
                    "captured_before_last_action": fields["captured_before_last_action"] ?? .bool(false),
                    "session_target":.object(["type":.string("window"), "window_id":.number(Double(id)),
                                              "target_generation":.number(Double(after.targetGeneration))])])
                return MCPToolResult(content: [.image(frame.jpeg, mimeType:"image/jpeg")], structuredContent: safe)
            }
            if case .object(var fields) = metadata {
                for (key, value) in await sessionScopeValue(sessionID: sessionID, clientID: client.id) {
                    fields[key] = value
                }
                metadata = .object(fields)
            }
            try await acknowledgeObservation(reading, clientID: client.id)
            return MCPToolResult(content: [.text(jsonText(metadata)), .image(frame.jpeg, mimeType: "image/jpeg")],
                                 structuredContent: metadata)

        case "computer_preview_stats":
            let sessionID = try string(args, "session_id")
            try requireOwnedTransportSession(sessionID, transportSessionID: transportSessionID)
            let stats = try await coordinator.previewStats(sessionID: sessionID, clientID: client.id)
            return result(text: "Preview: \(stats.framesPerSecond) fps over the last 2 s, \(stats.framesTotal) frames total.",
                          object: .object([
                            "frames_total": .number(Double(stats.framesTotal)),
                            "fps_2s": .number(stats.framesPerSecond),
                            "last_frame_age_ms": stats.lastFrameAgeMilliseconds.map { .number($0) } ?? .null,
                            "gap_ms_p95": stats.gapMillisecondsP95.map { .number($0) } ?? .null,
                          ]))

        case "computer_zoom":
            let sessionID = try string(args, "session_id")
            try requireOwnedTransportSession(sessionID, transportSessionID: transportSessionID)
            let region = try zoomRegion(args)
            let zoom = try await coordinator.zoom(sessionID: sessionID, clientID: client.id,
                                                  frameID: try string(args, "frame_id"), region: region)
            let value = JSONValue.object([
                "source_frame_id": .string(zoom.sourceFrameID),
                "source_region_pixels": rectValue(zoom.sourceRegionPixels),
                "pixel_width": .number(Double(zoom.pixelWidth)),
                "pixel_height": .number(Double(zoom.pixelHeight)),
                "capture_mode": .string(zoom.captureMode),
                "coordinate_note": .string("Input coordinates remain in the full source screenshot's pixel space."),
            ])
            return MCPToolResult(content: [.text(jsonText(value)), .image(zoom.jpeg, mimeType: "image/jpeg")],
                                 structuredContent: value)

        case "computer_observe":
            let sessionID = try string(args, "session_id")
            try requireOwnedTransportSession(sessionID, transportSessionID: transportSessionID)
            let reading = try await coordinator.requireSession(sessionID, clientID: client.id)
            let maxEdge = try optionalInt(args, "max_long_edge") ?? 2048
            let maxElements = try optionalInt(args, "max_elements") ?? 160
            let appFilter = (args["app"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let lastAction = lastActionCompletion[sessionID]
            async let frameRequest = coordinator.screenshot(sessionID: sessionID, clientID: client.id, maxLongEdge: maxEdge,
                                                             afterAction: lastAction)
            async let treeRequest = optionalAccessibilityTree(sessionID: sessionID, clientID: client.id, maxElements: maxElements)
            var frame = try await frameRequest
            var (snapshot, treeError) = await treeRequest
            if coldObservation?.session == sessionID, coldObservation?.generation == reading.targetGeneration {
                coldObservation = nil
                // A covered WKWebView sometimes exposes only a title during
                // the first refresh. Retry the read once, never replay input.
                if case .window = reading.target, maxElements > 1, let initial = snapshot,
                   initial.nodes.count <= 1, initial.nodes.allSatisfy({ $0.role == "AXStaticText" }) {
                    try await Task.sleep(for: .milliseconds(130))
                    try await acknowledgeObservation(reading, clientID: client.id)
                    (snapshot, treeError) = await optionalAccessibilityTree(sessionID: sessionID, clientID: client.id,
                                                                         maxElements: maxElements)
                    frame = try await coordinator.screenshot(sessionID: sessionID, clientID: client.id,
                                                              maxLongEdge: maxEdge, afterAction: lastAction)
                }
            }
            var values: [String: JSONValue] = [
                "screenshot": frameMetadata(frame, sessionID: sessionID),
                "accessibility": snapshot.map { accessibilityValue($0, frame: frame, appFilter: appFilter) } ?? .null,
            ]
            if let treeError { values["accessibility_error"] = .string(treeError) }
            for (key, value) in await sessionScopeValue(sessionID: sessionID, clientID: client.id) {
                values[key] = value
            }
            let value = JSONValue.object(values)
            try await acknowledgeObservation(reading, clientID: client.id)
            return MCPToolResult(content: [.text(jsonText(value)), .image(frame.jpeg, mimeType: "image/jpeg")],
                                 structuredContent: value)

        case "computer_cursor_position":
            let sessionID = try string(args, "session_id")
            try requireOwnedTransportSession(sessionID, transportSessionID: transportSessionID)
            let cursor = try await coordinator.cursorPosition(sessionID: sessionID, clientID: client.id)
            let value = JSONValue.object([
                "frame_id": .string(cursor.frameID), "x": .number(cursor.pixelX), "y": .number(cursor.pixelY),
                "coordinate_space": .string("latest screenshot pixel coordinates"),
            ])
            return result(text: jsonText(value), object: value)

        case "computer_accessibility_tree":
            let sessionID = try string(args, "session_id")
            try requireOwnedTransportSession(sessionID, transportSessionID: transportSessionID)
            let reading = try await coordinator.requireSession(sessionID, clientID: client.id)
            let maxElements = try optionalInt(args, "max_elements") ?? 160
            let appFilter = (args["app"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let snapshot = try await coordinator.accessibilityTree(sessionID: sessionID, clientID: client.id, maxElements: maxElements)
            var value = accessibilityValue(snapshot, appFilter: appFilter)
            if case .object(var fields) = value {
                for (key, entry) in await sessionScopeValue(sessionID: sessionID, clientID: client.id) {
                    fields[key] = entry
                }
                value = .object(fields)
            }
            try await acknowledgeObservation(reading, clientID: client.id)
            return result(text: jsonText(value), object: value)

        case "computer_action":
            let sessionID = try string(args, "session_id")
            try requireOwnedTransportSession(sessionID, transportSessionID: transportSessionID)
            let action = try parseAction(args)
            // One action may need the window active (AppKit text fields and window
            // drags do); letting the caller say so avoids reopening the session.
            let delivery = try optionalString(args, "delivery_mode").map { raw in
                guard let mode = DeliveryMode(rawValue: raw) else {
                    throw ToolArgumentError.invalid("delivery_mode must be background or foreground.")
                }
                return mode
            }
            // A per-action escalation silently pulls another application in front
            // of whatever the user is doing. Foreground has to be a property of
            // the session, chosen once and visible in the preview badge.
            if delivery == .foreground,
               let session = try? await coordinator.requireSession(sessionID, clientID: client.id),
               session.deliveryMode != .foreground {
                throw ToolArgumentError.invalid("delivery_mode=foreground would activate the target app and take the screen away from the user. Reopen the session with delivery_mode=foreground to opt into that for the whole task, or keep background delivery.")
            }
            let expectation = try parseExpectation(args)
            let requestID = (args["request_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let requestKey = requestID.map { "\(sessionID)|\($0)" }
            let fingerprint = requestKey.map { _ in Self.fingerprint(args) }
            if let requestKey, let cached = requestReceipts[requestKey] {
                guard requestFingerprints[requestKey] == fingerprint else {
                    throw ToolArgumentError.invalid("request_id_reused: ‘\(requestID ?? "")’ was already used with different arguments in this session. Use a new request id for a different action.")
                }
                var replay = cached
                if case .object(var fields) = replay {
                    fields["deduplicated"] = .bool(true)
                    replay = .object(fields)
                }
                return result(text: "Action already reported: \(jsonText(replay))", object: replay)
            }
            if let requestKey, evictedRequestKeys.contains(requestKey) {
                throw ToolArgumentError.invalid("receipt_expired: the receipt for ‘\(requestID ?? "")’ was evicted after \(receiptCap) newer requests. Its dispatch count is 0 now; observe the target and use a new request id.")
            }
            if let requestKey, !pendingKeys.insert(requestKey).inserted { throw InputControllerError.actionInProgress }
            defer { if let requestKey { pendingKeys.remove(requestKey) } }
            var receipt: ActionReceipt
            do {
                receipt = try await coordinator.perform(action, sessionID: sessionID, clientID: client.id, delivery: delivery,
                                                        expectedGeneration: try expectedGeneration(args) ?? observedGeneration[sessionID])
            } catch let error as BackgroundAXError {
                if let requestKey {
                    switch error {
                    case .unconfirmedEdit, .unconfirmedPress:
                        expireRequest(requestKey)
                    default: break
                    }
                }
                throw error
            }
            if let expectation {
                let verdict = await evaluate(expectation, sessionID: sessionID, clientID: client.id,
                                             timeoutMilliseconds: 800)
                receipt = receipt.withVerdict(effect: verdict.effect, reason: verdict.reason,
                                              next: verdict.next, evidence: verdict.evidence)
                await coordinator.actionEvents.publishVerdict(sessionID: sessionID,
                                                             actionID: receipt.actionID,
                                                             effect: verdict.effect)
            }
            if let requestID {
                receipt = ActionReceipt(actionID: receipt.actionID, requestID: requestID,
                                        targetGeneration: receipt.targetGeneration,
                                        frameID: receipt.frameID,
                                        resolvedScreenPoint: receipt.resolvedScreenPoint,
                                        frameAgeMilliseconds: receipt.frameAgeMilliseconds,
                                        completedAtMonotonicNanoseconds: receipt.completedAtMonotonicNanoseconds,
                                        textDeliveryVerified: receipt.textDeliveryVerified,
                                        warning: receipt.warning, route: receipt.route,
                                        dispatch: receipt.dispatch, effect: receipt.effect,
                                        reason: receipt.reason, next: receipt.next,
                                        evidence: receipt.evidence)
            }
            if activeAppSessionByTransport[transportSessionID] == sessionID {
                lastActionCompletion[sessionID] = max(lastActionCompletion[sessionID] ?? 0, receipt.completedAtMonotonicNanoseconds)
            }
            let value = receiptValue(receipt)
            if let requestKey, let fingerprint {
                rememberReceipt(value, key: requestKey, fingerprint: fingerprint)
            }
            return result(text: "Action completed: \(jsonText(value))", object: value)

        case "computer_batch":
            let sessionID = try string(args, "session_id")
            try requireOwnedTransportSession(sessionID, transportSessionID: transportSessionID)
            guard let rawActions = args["actions"] as? [[String: Any]], !rawActions.isEmpty else {
                throw ToolArgumentError.invalid("actions must be a non-empty array of action objects.")
            }
            guard rawActions.count <= 25 else { throw ActionPolicyError.batchTooLarge }
            let actions = try rawActions.map(parseAction)
            let includeFrame = (args["include_final_screenshot"] as? Bool) ?? false
            let batchRequestID = (args["request_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let batchKey = batchRequestID.map { "batch|\(sessionID)|\($0)" }
            let batchFingerprint = batchKey.map { _ in Self.fingerprint(args) }
            if let batchKey, let cached = requestReceipts[batchKey] {
                guard requestFingerprints[batchKey] == batchFingerprint else {
                    throw ToolArgumentError.invalid("request_id_reused: ‘\(batchRequestID ?? "")’ was already used with different batch arguments in this session.")
                }
                var replay = cached
                if case .object(var fields) = replay {
                    fields["deduplicated"] = .bool(true)
                    replay = .object(fields)
                }
                return result(text: "Batch already reported: \(jsonText(replay))", object: replay)
            }
            if let batchKey, evictedRequestKeys.contains(batchKey) {
                throw ToolArgumentError.invalid("receipt_expired: the batch receipt for ‘\(batchRequestID ?? "")’ was evicted; its dispatch count is 0 now. Observe the target before choosing a new request id.")
            }
            if let batchKey, !pendingKeys.insert(batchKey).inserted { throw InputControllerError.actionInProgress }
            defer { if let batchKey { pendingKeys.remove(batchKey) } }
            let generations = Set(try rawActions.compactMap(expectedGeneration))
            guard generations.count <= 1 else { throw FrameHubError.staleFrame }
            let deliveries: [DeliveryMode?] = try rawActions.map { entry in
                guard let raw = try optionalString(entry, "delivery_mode") else { return nil }
                guard let mode = DeliveryMode(rawValue: raw) else {
                    throw ToolArgumentError.invalid("delivery_mode must be background or foreground.")
                }
                return mode
            }
            let batch = try await coordinator.performBatch(actions, sessionID: sessionID, clientID: client.id,
                                                           includeFinalFrame: false, expectedGeneration: generations.first ?? observedGeneration[sessionID],
                                                           deliveries: deliveries)
            if activeAppSessionByTransport[transportSessionID] == sessionID,
               let last = batch.steps.compactMap({ $0.receipt?.completedAtMonotonicNanoseconds }).max() {
                lastActionCompletion[sessionID] = max(lastActionCompletion[sessionID] ?? 0, last)
            }
            let stepValues: [JSONValue] = batch.steps.map { step in
                var item: [String: JSONValue] = ["index": .number(Double(step.index)), "not_executed": .bool(step.notExecuted)]
                if let receipt = step.receipt { item["receipt"] = receiptValue(receipt) }
                if let error = step.error { item["error"] = .string(error) }
                return .object(item)
            }
            var resultObject: [String: JSONValue] = [
                "succeeded": .bool(batch.succeeded),
                "failed_index": batch.failedIndex.map { .number(Double($0)) } ?? .null,
                "steps": .array(stepValues),
                "auto_released_mouse_buttons": .array(batch.autoReleasedMouseButtons.map { .string($0.rawValue) }),
            ]
            var finalFrame: FrameSnapshot?
            if includeFrame {
                let observation = await FinalBatchObservation.read(
                    sessionID: sessionID, frameHub: coordinator.frameHub, captureFrame: batch.succeeded
                ) { [self] in
                    await optionalAccessibilityTree(sessionID: sessionID, clientID: client.id, maxElements: 160)
                }
                _ = try await coordinator.requireSession(sessionID, clientID: client.id)
                finalFrame = observation.frame
                resultObject["final_accessibility"] = observation.accessibility.map { accessibilityValue($0, frame: finalFrame) } ?? .null
                if let error = observation.accessibilityError { resultObject["final_accessibility_error"] = .string(error) }
                if let warning = observation.frameWarning { resultObject["final_screenshot_warning"] = .string(warning) }
            }
            if let finalFrame {
                resultObject["final_screenshot"] = frameMetadata(finalFrame, sessionID: sessionID)
            }
            if let batchRequestID { resultObject["request_id"] = .string(batchRequestID) }
            let value = JSONValue.object(resultObject)
            if let batchKey, let batchFingerprint {
                rememberReceipt(value, key: batchKey, fingerprint: batchFingerprint)
            }
            var content: [MCPContent] = [.text(jsonText(value))]
            if let frame = finalFrame {
                content.append(.image(frame.jpeg, mimeType: "image/jpeg"))
            }
            return MCPToolResult(content: content, structuredContent: value)

        default:
            throw ToolArgumentError.invalid("Unknown computer-use tool: \(name).")
        }
    }

    // A short sequence runs entirely on the Mac, using fresh AX references.
    // Its receipt outlives the automatically closed application session.
    private func runWindows(_ plan: WindowRunPlan, fingerprint: String, transport: String,
                            client: ClientDescriptor, host: HostApplication?) async throws -> MCPToolResult {
        guard !plan.needsControl || client.scope == .control else { throw SessionError.controlNotGranted }
        let key = "run|\(client.id)|\(transport)|\(plan.requestID)"
        if let saved = requestReceipts[key] {
            guard requestFingerprints[key] == fingerprint else {
                throw ToolArgumentError.invalid("request_id already used for different steps.")
            }
            return runResult(saved)
        }
        guard !evictedRequestKeys.contains(key), pendingKeys.insert(key).inserted else {
            throw ToolArgumentError.invalid("Run is pending or receipt expired. Inspect state before continuing.")
        }
        defer { pendingKeys.remove(key) }
        guard runningPlans.insert(transport).inserted else { throw ComputerUseCoordinatorError.operationInProgress }
        defer {
            runningPlans.remove(transport)
            cancelledPlans.remove(transport)
        }
        let id: UInt32
        if let exact = plan.windowID, plan.app == nil && plan.windowTitle == nil {
            id = exact
        } else {
            if let active = await coordinator.activeSession(), active.clientID != client.id {
                throw SessionError.busy(activeTitle: active.title)
            }
            id = try await plan.resolve(coordinator.listWindows())
        }
        try checkPlan(transport)
        var current: AgentSession
        if let previous = retainedPlans[transport] {
            guard previous.clientID == client.id, previous.target == .window(id: id),
                  previous.deliveryMode == .background, activeAppSessionByTransport[transport] == previous.id else {
                throw ToolArgumentError.invalid("Different retained target. Inspect or close the retained session first.")
            }
            guard await coordinator.activeSession() == previous else {
                retainedPlans.removeValue(forKey: transport)
                throw FrameHubError.staleFrame
            }
            try checkPlan(transport)
            retainedPlans.removeValue(forKey: transport)
            current = previous
        } else {
            current = try await coordinator.openSession(client: client, title: plan.title, target: .window(id: id),
                                                        delivery: .background, host: host)
        }
        let sid = current.id
        activeAppSessionByTransport[transport] = sid
        var items: [JSONValue] = []
        var failure: String?
        var attemptedInput = false
        var afterInput = false
        do {
            for step in plan.steps {
                try await checkPlanSession(transport, current)
                switch step {
                case .window(let next):
                    if current.target != .window(id: next) {
                        current = try await coordinator.switchTarget(sessionID: sid, clientID: client.id,
                                                                     target: .window(id: next),
                                                                     generation: current.targetGeneration)
                    }
                    items.append(.object(["window_id": .number(Double(next))]))
                    afterInput = false
                case .read:
                    let snapshot = try await coordinator.accessibilityTree(sessionID: sid, clientID: client.id)
                    try await checkPlanSession(transport, current)
                    items.append(.object([
                        "labels": .array(snapshot.nodes.prefix(40).map { .string(String($0.label.prefix(160))) }),
                        "partial": .bool(snapshot.isPartial || snapshot.nodes.count > 40)
                    ]))
                case .expect(let label):
                    let node = try await lookup(label, session: current, transport: transport,
                                                forInput: false, waitForChange: afterInput)
                    items.append(.object(["verified": .string(WindowRunPlan.normalized(node.label))]))
                case .click(let label), .fill(let label, _):
                    let node = try await lookup(label, session: current, transport: transport,
                                                forInput: true, waitForChange: afterInput)
                    let action: ComputerAction
                    if case .fill(_, let text) = step {
                        guard ["AXTextField", "AXTextArea", "AXComboBox"].contains(node.role) else {
                            throw ToolArgumentError.invalid("Not an editable field.")
                        }
                        action = .typeText(text, elementRef: node.elementRef, replace: true)
                    } else {
                        action = .click(elementRef: node.elementRef)
                    }
                    try checkPlan(transport)
                    attemptedInput = true
                    let receipt = try await coordinator.perform(action, sessionID: sid, clientID: client.id,
                                                                delivery: .background,
                                                                expectedGeneration: current.targetGeneration)
                    guard receipt.dispatch == .sent, receipt.effect != .mismatch, receipt.warning == nil,
                          receipt.textDeliveryVerified != false else {
                        throw ToolArgumentError.invalid(receipt.warning ?? "Uncertain input. Check state before continuing.")
                    }
                    items.append(.object(["dispatch": .string(receipt.dispatch.rawValue),
                                          "route": .string(receipt.route.rawValue)]))
                    afterInput = true
                }
            }
            try await checkPlanSession(transport, current)
        } catch { failure = error.localizedDescription }

        // Never close a replacement lease or retry an input during cleanup.
        if failure != nil || !plan.keepOpen {
            do { try await coordinator.closeSession(sessionID: sid, clientID: client.id) }
            catch {
                if await coordinator.activeSession()?.id == sid {
                    failure = (failure ?? "") + " Could not close session. Use computer_session_close."
                }
            }
        }
        let live = await coordinator.activeSession()
        var fields: [String: JSONValue] = [
            "window_id": .number(Double(id)), "results": .array(items),
            "completed": .number(Double(items.count)), "ok": .bool(failure == nil)
        ]
        if let live, live.id == sid {
            if failure == nil && plan.keepOpen && current == live && !cancelledPlans.contains(transport) {
                retainedPlans[transport] = current
            }
            observedGeneration[sid] = current.targetGeneration
            fields["session_id"] = .string(sid)
            fields["target_generation"] = .number(Double(current.targetGeneration))
            fields["state"] = .string("active")
            if case .window(let active) = current.target { fields["window_id"] = .number(Double(active)) }
        } else {
            if activeAppSessionByTransport[transport] == sid { activeAppSessionByTransport.removeValue(forKey: transport) }
            forgetRequests(sessionID: sid)
            fields["state"] = .string("closed")
        }
        if let failure {
            fields["error"] = .string(failure)
            fields["input_attempted"] = .bool(attemptedInput)
        }
        let value = JSONValue.object(fields)
        rememberReceipt(value, key: key, fingerprint: fingerprint)
        return runResult(value)
    }

    private func runResult(_ value: JSONValue) -> MCPToolResult {
        if case .object(let fields) = value, fields["ok"] == .bool(false) {
            return MCPToolResult(content: [.text(jsonText(value))], isError: true, structuredContent: value)
        }
        return result(text: jsonText(value), object: value)
    }

    private func checkPlan(_ transport: String) throws {
        try Task.checkCancellation()
        guard !cancelledPlans.contains(transport) else { throw SessionError.notFound }
    }

    private func checkPlanSession(_ transport: String, _ session: AgentSession) async throws {
        guard await coordinator.activeSession() == session, activeAppSessionByTransport[transport] == session.id
        else { throw FrameHubError.staleFrame }
        try checkPlan(transport)
    }

    private func lookup(_ label: String, session: AgentSession, transport: String,
                        forInput: Bool, waitForChange: Bool) async throws -> AccessibilityNode {
        let deadline = ContinuousClock.now.advanced(by: .milliseconds(900))
        while true {
            try await checkPlanSession(transport, session)
            let snapshot = try await coordinator.accessibilityTree(sessionID: session.id,
                                                                  clientID: session.clientID, maxElements: 500)
            try await checkPlanSession(transport, session)
            if let node = try WindowRunPlan.select(label, in: snapshot, forInput: forInput) { return node }
            guard waitForChange, ContinuousClock.now < deadline else {
                throw ToolArgumentError.invalid("Exact label not found. Stopped without retrying any input.")
            }
            try await Task.sleep(for: .milliseconds(60))
        }
    }

    private func browser(_ args: [String: Any], transportSessionID transport: String,
                         client: ClientDescriptor, host: HostApplication?) async throws -> MCPToolResult {
        guard client.scope == .control else { throw SessionError.controlNotGranted }
        guard let op = BrowserCommand.Operation(rawValue: try string(args, "operation")) else { throw BrowserError.invalidAction }
        let url = try optionalString(args, "url").map(BrowserCommand.checkedURL)
        let ref = try optionalString(args, "ref")
        let amount = try optionalInt(args, "pixels")
        let text = args["text"] as? String
        let tabID = try optionalString(args, "tab_id")
        let generation = try expectedGeneration(args)
        guard Set(args.keys).isSubset(of: ["operation", "session_id", "tab_id", "target_generation", "ref",
                                              "url", "title", "text", "pixels"]) else { throw BrowserError.invalidAction }
        if [.open, .newTab, .navigate].contains(op) && url == nil { throw BrowserError.invalidURL }
        if [.fill, .move, .click, .choose, .check, .uncheck, .hover].contains(op) && ref == nil { throw BrowserError.invalidAction }
        if [.fill, .choose].contains(op) && (text == nil || (text?.utf8.count ?? 0) > 32_768) { throw BrowserError.invalidAction }
        if op == .scroll && (amount == nil || !(-8000...8000).contains(amount ?? 0)) { throw BrowserError.invalidAction }
        if ![.open, .list, .state].contains(op) && (tabID == nil || generation == nil) { throw BrowserError.invalidAction }
        let command = BrowserCommand(operation: op, url: url, reference: ref, value: text, amount: amount)
        let sessionID: String
        if op == .open {
            guard args["session_id"] == nil else { throw BrowserError.wrongSession }
            let session = try await coordinator.openSession(client: client, title: try string(args, "title"),
                target: .browserTab(id: UUID().uuidString), delivery: .background, host: host)
            sessionID = session.id
            activeAppSessionByTransport[transport] = sessionID
        } else {
            sessionID = try string(args, "session_id")
            try requireOwnedTransportSession(sessionID, transportSessionID: transport)
        }
        do {
            let value = try await coordinator.browser(command, sessionID: sessionID, clientID: client.id,
                                                       tabID: tabID, generation: generation)
            return result(text: jsonText(value), object: value)
        } catch {
            if op == .open, activeAppSessionByTransport[transport] == sessionID {
                try? await coordinator.closeSession(sessionID: sessionID, clientID: client.id)
                if activeAppSessionByTransport[transport] == sessionID { activeAppSessionByTransport.removeValue(forKey: transport) }
            }
            throw error
        }
    }

    private func requireOwnedTransportSession(_ sessionID: String, transportSessionID: String) throws {
        guard activeAppSessionByTransport[transportSessionID] == sessionID else { throw SessionError.notFound }
    }

    private func parseAction(_ args: [String: Any]) throws -> ComputerAction {
        let type = try string(args, "action_type")
        switch type {
        case "click":
            let button = try optionalMouseButton(args["button"])
            let clickCount = try optionalInt(args, "click_count") ?? 1
            let modifiers = try optionalStringArray(args, "modifiers")
            if let elementRef = args["element_ref"] as? String {
                return .click(elementRef: elementRef, button: button, clickCount: clickCount, modifiers: modifiers)
            }
            if !hasCoordinateArgs(args) {
                return .clickAtCursor(button: button, clickCount: clickCount, modifiers: modifiers)
            }
            return .clickPoint(frameID: try string(args, "frame_id"), x: try number(args, "x"), y: try number(args, "y"),
                               button: button, clickCount: clickCount, modifiers: modifiers)
        case "move":
            return .move(frameID: try string(args, "frame_id"), x: try number(args, "x"), y: try number(args, "y"),
                         modifiers: try optionalStringArray(args, "modifiers"))
        case "select_text":
            guard let text = args["text"] as? String, !text.isEmpty,
                  let mode = TextSelectionMode(rawValue: try optionalString(args, "selection_type") ?? "text") else {
                throw ToolArgumentError.invalid("select_text requires nonempty text and text, cursor_before or cursor_after.")
            }
            for field in ["prefix", "suffix"] where args[field] != nil && !(args[field] is String) {
                throw ToolArgumentError.invalid("Selection context must be a string.")
            }
            return .selectText(elementRef: try string(args, "element_ref"), text: text,
                               prefix: args["prefix"] as? String ?? "", suffix: args["suffix"] as? String ?? "", mode: mode)
        case "secondary_action":
            return .secondaryAction(elementRef: try string(args, "element_ref"), action: try string(args, "action_name"))
        case "set_value":
            guard let text = args["text"] as? String else { throw ToolArgumentError.invalid("Missing text.") }
            return .typeText(text, elementRef: try string(args, "element_ref"), replace: true)
        case "paste", "type_text":
            guard let text = args["text"] as? String else { throw ToolArgumentError.invalid("Missing text.") }
            if let raw = args["replace"], CFGetTypeID(raw as CFTypeRef) != CFBooleanGetTypeID() {
                throw ToolArgumentError.invalid("replace must be a boolean.")
            }
            return .typeText(text, elementRef: try optionalString(args, "element_ref"), replace: args["replace"] as? Bool ?? false)
        case "press_key": return .pressKey(try string(args, "key"), repeatCount: try optionalInt(args, "repeat") ?? 1)
        case "hold_key": return .holdKey(try string(args, "key"), milliseconds: try int(args, "hold_duration_ms"))
        case "scroll":
            let modifiers = try optionalStringArray(args, "modifiers")
            let hasCoordinates = hasCoordinateArgs(args)
            if args["scroll_direction"] != nil {
                guard let direction = args["scroll_direction"] as? String else {
                    throw ToolArgumentError.invalid("scroll_direction must be up, down, left, or right.")
                }
                guard let scrollDirection = ScrollDirection(rawValue: direction) else {
                    throw ToolArgumentError.invalid("scroll_direction must be up, down, left, or right.")
                }
                let amount = try number(args, "scroll_amount")
                guard amount > 0, amount <= 10_000 else { throw ActionPolicyError.invalidScroll }
                if !hasCoordinates {
                    return .scrollAtCursor(direction: scrollDirection, amount: amount, modifiers: modifiers)
                }
                let deltas = scrollDeltas(direction: scrollDirection, amount: amount)
                return .scroll(frameID: try string(args, "frame_id"), x: try number(args, "x"), y: try number(args, "y"),
                               deltaX: deltas.x, deltaY: deltas.y, unit: .lines, modifiers: modifiers)
            }
            let deltaX = try number(args, "delta_x")
            let deltaY = try number(args, "delta_y")
            return .scroll(frameID: try string(args, "frame_id"), x: try number(args, "x"), y: try number(args, "y"),
                           deltaX: deltaX, deltaY: deltaY, unit: .pixels, modifiers: modifiers)
        case "drag":
            return .drag(frameID: try string(args, "frame_id"), fromX: try number(args, "from_x"), fromY: try number(args, "from_y"),
                         toX: try number(args, "to_x"), toY: try number(args, "to_y"),
                         modifiers: try optionalStringArray(args, "modifiers"))
        case "mouse_down":
            let button = try optionalMouseButton(args["button"])
            if !hasCoordinateArgs(args) { return .mouseDownAtCursor(button: button) }
            return .mouseDown(frameID: try string(args, "frame_id"), x: try number(args, "x"), y: try number(args, "y"),
                              button: button)
        case "mouse_up":
            let button = try optionalMouseButton(args["button"])
            if !hasCoordinateArgs(args) { return .mouseUpAtCursor(button: button) }
            return .mouseUp(frameID: try string(args, "frame_id"), x: try number(args, "x"), y: try number(args, "y"),
                            button: button)
        case "wait": return .wait(milliseconds: try int(args, "milliseconds"))
        default: throw ToolArgumentError.invalid("Unsupported action_type."
        )
        }
    }

    private func frameMetadata(_ frame: FrameSnapshot, sessionID: String) -> JSONValue {
        var values: [String: JSONValue] = [
            "frame_id": .string(frame.id), "pixel_width": .number(Double(frame.pixelWidth)),
            "pixel_height": .number(Double(frame.pixelHeight)), "captured_at_monotonic_ns": .number(Double(frame.capturedAtMonotonicNanoseconds)),
            "logical_bounds": rectValue(frame.logicalBounds),
            "content_rect_pixels": frame.contentRectPixels.map(rectValue) ?? .null,
            "coordinate_space": .string("screenshot pixel coordinates map through content_rect_pixels to the current macOS logical screen bounds"),
        ]
        let now = DispatchTime.now().uptimeNanoseconds
        let ageMilliseconds = frame.capturedAtMonotonicNanoseconds <= now
            ? Double(now - frame.capturedAtMonotonicNanoseconds) / 1_000_000 : 0
        values["frame_age_ms"] = .number((ageMilliseconds * 10).rounded() / 10)
        // A frozen frame means the target stopped producing images — typically the
        // window closed or the app quit. Say so instead of letting the caller
        // treat an old picture as the current UI.
        if ageMilliseconds > 1000 {
            values["stale"] = .bool(true)
            values["stale_warning"] = .string("This frame is \(Int(ageMilliseconds)) ms old; the target may have closed or stopped updating.")
        } else {
            values["stale"] = .bool(false)
        }
        if let actionTime = lastActionCompletion[sessionID] {
            let before = frame.capturedAtMonotonicNanoseconds < actionTime
            values["captured_before_last_action"] = .bool(before)
            if before {
                values["freshness_warning"] = .string("This image predates the last completed action; observe again before using it to verify the outcome.")
            }
        }
        return .object(values)
    }

    private func accessibilityValue(_ snapshot: AccessibilitySnapshot, frame: FrameSnapshot? = nil,
                                    appFilter: String? = nil) -> JSONValue {
        let filter = appFilter?.lowercased()
        let visibleNodes = filter.map { needle in
            snapshot.nodes.filter { $0.appName.lowercased().contains(needle) }
        } ?? snapshot.nodes
        let nodeValues = visibleNodes.map { node in
            var fields: [String: JSONValue] = [
                "element_ref": .string(node.elementRef), "role": .string(node.role),
                "label": .string(node.label), "bounds": rectValue(node.bounds), "enabled": .bool(node.enabled),
                "app": .string(node.appName), "frontmost_app": .bool(node.isFrontmostApp),
            ]
            if let names = node.secondaryActions, !names.isEmpty {
                fields["secondary_actions"] = .array(names.map(JSONValue.string))
            }
            if let windowTitle = node.windowTitle, !windowTitle.isEmpty {
                fields["window"] = .string(windowTitle)
            }
            if let frame,
               let pixel = try? CoordinateMapper.pixelPoint(
                screenPoint: ScreenPoint(x: node.bounds.x + node.bounds.width / 2,
                                         y: node.bounds.y + node.bounds.height / 2), in: frame) {
                fields["screenshot_point"] = .object([
                    "frame_id": .string(frame.id), "x": .number(pixel.x), "y": .number(pixel.y),
                ])
            }
            return JSONValue.object(fields)
        }
        // Group by owning application so a whole-screen observation cannot be
        // mistaken for a single app's UI.
        var perApp: [String: (count: Int, frontmost: Bool)] = [:]
        for node in visibleNodes {
            let current = perApp[node.appName] ?? (count: 0, frontmost: node.isFrontmostApp)
            perApp[node.appName] = (current.count + 1, current.frontmost || node.isFrontmostApp)
        }
        let allApps = Set(snapshot.nodes.map(\.appName)).sorted()
        let apps = perApp
            .map { name, info -> JSONValue in
                .object(["app": .string(name), "elements": .number(Double(info.count)),
                         "frontmost_app": .bool(info.frontmost)])
            }
            .sorted { lhs, rhs in
                guard case .object(let left) = lhs, case .object(let right) = rhs else { return false }
                guard case .number(let leftCount)? = left["elements"], case .number(let rightCount)? = right["elements"] else { return false }
                return leftCount > rightCount
            }
        var result: [String: JSONValue] = ["snapshot_id": .string(snapshot.id), "session_id": .string(snapshot.sessionID),
                        "coordinate_space": .string("macOS logical screen coordinates (global desktop origin), not screenshot pixels. Click accessible controls with element_ref; do not pass bounds x/y directly to coordinate actions."),
                        "partial": .bool(snapshot.isPartial), "nodes": .array(nodeValues),
                        "apps": .array(apps)]
        if perApp.count > 1 {
            result["multi_app_warning"] = .string("This observation contains elements from \(perApp.count) applications. Every node names its app; act only on elements whose app matches the task target.")
        }
        if let appFilter, !appFilter.isEmpty {
            result["app_filter"] = .string(appFilter)
            if visibleNodes.isEmpty {
                result["app_filter_warning"] = .string("No element belonged to app ‘\(appFilter)’. Applications present in this observation: \(allApps.joined(separator: ", ")).")
            }
        }
        if snapshot.isPartial {
            result["observation_warning"] = .string("Accessibility inspection was incomplete. Missing elements do not prove the controls are absent. Inspect the screenshot or observe again before deciding what is available.")
        }
        return .object(result)
    }

    /// What this session is bound to, and what the user currently has in front.
    ///
    /// A display session legitimately sees every application, so an observation
    /// that does not say so invites the caller to read the frontmost app as if it
    /// were the target. This is the field that stops that mistake.
    private func acknowledgeObservation(_ start: AgentSession, clientID: String) async throws {
        let current = try await coordinator.requireSession(start.id, clientID: clientID)
        guard current.targetGeneration == start.targetGeneration else { throw FrameHubError.staleFrame }
        observedGeneration[start.id] = current.targetGeneration
    }

    private func sessionScopeValue(sessionID: String, clientID: String) async -> [String: JSONValue] {
        guard let session = try? await coordinator.requireSession(sessionID, clientID: clientID) else { return [:] }
        let foreground = await TargetCatalog.foregroundApp()
        var target: [String: JSONValue] = ["delivery_mode": .string(session.deliveryMode.rawValue),
                                           "target_generation": .number(Double(session.targetGeneration))]
        var note: String
        switch session.target {
        case .browserTab(let id):
            target["type"] = .string("browser_tab")
            target["tab_id"] = .string(id)
            note = "Isolated WebKit tab. Use computer_browser state for the current document."
        case .window(let windowID):
            target["type"] = .string("window")
            target["window_id"] = .number(Double(windowID))
            let ownerPID = TargetCatalog.ownerPID(ofWindow: windowID)
            if let ownerPID, let foreground, foreground.pid == ownerPID {
                target["app"] = .string(foreground.name)
            }
            note = "Window session: the image and elements come from window \(windowID) only, never from the screen."
            if let foreground, foreground.pid != ownerPID {
                note += " \(foreground.name) is in front right now; it is not part of this session and its UI must be ignored."
            }
        case .display(let displayID):
            target["type"] = .string("display")
            target["display_id"] = .string(displayID)
            note = "Whole-screen session: the image and every element come from the entire display, so several applications are included. Each element names its app; only act on the task's application."
            if let foreground {
                note += " The frontmost application is \(foreground.name)."
            }
        }
        var values: [String: JSONValue] = ["session_target": .object(target),
                                          "observation_scope": .string(note)]
        if let foreground {
            values["foreground_app"] = .object(["name": .string(foreground.name),
                                                "pid": .number(Double(foreground.pid))])
        }
        return values
    }

    private func optionalAccessibilityTree(
        sessionID: String, clientID: String, maxElements: Int
    ) async -> (AccessibilitySnapshot?, String?) {
        do {
            return (try await coordinator.accessibilityTree(sessionID: sessionID, clientID: clientID,
                                                            maxElements: maxElements), nil)
        } catch {
            return (nil, error.localizedDescription)
        }
    }

    private struct ActionExpectation {
        let elementRef: String?
        let fieldValue: String?
        let selected: Bool?
        let sheetVisible: String?
    }

    private struct ExpectationVerdict {
        let effect: ActionEffect
        let reason: String?
        let next: String?
        let evidence: [String]
    }

    private static func fingerprint(_ args: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: args, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "unfingerprintable" }
        return text
    }

    private func rememberReceipt(_ value: JSONValue, key: String, fingerprint: String) {
        requestReceipts[key] = value
        requestFingerprints[key] = fingerprint
        requestReceiptOrder.append(key)
        while requestReceiptOrder.count > receiptCap {
            let evicted = requestReceiptOrder.removeFirst()
            requestReceipts.removeValue(forKey: evicted)
            requestFingerprints.removeValue(forKey: evicted)
            expireRequest(evicted)
        }
    }

    private func expireRequest(_ key: String) {
        evictedRequestKeys.insert(key)
        evictedRequestOrder.append(key)
        if evictedRequestOrder.count > Self.evictionMemoryCap {
            evictedRequestKeys.remove(evictedRequestOrder.removeFirst())
        }
    }

    private func expectedGeneration(_ args: [String: Any]) throws -> UInt64? {
        guard let value = try optionalInt(args, "target_generation") else { return nil }
        guard value > 0 else { throw ToolArgumentError.invalid("Invalid target_generation.") }
        return UInt64(value)
    }

    /// A lease owns its request ids. Closing it drops both cached receipts and
    /// the eviction memory, so the next lease starts from a clean sequence.
    private func forgetRequests(sessionID: String) {
        let prefixes = ["\(sessionID)|", "batch|\(sessionID)|"]
        requestReceiptOrder.removeAll { key in
            guard prefixes.contains(where: { key.hasPrefix($0) }) else { return false }
            requestReceipts.removeValue(forKey: key)
            requestFingerprints.removeValue(forKey: key)
            return true
        }
        evictedRequestOrder.removeAll { key in
            guard prefixes.contains(where: { key.hasPrefix($0) }) else { return false }
            evictedRequestKeys.remove(key)
            return true
        }
    }

    private func parseExpectation(_ args: [String: Any]) throws -> ActionExpectation? {
        guard let raw = args["expect"] else { return nil }
        guard let object = raw as? [String: Any] else {
            throw ToolArgumentError.invalid("expect must be an object.")
        }
        let fieldValue = object["field_value"] as? String
        let selected = object["selected"] as? Bool
        let sheetVisible = object["sheet_visible"] as? String
        let elementRef = (object["element_ref"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard fieldValue != nil || selected != nil || sheetVisible != nil else {
            throw ToolArgumentError.invalid("expect needs one of field_value, selected, sheet_visible.")
        }
        if fieldValue != nil || selected != nil {
            guard let elementRef, !elementRef.isEmpty else {
                throw ToolArgumentError.invalid("expect.field_value and expect.selected need element_ref.")
            }
        }
        return ActionExpectation(elementRef: elementRef, fieldValue: fieldValue,
                                 selected: selected, sheetVisible: sheetVisible)
    }

    /// Poll the AX view for a bounded time. A dispatched action is never
    /// repeated here: the verdict only describes what the target shows.
    private func evaluate(_ expectation: ActionExpectation, sessionID: String, clientID: String,
                          timeoutMilliseconds: Int) async -> ExpectationVerdict {
        let deadline = DispatchTime.now().uptimeNanoseconds &+ UInt64(timeoutMilliseconds) * 1_000_000
        var samples = 0
        var lastSource = expectation.sheetVisible != nil ? "sheet_absent" : "reference_expired"
        while true {
            samples += 1
            guard let session = try? await coordinator.requireSession(sessionID, clientID: clientID) else {
                return ExpectationVerdict(effect: .unknown, reason: "session_ended", next: "observe",
                                          evidence: ["postcondition_samples=\(samples)"])
            }
            if let title = expectation.sheetVisible {
                if await coordinator.accessibility.sheetVisible(title: title, target: session.target) {
                    return ExpectationVerdict(effect: .verified, reason: nil, next: "none",
                                              evidence: ["sheet_visible=\(title)@sample\(samples)"])
                }
                lastSource = "sheet_absent"
            }
            if expectation.fieldValue != nil || expectation.selected != nil {
                let match = await coordinator.accessibility.matchesExpectation(
                    elementRef: expectation.elementRef, fieldValue: expectation.fieldValue,
                    selected: expectation.selected, sessionID: sessionID)
                switch match {
                case true?:
                    return ExpectationVerdict(effect: .verified, reason: nil, next: "none",
                                              evidence: ["ax_readback@sample\(samples)"])
                case false?:
                    lastSource = "ax_mismatch"
                case nil:
                    lastSource = "reference_expired"
                }
            }
            if DispatchTime.now().uptimeNanoseconds >= deadline { break }
            try? await Task.sleep(for: .milliseconds(40))
        }
        let effect: ActionEffect = lastSource == "reference_expired" ? .unknown : .mismatch
        return ExpectationVerdict(
            effect: effect,
            reason: effect == .unknown ? "reference_expired" : "postcondition_timeout",
            next: "observe",
            evidence: ["\(lastSource)@sample\(samples)", "window_ms=\(timeoutMilliseconds)"]
        )
    }

    private func receiptValue(_ receipt: ActionReceipt) -> JSONValue {
        var object: [String: JSONValue] = ["action_id": .string(receipt.actionID),
                                          "route": .string(receipt.route.rawValue),
                                          "dispatch": .string(receipt.dispatch.rawValue),
                                          "effect": .string(receipt.effect.rawValue),
                                          "completed_at_monotonic_ns": .number(Double(receipt.completedAtMonotonicNanoseconds))]
        if let requestID = receipt.requestID { object["request_id"] = .string(requestID) }
        if let generation = receipt.targetGeneration { object["target_generation"] = .number(Double(generation)) }
        if let reason = receipt.reason { object["reason"] = .string(reason) }
        if let next = receipt.next { object["next"] = .string(next) }
        if let frameID = receipt.frameID { object["frame_id"] = .string(frameID) }
        if let point = receipt.resolvedScreenPoint {
            object["screen_point"] = .object(["x": .number(point.x), "y": .number(point.y)])
            object["screen_point_coordinate_space"] = .string("macOS logical screen coordinates (global desktop origin), not screenshot pixels")
        }
        if let age = receipt.frameAgeMilliseconds { object["frame_age_ms"] = .number(age) }
        if let warning = receipt.warning {
            object["warning"] = .string(warning)
        }
        if !receipt.evidence.isEmpty {
            object["evidence"] = .array(receipt.evidence.map(JSONValue.string))
        }
        if let verified = receipt.textDeliveryVerified {
            object["text_delivery_verified"] = .bool(verified)
            if !verified { object["text_delivery_warning"] = .string("Input was sent, but the readable text field did not reach the expected value within the bounded wait. Observe before continuing; do not repeat the input automatically.") }
        }
        return .object(object)
    }

    private func rectValue(_ rect: ScreenRect) -> JSONValue {
        .object(["x": .number(rect.x), "y": .number(rect.y), "width": .number(rect.width), "height": .number(rect.height)])
    }

    private func result(text: String, object: JSONValue) -> MCPToolResult {
        MCPToolResult(content: [.text(text)], structuredContent: object)
    }

    private func errorResult(_ error: Error) -> MCPToolResult {
        MCPToolResult(content: [.text(error.localizedDescription)], isError: true)
    }

    private func jsonText(_ value: JSONValue) -> String {
        guard let data = try? JSONEncoder().encode(value), let string = String(data: data, encoding: .utf8) else { return "{}" }
        return string
    }

    private func string(_ args: [String: Any], _ key: String) throws -> String {
        guard let value = args[key] as? String, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ToolArgumentError.invalid("Missing or empty ‘\(key)’." )
        }
        return value
    }

    private func number(_ args: [String: Any], _ key: String) throws -> Double {
        guard let value = args[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID(), value.doubleValue.isFinite else {
            throw ToolArgumentError.invalid("Missing or invalid numeric value ‘\(key)’." )
        }
        return value.doubleValue
    }

    private func int(_ args: [String: Any], _ key: String) throws -> Int {
        guard let value = args[key] as? NSNumber, CFGetTypeID(value) != CFBooleanGetTypeID() else {
            throw ToolArgumentError.invalid("Missing or invalid integer ‘\(key)’." )
        }
        let number = value.doubleValue
        guard number.isFinite, number.rounded() == number, number >= Double(Int.min), number <= Double(Int.max) else {
            throw ToolArgumentError.invalid("‘\(key)’ must be an integer." )
        }
        return Int(number)
    }

    private func optionalString(_ args: [String: Any], _ key: String) throws -> String? {
        guard let raw = args[key] else { return nil }
        guard let value = raw as? String, !value.isEmpty else {
            throw ToolArgumentError.invalid("‘\(key)’ must be a non-empty string.")
        }
        return value
    }

    private func optionalInt(_ args: [String: Any], _ key: String) throws -> Int? {
        guard args[key] != nil else { return nil }
        return try int(args, key)
    }

    private func optionalMouseButton(_ raw: Any?) throws -> MouseButton {
        guard let raw else { return .left }
        guard let value = raw as? String, let button = MouseButton(rawValue: value) else {
            throw ToolArgumentError.invalid("button must be left, right, or middle.")
        }
        return button
    }

    private func optionalStringArray(_ args: [String: Any], _ key: String) throws -> [String] {
        guard let raw = args[key] else { return [] }
        guard let values = raw as? [String] else { throw ToolArgumentError.invalid("‘\(key)’ must be an array of strings.") }
        return values
    }

    private func hasCoordinateArgs(_ args: [String: Any]) -> Bool {
        args["frame_id"] != nil || args["x"] != nil || args["y"] != nil
    }

    private func zoomRegion(_ args: [String: Any]) throws -> ScreenRect {
        guard let values = args["region"] as? [NSNumber], values.count == 4,
              values.allSatisfy({ CFGetTypeID($0) != CFBooleanGetTypeID() && $0.doubleValue.isFinite }) else {
            throw ToolArgumentError.invalid("region must contain four finite numbers: [x0, y0, x1, y1].")
        }
        let x0 = values[0].doubleValue
        let y0 = values[1].doubleValue
        let x1 = values[2].doubleValue
        let y1 = values[3].doubleValue
        guard x1 > x0, y1 > y0 else { throw ToolArgumentError.invalid("region must have positive width and height.") }
        return ScreenRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }

    private func scrollDeltas(direction: ScrollDirection, amount: Double) -> (x: Double, y: Double) {
        return switch direction {
        case .up: (0, -amount)
        case .down: (0, amount)
        case .left: (-amount, 0)
        case .right: (amount, 0)
        }
    }
}

enum ToolArgumentError: Error, LocalizedError {
    case invalid(String)
    var errorDescription: String? { if case .invalid(let message) = self { message } else { "Invalid tool arguments." } }
}
