import Foundation

enum HostProfile: String, CaseIterable, Identifiable {
    case hermes
    case dsh
    case antigravity
    case claudeCodeViaCCSwitch

    var id: String { rawValue }

    var title: String {
        switch self {
        case .hermes: "Hermes"
        case .dsh: "DeepSeek Harness"
        case .antigravity: "Antigravity"
        case .claudeCodeViaCCSwitch: "Claude Code via CC Switch"
        }
    }

    var documentationURL: URL {
        let raw = switch self {
        case .hermes: "https://github.com/hermes-agent-org/hermes/blob/main/website/docs/user-guide/features/mcp.md"
        case .dsh: "https://deepseek-harness.github.io/deepseek-harness/guide/mcp-memory"
        case .antigravity: "https://antigravity.google/docs/mcp"
        case .claudeCodeViaCCSwitch: "https://code.claude.com/docs/en/mcp"
        }
        return URL(string: raw)!
    }

    var steps: [String] {
        switch self {
        case .hermes:
            ["Add the YAML entry under mcp_servers in ~/.hermes/config.yaml.", "Restart Hermes or run /reload-mcp, then confirm the computer-use tools appear."]
        case .dsh:
            ["Add the plugin row to the selected DSH profile’s Cordis overlay.", "Enable the row and reload the profile. The endpoint must be running locally before DSH connects."]
        case .antigravity:
            ["In Antigravity, open Settings → Customizations → MCP, or edit the global mcp_config.json.", "Add the entry using the server name agent-computer-use, then refresh the MCP server list."]
        case .claudeCodeViaCCSwitch:
            ["In CC Switch, open the MCP server manager and add an HTTP/Streamable HTTP server.", "Use the agent-computer-use name, URL and Authorization header shown in the JSON entry; enable it for Claude Code, then run /mcp to check status."]
        }
    }
}

struct HostSetupGuide {
    let profile: HostProfile
    let configText: String
    let steps: [String]
    let documentationURL: URL
}

enum HostSetupGuideFactory {
    static func make(profile: HostProfile, endpoint: String, bearerToken: String) -> HostSetupGuide {
        let config: String
        switch profile {
        case .hermes:
            config = """
            mcp_servers:
              computer_use:
                url: \(yamlQuote(endpoint))
                headers:
                  Authorization: \(yamlQuote("Bearer \(bearerToken)"))
                timeout: 330
            """
        case .dsh:
            config = """
            - insert:
                - id: agent-computer-use
                  name: '@deepseek-ai/dsh-mcp-client'
                  config:
                    serverName: agent_computer_use
                    transport: streamable-http
                    url: \(yamlQuote(endpoint))
                    headers:
                      Authorization: \(yamlQuote("Bearer \(bearerToken)"))
                    toolCallTimeoutMs: 330000
                    failOnStartupError: false
            """
        case .antigravity:
            config = json([
                "mcpServers": [
                    "agent-computer-use": [
                        "serverUrl": endpoint,
                        "headers": ["Authorization": "Bearer \(bearerToken)"],
                    ],
                ],
            ])
        case .claudeCodeViaCCSwitch:
            config = json([
                "mcpServers": [
                    "agent-computer-use": [
                        "type": "http",
                        "url": endpoint,
                        "headers": ["Authorization": "Bearer \(bearerToken)"],
                    ],
                ],
            ])
        }
        return HostSetupGuide(profile: profile, configText: config, steps: profile.steps,
                              documentationURL: profile.documentationURL)
    }

    private static func json(_ value: [String: Any]) -> String {
        guard JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys]),
              let string = String(data: data, encoding: .utf8) else { return "" }
        return string
    }

    private static func yamlQuote(_ value: String) -> String {
        let encoded = tomlQuote(value)
        return encoded
    }

    private static func tomlQuote(_ value: String) -> String {
        let escaped = value
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "\n", with: "\\n")
            .replacingOccurrences(of: "\r", with: "\\r")
        return "\"\(escaped)\""
    }
}
