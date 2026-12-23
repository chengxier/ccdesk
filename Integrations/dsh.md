# DeepSeek Harness

DSH connects through its `@deepseek-ai/dsh-mcp-client` plugin. Add the generated row to the selected profile's Cordis overlay and enable it:

```yaml
- insert:
    - id: agent-computer-use
      name: '@deepseek-ai/dsh-mcp-client'
      config:
        serverName: agent_computer_use
        transport: streamable-http
        url: http://127.0.0.1:8765/mcp
        headers:
          Authorization: Bearer <token copied from Computer Use>
        toolCallTimeoutMs: 330000
        failOnStartupError: false
```

The app must already be running locally when DSH connects. Call `computer_list_windows` before opening a session. The selected session then appears in the system PIP.

DSH documents the remote `streamable-http` transport, URL, and headers in its MCP client reference: <https://deepseek-harness.github.io/deepseek-harness/guide/mcp-memory>. Prefer `computer_observe` to reduce separate screenshot and accessibility calls.
