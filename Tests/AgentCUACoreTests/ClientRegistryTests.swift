import XCTest
@testable import AgentCUACore

final class ClientRegistryTests: XCTestCase {
    func testPairingAuthenticatesAndRevocationInvalidatesToken() async throws {
        let store = InMemoryTokenStore()
        let sessions = SessionManager()
        let registry = ClientRegistry(tokenStore: store, sessionManager: sessions)
        try await registry.load()

        let pairing = try await registry.addClient(name: "Hermes", scope: .control)
        _ = try await sessions.openSession(clientID: pairing.client.id, clientName: pairing.client.name,
                                           scope: pairing.client.scope, title: "Active task", target: .display(id: "main"))
        XCTAssertEqual(pairing.client.name, "Hermes")
        XCTAssertFalse(pairing.bearerToken.isEmpty)
        let authenticated = try await registry.authenticate(bearerToken: pairing.bearerToken)
        XCTAssertEqual(authenticated, pairing.client)

        try await registry.revoke(clientID: pairing.client.id)
        let revoked = try await registry.authenticate(bearerToken: pairing.bearerToken)
        XCTAssertNil(revoked)
        let activeSession = await sessions.activeSession()
        XCTAssertNil(activeSession)
    }

    func testPersistedPairingCanAuthenticateAfterReload() async throws {
        let store = InMemoryTokenStore()
        let first = ClientRegistry(tokenStore: store)
        try await first.load()
        let pairing = try await first.addClient(name: "DSH", scope: .observe)

        let restarted = ClientRegistry(tokenStore: store)
        try await restarted.load()
        let authenticated = try await restarted.authenticate(bearerToken: pairing.bearerToken)
        XCTAssertEqual(authenticated, pairing.client)
    }
}
