import CryptoKit
import Foundation
import XCTest
@testable import AgentCUACore

final class FileTokenStoreTests: XCTestCase {
    func testPairingSurvivesRestartAndRevocation() async throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("AgentCUATokenStore-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("clients.json")
        let token = "test-agent-token"
        let digest = Data(SHA256.hash(data: Data(token.utf8)))
        let client = ClientDescriptor(id: "client-1", name: "Hermes", scope: .control)
        let store = FileTokenStore(fileURL: fileURL)

        let missing = try await store.loadAll()
        XCTAssertTrue(missing.isEmpty)
        try await store.save(StoredClient(client: client, tokenDigest: digest))

        let restarted = FileTokenStore(fileURL: fileURL)
        let registry = ClientRegistry(tokenStore: restarted)
        try await registry.load()
        let authenticated = try await registry.authenticate(bearerToken: token)
        XCTAssertEqual(authenticated, client)

        let directoryMode = try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions] as? NSNumber
        let fileMode = try FileManager.default.attributesOfItem(atPath: fileURL.path)[.posixPermissions] as? NSNumber
        XCTAssertEqual(directoryMode?.intValue, 0o700)
        XCTAssertEqual(fileMode?.intValue, 0o600)

        try await restarted.delete(clientID: client.id)
        let revoked = try await restarted.loadAll()
        XCTAssertTrue(revoked.isEmpty)
    }
}
