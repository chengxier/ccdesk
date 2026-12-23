import Darwin
import Foundation
import Network
import XCTest
@testable import AgentCUACore

final class MCPHTTPAdapterTests: XCTestCase {
    func testLoopbackListenerServesInitializeAndToolDiscovery() async throws {
        let sessions = SessionManager()
        let clients = ClientRegistry(tokenStore: InMemoryTokenStore(), sessionManager: sessions)
        try await clients.load()
        let pairing = try await clients.addClient(name: "HTTP Test", scope: .observe)
        let coordinator = ComputerUseCoordinator(
            sessions: sessions, clients: clients, frameHub: FrameHub(), accessibility: AccessibilityReader(),
            actionEvents: ActionEventHub(), capture: HTTPTestCapture()
        )
        let registry = MCPConnectionRegistry(clients: clients, tools: ComputerTools(coordinator: coordinator))
        let bootstrap = MCPBootstrap()
        let port = try availableLoopbackPort()
        try await bootstrap.start(port: port, registry: registry)
        defer {
            Task {
                await bootstrap.stop()
                await registry.shutdown()
            }
        }

        let initialize = try await post(port: port, token: pairing.bearerToken, transportID: nil, body: [
            "jsonrpc": "2.0", "id": 1, "method": "initialize",
            "params": ["protocolVersion": "2025-11-25", "capabilities": [:], "clientInfo": ["name": "HTTP Test", "version": "1"]],
        ])
        XCTAssertEqual(initialize.status, 200)
        let transportID = try XCTUnwrap(initialize.headers.first { ($0.key as? String)?.caseInsensitiveCompare("Mcp-Session-Id") == .orderedSame }?.value as? String)
        let initObject = try XCTUnwrap(JSONSerialization.jsonObject(with: initialize.data) as? [String: Any])
        XCTAssertEqual((initObject["result"] as? [String: Any])?["protocolVersion"] as? String, "2025-11-25")

        let listed = try await post(port: port, token: pairing.bearerToken, transportID: transportID, body: [
            "jsonrpc": "2.0", "id": 2, "method": "tools/list", "params": [:],
        ])
        XCTAssertEqual(listed.status, 200)
        let listObject = try XCTUnwrap(JSONSerialization.jsonObject(with: listed.data) as? [String: Any])
        let result = try XCTUnwrap(listObject["result"] as? [String: Any])
        let tools = try XCTUnwrap(result["tools"] as? [[String: Any]])
        XCTAssertEqual(tools.count, ComputerToolCatalog.definitions.count)
    }

    private func post(port: UInt16, token: String, transportID: String?, body: [String: Any]) async throws -> (status: Int, headers: [AnyHashable: Any], data: Data) {
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/mcp")!)
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json, text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("http://localhost", forHTTPHeaderField: "Origin")
        if let transportID { request.setValue(transportID, forHTTPHeaderField: "Mcp-Session-Id") }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, response) = try await URLSession.shared.data(for: request)
        let http = try XCTUnwrap(response as? HTTPURLResponse)
        return (http.statusCode, http.allHeaderFields, data)
    }

    private func availableLoopbackPort() throws -> UInt16 {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { throw POSIXError(.EIO) }
        defer { _ = close(descriptor) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else { throw POSIXError(.EADDRINUSE) }
        var result = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &result) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(descriptor, $0, &length)
            }
        }
        guard named == 0 else { throw POSIXError(.EIO) }
        return UInt16(bigEndian: result.sin_port)
    }
}

private actor HTTPTestCapture: ScreenCaptureManaging {
    func start(target: CaptureTarget, sessionID: String, framesPerSecond: Int,
               maxLongEdge: Int, jpegQuality: Double) throws {}
    func stop() {}
}
