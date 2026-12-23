# Hermes

Use Hermes as an authenticated HTTP MCP client.

Add the generated entry under `mcp_servers` in `~/.hermes/config.yaml`:

```yaml
mcp_servers:
  computer_use:
    url: http://127.0.0.1:8765/mcp
    headers:
      Authorization: Bearer <token copied from Computer Use>
    timeout: 330
```

Restart Hermes or run `/reload-mcp`. For known workflows send one `computer_run` call with fresh `request_id`, `window_id` or unique `app`, and ordered steps. It checks exact labels, stops on mismatch and auto-closes. See [one-call tasks](../docs/guide.md#one-call-background-tasks). PiP follows the client. Click the front card to open its exact window. Use the toolbar to resize. For interactive work, open a regular session. Read `computer_accessibility_tree` first and use fresh `element_ref` values. Use `computer_observe` when the task needs a screenshot and the selected model can process one directly.

Hermes exposes this server's tools under names such as `mcp__computer_use__computer_list_windows` and `mcp__computer_use__computer_session_open`. For desktop tasks, have Hermes use the `mcp__computer_use__computer_*` tools as the single active control path; this makes the intended MCP provider explicit when Hermes's built-in `computer_use` tools are also enabled. If an older CUA provider is also connected, disable it through its own supported settings or avoid invoking both providers in the same task so two controllers do not compete. This app only provides setup instructions; it does not edit Hermes configuration.

The app endpoint must remain on the same Mac as Hermes. Replace the sample port with the endpoint shown in the app. Hermes documents HTTP MCP servers with `url` and `headers` in its MCP configuration reference: <https://github.com/hermes-agent-org/hermes/blob/main/website/docs/user-guide/features/mcp.md>.

### Updating the app's tool schemas

The installed shared Hermes gateway keeps a live tool manifest across CLI invocations. Its `reload.mcp` currently reconciles server configuration; unchanged entries are not reconnected. Consequently, replacing Computer Use.app and opening a new chat can still expose old parameter schemas. A disk-cache refresh alone is insufficient.

When an app update changes tool schemas, finish active computer tasks, temporarily disable only `mcp_servers.computer_use`, run Hermes's supported MCP reload, restore that entry, and reload again. Preserve the token and other server settings. Verify the gateway reports `removed: computer_use` followed by `added: computer_use`; a `no server changes` response does not establish fresh schema discovery. For this build, `computer_batch.actions.items.properties` must contain 21 fields, including `action_type` and `element_ref`. Check through the agent's actual `tool_describe` response, not only a direct HTTP probe.

## Optional skill

Install the entire [agent-computer-use-pip](agent-computer-use-pip/SKILL.md) directory in your Hermes skills directory. Keep any existing customization and references. Reload the client and verify that it can discover `computer_run` before trying a background task.
