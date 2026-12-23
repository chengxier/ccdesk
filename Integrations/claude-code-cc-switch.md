# Claude Code through CC Switch

In CC Switch's MCP manager, add a remote HTTP server and enable it for Claude Code. The Claude Code JSON entry is:

```json
{
  "mcpServers": {
    "agent-computer-use": {
      "type": "http",
      "url": "http://127.0.0.1:8765/mcp",
      "headers": {
        "Authorization": "Bearer <token copied from Computer Use>"
      }
    }
  }
}
```

For known workflows send one `computer_run` call with fresh `request_id`, `window_id` or unique `app`, and ordered steps. It checks exact labels, stops on mismatch and auto-closes. See [one-call tasks](../docs/guide.md#one-call-background-tasks). PiP follows the client. Click the front card to open its exact window. Use the toolbar to resize. Keep the app running on the same Mac as Claude Code. For the local text-only preset, use `computer_accessibility_tree`. The separate server name can coexist with an existing `computer-use` provider.

Claude Code's official MCP docs accept HTTP servers with an `Authorization` header. CC Switch v4.0.22 lists support for both stdio and Streamable HTTP MCP servers. Sources: <https://code.claude.com/docs/en/mcp> · <https://github.com/farion1231/cc-switch/releases>.

## Optional skill

Install the entire [window-clients/agent-computer-use-pip](window-clients/agent-computer-use-pip/SKILL.md) directory in your Claude Code skills directory. Keep any existing customization and references. Reload the client and verify that it can discover `computer_run` before trying a background task.
