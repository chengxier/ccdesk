import Foundation

public struct MCPHTTPRequest: Sendable {
    public let method: String
    public let path: String
    public let headers: [String: String]
    public let body: Data

    public init(method: String, path: String, headers: [String: String], body: Data) {
        self.method = method
        self.path = path
        self.headers = Dictionary(headers.map { ($0.key.lowercased(), $0.value) }, uniquingKeysWith: { first, _ in first })
        self.body = body
    }
}

public struct MCPHTTPResponse: Sendable {
    public let status: Int
    public let headers: [String: String]
    public let body: Data

    public init(status: Int, headers: [String: String] = [:], body: Data = Data()) {
        self.status = status
        self.headers = headers
        self.body = body
    }
}

public struct MCPContent: Codable, Equatable, Sendable {
    public let type: String
    public let text: String?
    public let data: String?
    public let mimeType: String?

    public static func text(_ text: String) -> MCPContent {
        MCPContent(type: "text", text: text, data: nil, mimeType: nil)
    }

    public static func image(_ data: Data, mimeType: String) -> MCPContent {
        MCPContent(type: "image", text: nil, data: data.base64EncodedString(), mimeType: mimeType)
    }
}

public struct MCPToolResult: Codable, Equatable, Sendable {
    public let content: [MCPContent]
    public let isError: Bool
    public let structuredContent: JSONValue?

    public init(content: [MCPContent], isError: Bool = false, structuredContent: JSONValue? = nil) {
        self.content = content
        self.isError = isError
        self.structuredContent = structuredContent
    }
}

public struct MCPToolDefinition: Codable, Equatable, Sendable {
    public let name: String
    public let description: String
    public let inputSchema: JSONValue

    public init(name: String, description: String, inputSchema: JSONValue) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
    }
}

public enum MCPProtocolVersion {
    public static let latest = "2025-11-25"
    public static let supported = ["2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05"]

    public static func negotiate(_ requested: String?) -> String? {
        guard let requested else { return latest }
        return supported.contains(requested) ? requested : nil
    }
}
