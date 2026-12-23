# Antigravity

Add the generated entry under `mcpServers` in Antigravity's MCP settings:

```json
{
  "mcpServers": {
    "agent-computer-use": {
      "serverUrl": "http://127.0.0.1:8765/mcp",
      "headers": {
        "Authorization": "Bearer <token copied from Computer Use>"
      }
    }
  }
}
```

For Antigravity App, open **Settings → Customizations → Installed MCP Servers**. For the IDE/CLI, use its MCP manager or global `~/.gemini/config/mcp_config.json`. Refresh the server list. For known workflows send one `computer_run` call with fresh `request_id`, `window_id` or unique `app`, and ordered steps. It checks exact labels, stops on mismatch and auto-closes. See [one-call tasks](../docs/guide.md#one-call-background-tasks). PiP follows the client. Click the front card to open its exact window. Use the toolbar to resize.

Antigravity supports Streamable HTTP with `serverUrl` and custom headers: <https://antigravity.google/docs/mcp>. Use `computer_observe` for a screenshot and accessibility tree in one call.

## Optional skill

Install the entire [window-clients/agent-computer-use-pip](window-clients/agent-computer-use-pip/SKILL.md) directory in your Antigravity skills directory. Keep any existing customization and references. Reload the client and verify that it can discover `computer_run` before trying a background task.
