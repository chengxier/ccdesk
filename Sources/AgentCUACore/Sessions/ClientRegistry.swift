import CryptoKit
import Foundation
import Security

public struct ClientDescriptor: Codable, Equatable, Sendable, Identifiable {
    public let id: String
    public let name: String
    public let scope: ClientScope

    public init(id: String = UUID().uuidString, name: String, scope: ClientScope) {
        self.id = id
        self.name = name
        self.scope = scope
    }
}

public struct StoredClient: Codable, Equatable, Sendable {
    public let client: ClientDescriptor
    public let tokenDigest: Data

    public init(client: ClientDescriptor, tokenDigest: Data) {
        self.client = client
        self.tokenDigest = tokenDigest
    }
}

public struct ClientPairing: Sendable {
    public let client: ClientDescriptor
    public let bearerToken: String
}

public protocol TokenStore: Sendable {
    func loadAll() async throws -> [StoredClient]
    func save(_ client: StoredClient) async throws
    func delete(clientID: String) async throws
}

public enum ClientRegistryError: Error, LocalizedError, Sendable {
    case notLoaded
    case invalidName
    case secureRandomFailed

    public var errorDescription: String? {
        switch self {
        case .notLoaded: "The agent registry has not loaded its saved pairings."
        case .invalidName: "An agent name between 1 and 80 characters is required."
        case .secureRandomFailed: "The system could not generate a secure pairing token."
        }
    }
}

public actor InMemoryTokenStore: TokenStore {
    private var clients: [String: StoredClient] = [:]

    public init() {}
    public func loadAll() -> [StoredClient] { Array(clients.values) }
    public func save(_ client: StoredClient) { clients[client.client.id] = client }
    public func delete(clientID: String) { clients.removeValue(forKey: clientID) }
}

public actor ClientRegistry {
    private let tokenStore: any TokenStore
    private let sessionManager: SessionManager?
    private var clients: [String: StoredClient] = [:]
    private var loaded = false

    public init(tokenStore: any TokenStore, sessionManager: SessionManager? = nil) {
        self.tokenStore = tokenStore
        self.sessionManager = sessionManager
    }

    public func load() async throws {
        clients = Dictionary(uniqueKeysWithValues: try await tokenStore.loadAll().map { ($0.client.id, $0) })
        loaded = true
    }

    public func listClients() throws -> [ClientDescriptor] {
        guard loaded else { throw ClientRegistryError.notLoaded }
        return clients.values.map(\.client).sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    public func addClient(name: String, scope: ClientScope) async throws -> ClientPairing {
        guard loaded else { throw ClientRegistryError.notLoaded }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanName.isEmpty, cleanName.count <= 80 else { throw ClientRegistryError.invalidName }
        let token = try Self.makeToken()
        let descriptor = ClientDescriptor(name: cleanName, scope: scope)
        let digest = Data(SHA256.hash(data: Data(token.utf8)))
        let stored = StoredClient(client: descriptor, tokenDigest: digest)
        try await tokenStore.save(stored)
        clients[descriptor.id] = stored
        return ClientPairing(client: descriptor, bearerToken: token)
    }

    public func authenticate(bearerToken: String) throws -> ClientDescriptor? {
        guard loaded else { throw ClientRegistryError.notLoaded }
        let suppliedDigest = Data(SHA256.hash(data: Data(bearerToken.utf8)))
        for stored in clients.values where Self.constantTimeEqual(stored.tokenDigest, suppliedDigest) {
            return stored.client
        }
        return nil
    }

    public func revoke(clientID: String) async throws {
        guard loaded else { throw ClientRegistryError.notLoaded }
        try await tokenStore.delete(clientID: clientID)
        clients.removeValue(forKey: clientID)
        await sessionManager?.closeSessions(for: clientID)
    }

    private static func makeToken() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else { throw ClientRegistryError.secureRandomFailed }
        return Data(bytes).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    private static func constantTimeEqual(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (left, right) in zip(lhs, rhs) { difference |= left ^ right }
        return difference == 0
    }
}
