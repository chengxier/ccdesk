import Foundation
import OSLog

public actor MCPConnectionRegistry {
    private static let hostLogger = Logger(subsystem: "com.zhangcheng.AgentCUA", category: "HostApplication")
    private struct TransportSession: Sendable {
        let client: ClientDescriptor
        let protocolVersion: String
        /// Application that opened this transport session, resolved while the
        /// initialize connection was still open. The peer port is ephemeral, so
        /// it cannot be looked up later.
        let host: HostApplication?
        /// What the client says it is (`initialize.params.clientInfo.name`).
        let clientInfoName: String?
        var lastActivityNanoseconds: UInt64
    }

    private let clients: ClientRegistry
    private let tools: ComputerTools
    private var sessions: [String: TransportSession] = [:]
    private var cleanupTask: Task<Void, Never>?
    private let maxBodyBytes: Int
    private let transportIdleTimeoutNanoseconds: UInt64 = 30 * 60 * 1_000_000_000

    public init(clients: ClientRegistry, tools: ComputerTools, maxBodyBytes: Int = 1_048_576) {
        self.clients = clients
        self.tools = tools
        self.maxBodyBytes = max(16_384, maxBodyBytes)
    }

    public func handle(_ request: MCPHTTPRequest, peerPort: UInt16? = nil) async -> MCPHTTPResponse {
        startCleanupIfNeeded()
        await expireIdleTransportSessions()
        guard request.path == "/mcp" else { return response(status: 404, message: "Not found.") }
        guard Self.isLoopbackHost(request.headers["host"]) else { return response(status: 403, message: "Host must be localhost.") }
        guard Self.isAllowedOrigin(request.headers["origin"]) else { return response(status: 403, message: "Origin is not allowed.") }

        let client: ClientDescriptor
        do {
            guard let token = Self.bearerToken(request.headers["authorization"]),
                  let authenticated = try await clients.authenticate(bearerToken: token) else {
                return response(status: 401, message: "A valid agent bearer token is required.", headers: ["WWW-Authenticate": "Bearer"])
            }
            client = authenticated
        } catch {
            return response(status: 503, message: "The agent registry is unavailable.")
        }

        switch request.method.uppercased() {
        case "POST": return await handlePost(request, client: client, peerPort: peerPort)
        case "DELETE": return await handleDelete(request, client: client)
        case "GET": return response(status: 405, message: "Standalone server-sent events are not enabled.", headers: ["Allow": "POST, DELETE"])
        case "OPTIONS": return MCPHTTPResponse(status: 204, headers: [
            "Allow": "POST, DELETE, OPTIONS",
            "Access-Control-Allow-Methods": "POST, DELETE, OPTIONS",
            "Access-Control-Allow-Headers": "Authorization, Content-Type, Accept, Mcp-Session-Id, Mcp-Protocol-Version",
        ])
        default: return response(status: 405, message: "Method not allowed.", headers: ["Allow": "POST, DELETE, OPTIONS"])
        }
    }

    public func shutdown(clientID: String? = nil) async {
        if clientID == nil {
            cleanupTask?.cancel()
            cleanupTask = nil
        }
        let matching = sessions.filter { clientID == nil || $0.value.client.id == clientID }
        for (sessionID, value) in matching {
            sessions.removeValue(forKey: sessionID)
            await tools.closeTransportSession(sessionID, clientID: value.client.id)
        }
        if let clientID { await tools.revokeClient(clientID) }
    }

    private func handlePost(_ request: MCPHTTPRequest, client: ClientDescriptor, peerPort: UInt16?) async -> MCPHTTPResponse {
        guard request.body.count <= maxBodyBytes else { return response(status: 413, message: "Request body is too large.") }
        guard Self.isJSONContentType(request.headers["content-type"]) else {
            return response(status: 415, message: "Content-Type must be application/json.")
        }
        guard Self.acceptsJSON(request.headers["accept"]) else {
            return response(status: 406, message: "Accept must include application/json for JSON response mode.")
        }
        let envelope: [String: Any]
        do {
            let value = try JSONSerialization.jsonObject(with: request.body, options: [.fragmentsAllowed])
            guard let object = value as? [String: Any] else { return response(status: 400, message: "MCP request must be a JSON object.") }
            envelope = object
        } catch {
            return response(status: 400, message: "Request body is not valid JSON.")
        }
        guard envelope["jsonrpc"] as? String == "2.0", let method = envelope["method"] as? String else {
            return response(status: 400, message: "MCP request requires jsonrpc ‘2.0’ and a method.")
        }
        let requestID = envelope["id"]
        if requestID != nil, !Self.isValidRequestID(requestID) {
            return response(status: 400, message: "JSON-RPC id must be a string or number.")
        }
        let params = envelope["params"] as? [String: Any] ?? [:]

        if method == "initialize" {
            guard requestID != nil else { return response(status: 400, message: "initialize must be a request with an id.") }
            return await handleInitialize(params: params, requestID: requestID!, client: client, peerPort: peerPort)
        }

        guard let transportID = request.headers["mcp-session-id"], let session = sessions[transportID] else {
            return response(status: 404, message: "MCP session is missing or expired.")
        }
        guard session.client.id == client.id else { return response(status: 403, message: "MCP session belongs to another paired agent.") }
        var activeSession = session
        activeSession.lastActivityNanoseconds = DispatchTime.now().uptimeNanoseconds
        sessions[transportID] = activeSession
        if let versionHeader = request.headers["mcp-protocol-version"], versionHeader != session.protocolVersion {
            return response(status: 400, message: "Mcp-Protocol-Version does not match the negotiated version.")
        }

        switch method {
        case "notifications/initialized", "notifications/cancelled":
            guard requestID == nil else { return jsonError(requestID, code: -32600, message: "Notifications must not include an id.", status: 400,
                                                           protocolVersion: session.protocolVersion) }
            return MCPHTTPResponse(status: 202, headers: ["Mcp-Protocol-Version": session.protocolVersion])
        case "ping":
            guard let requestID else { return MCPHTTPResponse(status: 202, headers: ["Mcp-Protocol-Version": session.protocolVersion]) }
            return jsonResponse(id: requestID, result: [:], protocolVersion: session.protocolVersion)
        case "resources/list", "resources/templates/list", "resources/read":
            guard let requestID else { return MCPHTTPResponse(status: 202) }
            let result: [String: Any]
            if method == "resources/list" { result = ["resources": [SessionWidget.descriptor]] }
            else if method == "resources/templates/list" { result = ["resourceTemplates": []] }
            else {
                guard params["uri"] as? String == SessionWidget.uri, let item = try? SessionWidget.load() else {
                    return jsonError(requestID, code: -32002, message: "Unknown resource.", status: 200,
                                     protocolVersion: session.protocolVersion)
                }
                result = ["contents": [item]]
            }
            return jsonResponse(id: requestID, result: result, protocolVersion: session.protocolVersion)
        case "tools/list":
            guard let requestID else { return MCPHTTPResponse(status: 202, headers: ["Mcp-Protocol-Version": session.protocolVersion]) }
            let result: [String: Any] = ["tools": ComputerToolCatalog.definitions.map { definition in
                var tool = Self.jsonObject(definition)
                if definition.name == "computer_session_open" {
                    tool["_meta"] = ["ui": ["resourceUri": SessionWidget.uri]]
                }
                return tool
            }]
            return jsonResponse(id: requestID, result: result, protocolVersion: session.protocolVersion)
        case "tools/call":
            guard let requestID else { return MCPHTTPResponse(status: 202, headers: ["Mcp-Protocol-Version": session.protocolVersion]) }
            guard let name = params["name"] as? String else {
                return jsonError(requestID, code: -32602, message: "tools/call requires a tool name.", status: 200,
                                 protocolVersion: session.protocolVersion)
            }
            let arguments = params["arguments"] as? [String: Any] ?? [:]
            guard JSONSerialization.isValidJSONObject(arguments), let argumentsData = try? JSONSerialization.data(withJSONObject: arguments) else {
                return jsonError(requestID, code: -32602, message: "Tool arguments must be a JSON object.", status: 200,
                                 protocolVersion: session.protocolVersion)
            }
            let toolResult = await tools.call(name: name, arguments: argumentsData, transportSessionID: transportID, client: client, host: session.host, clientInfoName: session.clientInfoName)
            // A DELETE, expiry, or shutdown can arrive while an opening call is
            // suspended. Its first cleanup may run before the app session exists.
            guard sessions[transportID] != nil else {
                await tools.closeTransportSession(transportID, clientID: client.id)
                return response(status: 404, message: "MCP session closed while the tool was running.")
            }
            let resultObject = Self.jsonObject(toolResult)
            return jsonResponse(id: requestID, result: resultObject, protocolVersion: session.protocolVersion)
        default:
            if requestID == nil { return MCPHTTPResponse(status: 202, headers: ["Mcp-Protocol-Version": session.protocolVersion]) }
            return jsonError(requestID, code: -32601, message: "Method not found: \(method).", status: 200,
                             protocolVersion: session.protocolVersion)
        }
    }

    private func handleInitialize(params: [String: Any], requestID: Any, client: ClientDescriptor, peerPort: UInt16?) async -> MCPHTTPResponse {
        let requestedVersion = params["protocolVersion"] as? String
        guard let negotiated = MCPProtocolVersion.negotiate(requestedVersion) else {
            return jsonError(requestID, code: -32602, message: "Unsupported MCP protocol version.", status: 400)
        }
        if let prior = params["_meta"] as? [String: Any], prior["protocolVersion"] as? String == "2026-07-28" {
            return jsonError(requestID, code: -32602, message: "This server currently supports the MCP 2025-11-25 handshake protocol.", status: 400)
        }
        let transportID = UUID().uuidString
        var host: HostApplication?
        if let peerPort {
            host = await PeerProcess.hostApplication(forLocalPort: peerPort)
        }
        let clientInfoName = (params["clientInfo"] as? [String: Any])?["name"] as? String
        Self.hostLogger.notice("initialize peerPort=\(peerPort ?? 0, privacy: .public) host=\(host?.name ?? "nil", privacy: .public) clientInfo=\(clientInfoName ?? "nil", privacy: .public)")
        sessions[transportID] = TransportSession(client: client, protocolVersion: negotiated,
                                                 host: host,
                                                 clientInfoName: clientInfoName,
                                                 lastActivityNanoseconds: DispatchTime.now().uptimeNanoseconds)
        let result: [String: Any] = [
            "protocolVersion": negotiated,
            "capabilities": ["tools": ["listChanged": false], "resources": ["listChanged": false, "subscribe": false]],
            "serverInfo": ["name": "computer-use", "version": AgentCUACore.version,
                           "instance_id": tools.instanceID],
            "instructions": "Prefer computer_run for known desktop tasks. Send expect, click, fill, read or window switches together once. It opens, checks and closes automatically. No preliminary listing needed for a unique app or known window ID. For uncertain tasks use computer_observe, then computer_batch with a fresh frame. Only readback proves effects. Never repeat uncertain input. Use computer_browser for isolated hidden tabs. Keep input in the background unless foreground is explicitly authorized. Close retained sessions.",
        ]
        return jsonResponse(id: requestID, result: result, protocolVersion: negotiated,
                            extraHeaders: ["Mcp-Session-Id": transportID])
    }

    private func handleDelete(_ request: MCPHTTPRequest, client: ClientDescriptor) async -> MCPHTTPResponse {
        guard let transportID = request.headers["mcp-session-id"], let session = sessions[transportID] else {
            return response(status: 404, message: "MCP session is missing or expired.")
        }
        guard session.client.id == client.id else { return response(status: 403, message: "MCP session belongs to another paired agent.") }
        sessions.removeValue(forKey: transportID)
        await tools.closeTransportSession(transportID, clientID: client.id)
        return MCPHTTPResponse(status: 200, headers: ["Mcp-Protocol-Version": session.protocolVersion])
    }

    private func startCleanupIfNeeded() {
        guard cleanupTask == nil else { return }
        cleanupTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(60))
                guard !Task.isCancelled, let self else { return }
                await self.expireIdleTransportSessions()
            }
        }
    }

    private func expireIdleTransportSessions() async {
        let now = DispatchTime.now().uptimeNanoseconds
        let expired = sessions.filter { _, session in
            now >= session.lastActivityNanoseconds && now - session.lastActivityNanoseconds >= transportIdleTimeoutNanoseconds
        }
        for (sessionID, session) in expired {
            sessions.removeValue(forKey: sessionID)
            await tools.closeTransportSession(sessionID, clientID: session.client.id)
        }
    }

    private func jsonResponse(id: Any, result: [String: Any], protocolVersion: String, extraHeaders: [String: String] = [:]) -> MCPHTTPResponse {
        var object: [String: Any] = ["jsonrpc": "2.0", "id": id, "result": result]
        guard JSONSerialization.isValidJSONObject(object), let body = try? JSONSerialization.data(withJSONObject: object) else {
            object["result"] = [:]
            return response(status: 500, message: "Could not encode MCP response.")
        }
        var headers = ["Content-Type": "application/json", "Mcp-Protocol-Version": protocolVersion]
        headers.merge(extraHeaders) { _, new in new }
        return MCPHTTPResponse(status: 200, headers: headers, body: body)
    }

    private func jsonError(_ id: Any?, code: Int, message: String, status: Int, protocolVersion: String? = nil) -> MCPHTTPResponse {
        let value: Any = id ?? NSNull()
        let body = (try? JSONSerialization.data(withJSONObject: [
            "jsonrpc": "2.0", "id": value, "error": ["code": code, "message": message],
        ])) ?? Data()
        var headers = ["Content-Type": "application/json"]
        if let protocolVersion { headers["Mcp-Protocol-Version"] = protocolVersion }
        return MCPHTTPResponse(status: status, headers: headers, body: body)
    }

    private func response(status: Int, message: String, headers: [String: String] = [:]) -> MCPHTTPResponse {
        let data = try? JSONSerialization.data(withJSONObject: ["error": message])
        var responseHeaders = ["Content-Type": "application/json"]
        responseHeaders.merge(headers) { _, new in new }
        return MCPHTTPResponse(status: status, headers: responseHeaders, body: data ?? Data())
    }

    private static func jsonObject<T: Encodable>(_ value: T) -> [String: Any] {
        guard let data = try? JSONEncoder().encode(value), let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [:] }
        return object
    }

    private static func isValidRequestID(_ value: Any?) -> Bool {
        guard let value else { return false }
        if value is String { return true }
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) != CFBooleanGetTypeID() && number.doubleValue.isFinite
    }

    private static func bearerToken(_ authorization: String?) -> String? {
        guard let authorization else { return nil }
        let parts = authorization.split(separator: " ", maxSplits: 1).map(String.init)
        guard parts.count == 2, parts[0].caseInsensitiveCompare("Bearer") == .orderedSame else { return nil }
        return parts[1]
    }

    private static func isJSONContentType(_ value: String?) -> Bool {
        guard let value else { return false }
        return value.split(separator: ";", maxSplits: 1).first?.trimmingCharacters(in: .whitespaces).lowercased() == "application/json"
    }

    private static func acceptsJSON(_ value: String?) -> Bool {
        guard let value else { return false }
        return value.split(separator: ",").contains { part in
            part.trimmingCharacters(in: .whitespaces).lowercased().hasPrefix("application/json")
        }
    }

    private static func isLoopbackHost(_ value: String?) -> Bool {
        guard let value, !value.isEmpty else { return false }
        let host = value.split(separator: ":", maxSplits: 1).first.map(String.init)?.lowercased()
        return host == "127.0.0.1" || host == "localhost" || host == "[::1]" || host == "::1"
    }

    private static func isAllowedOrigin(_ value: String?) -> Bool {
        guard let value else { return true }
        guard let components = URLComponents(string: value), let host = components.host?.lowercased() else { return false }
        return host == "localhost" || host == "127.0.0.1" || host == "::1"
    }
}
