import Foundation

public enum FileTokenStoreError: Error, LocalizedError, Sendable {
    case unsafeStoragePath
    case couldNotProtectStorage
    case invalidStoredData

    public var errorDescription: String? {
        switch self {
        case .unsafeStoragePath: "Computer Use agent storage must be a regular local file."
        case .couldNotProtectStorage: "Computer Use could not apply private permissions to its agent storage."
        case .invalidStoredData: "Computer Use agent storage could not be read."
        }
    }
}

/// Persists only one-way digests of agent bearer tokens. The private file and
/// parent directory avoid repeated login-keychain prompts for this local app.
public actor FileTokenStore: TokenStore {
    private let fileURL: URL

    public init(fileURL: URL? = nil) {
        if let fileURL {
            self.fileURL = fileURL.standardizedFileURL
        } else {
            let supportDirectory = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
                    .appendingPathComponent("Library/Application Support", isDirectory: true)
            self.fileURL = supportDirectory
                .appendingPathComponent("Computer Use", isDirectory: true)
                .appendingPathComponent("clients.json", isDirectory: false)
        }
    }

    public func loadAll() async throws -> [StoredClient] {
        return try loadUnlocked()
    }

    public func save(_ client: StoredClient) async throws {
        var clients = try loadUnlocked()
        clients.removeAll { $0.client.id == client.client.id }
        clients.append(client)
        try writeUnlocked(clients)
    }

    public func delete(clientID: String) async throws {
        var clients = try loadUnlocked()
        let originalCount = clients.count
        clients.removeAll { $0.client.id == clientID }
        if clients.count != originalCount { try writeUnlocked(clients) }
    }

    private func loadUnlocked() throws -> [StoredClient] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return [] }
        let values = try fileURL.resourceValues(forKeys: [.isSymbolicLinkKey])
        guard values.isSymbolicLink != true else { throw FileTokenStoreError.unsafeStoragePath }
        do {
            return try JSONDecoder().decode([StoredClient].self, from: Data(contentsOf: fileURL))
        } catch {
            throw FileTokenStoreError.invalidStoredData
        }
    }

    private func writeUnlocked(_ clients: [StoredClient]) throws {
        let directory = fileURL.deletingLastPathComponent()
        do {
            try FileManager.default.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(clients).write(to: fileURL, options: .atomic)
            try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: fileURL.path)
        } catch {
            throw FileTokenStoreError.couldNotProtectStorage
        }
    }
}
