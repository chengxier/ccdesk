# VelaDesk · Operator guide

Run all commands from the repository root. The app bundle is named Computer Use.app.

An independent macOS app that exposes one shared desktop through a local MCP server. Hermes, DeepSeek Harness, Antigravity, and Claude Code through CC Switch can connect to it. Only one agent controls the Mac at a time. The live picture-in-picture window, pointer and action status appear while the calling client is in front.

## What it includes

- A transparent, borderless picture-in-picture panel presents up to five ScreenCaptureKit windows at their individual aspect ratios. The selected stream targets 30 fps and standby streams target up to 4 fps. Encoding coalesces work to the latest frame. Use `computer_preview_stats` for measured capture rate, frame age and p95 gap. The panel marks a feed STALE after 1.5 seconds without a decoded frame.
- Drag the preview to move it. Releasing docks it to the nearest corner by default. Hold Option to place it freely, or change the snap setting in the context menu. Select a rear card to switch windows and refresh the active target before acting.
- `computer_browser` opens up to five hidden WebKit tabs with a visible preview. Use `open` with a title and HTTP(S) URL, then `state` with the session ID. Mutations require the latest generation and tab ID. Use a fresh document ref for each click, hover, fill, single-select choice (`choose`), checkbox or radio change (`check`, `uncheck` for checkboxes). Open shadow roots, plain-text contenteditable fields and scrolling within a container are supported. Check the returned DOM state before proceeding. Switching tabs takes the destination ID. Closing the session clears its ephemeral store. Existing browser profiles and native desktop input are separate.
- MCP Apps clients may render the `computer_session_open` resource at `ui://computer-use/session-v1.html`. It offers a manual snapshot, opt-in live preview with idle suspension when hidden, a pointer overlay and session close. Only already prepared background window thumbnails can be selected. An agent must observe the new target before sending input, since a widget snapshot does not acknowledge the switch. The host decides whether to display the resource inline.
- A virtual pointer follows the selected window, shows drag and click feedback, and fades from the desktop when idle. The optional desktop overlay passes clicks through and hides at obstructed points. Check effects with a fresh observation or a receipt with verified evidence.
- Left/right/middle clicks, single/double/triple click, modifier clicks, pointer movement, text input, repeated or held keys, directional scrolling, drag, held mouse buttons, and sequential batch actions.
- `computer_zoom` provides a high-resolution one-shot crop from the streamed screenshot coordinates; `computer_cursor_position` reports the pointer in the current frame's pixel space.
- One exclusive desktop session lease, per-agent observe/control scope, revocable tokens, and an emergency Stop control.
- The default window route addresses the target process by accessibility element or window and process ID. Background sessions refuse requests to escalate to foreground, including within batches. Whole-display control requires explicit foreground mode and uses real input.
- Target selection uses window identifiers, including for multiple overlapping windows with the same title. An unresolved accessibility window fails closed. Each change invalidates the previous target’s frame IDs and element references.
- Background editing supports `set_value`, `select_text`, `type_text` and plain-text `paste` on supported accessibility fields. Check readback via `text_delivery_verified` and `effect`. A failed text check stops the remaining steps in a batch. Protected fields are excluded.
- Local MCP Streamable HTTP listener bound only to `127.0.0.1`; the port is saved in app preferences.
- Setup snippets for Hermes, DSH, Antigravity, and Claude Code via CC Switch. The app does not edit those clients' configuration files.
- Bounded, in-memory p50/p95 diagnostics for local input dispatch, frame age at action time, MCP tool calls, capture start, screenshot reads, and action-event-to-next-frame-capture timing. The PIP also reports decoded frame updates delivered to its presentation model. Neither PIP metric measures actual WindowServer presentation. It does not record frames, typed text, or bearer tokens.

Drag the front image to move the panel. Click the front image to bring that exact window forward. A private tab opens in its existing WebKit view and closes with the session. A display preview has no individual window, so clicking it still toggles the size. Click an exposed rear image to switch the active target. Hover for the overview grid, pointer, size, collapse, hide and stop controls. The right-click menu offers additional options. The floating panel and desktop pointer follow the initiating app. Switching away hides both. The context menu can pin the panel for the current session only. The panel is a macOS window and is separate from a client chat interface.

## One-call background tasks

The paired client can start with `computer_run`. Choose an exact numeric `window_id` or a unique visible `app` with optional `window_title`. Use a fresh `request_id` for each task.

```json
{"request_id":"example-1","app":"Demo","steps":[{"expect":"Ready"},{"click":"Start"},{"expect":"Running"}]}
```

One call can carry 1–16 steps. Use `{"read":true}` for a compact label list, `{"fill":"Name","text":"Example"}` to replace a field, and `{"window_id":42}` to switch to another authorized window. Control labels are exact after whitespace normalization. Assertions also accept a separate numeric column in a static label. Each action resolves a fresh accessibility reference. Stale sessions, incomplete control searches, ambiguous labels and failed checks stop the plan. The result reports observed labels and sent inputs separately. A completed action cannot be undone by a later failed check. Never repeat input on an uncertain result.

The session closes on success or failure unless `keep_open:true` was requested and the run succeeded. A subsequent plan on the same connection can continue the retained session on its exact unchanged window. Entering the interactive API ends automatic continuation. Close retained sessions with `computer_session_close`. Identical request IDs replay receipts only within that live MCP connection while cached. Reconnecting or restarting the server loses that protection. On a disconnect, inspect the actual target before deciding how to continue.

## Requirements

- macOS 13 or newer
- Xcode Command Line Tools with Swift 6

## Build and launch

```sh
Scripts/package-app.sh
open -g "dist/Computer Use.app" --args --background
```

Omit `-g` and `--args --background` for interactive setup. The default MCP endpoint is `http://127.0.0.1:8765/mcp`. If you change the port in **Connections**, update the URL in each connected client.

## First use

1. In **Permissions**, request Screen Recording and Accessibility access. macOS may require you to quit and reopen the app after enabling Screen Recording.
2. In **Connections**, choose an agent and access scope, create a pairing token, select its setup profile, and copy the generated entry into that agent's MCP settings. **Hide setup** removes the one-time plaintext token from the app's in-memory setup view while keeping the pairing active.
3. For a known window and known labels, use the single-call plan below. For interactive control, ask the connected agent to call `computer_list_windows`, then `computer_session_open` with a task title and window ID. To preview other windows, pass up to four additional numeric IDs to `computer_window_previews` in `window_ids`.
4. Watch the session in the floating panel. Hover and choose **Stop** or use the main window for immediate release.

`computer_session_open` waits for the first screen frame (up to 1.5 seconds), so an immediate screenshot is ready when opening succeeds. If no frame arrives, the app closes the session and releases the desktop lease.

Observe-only pairings can see screenshots but cannot send input. A control pairing lets its agent request the one desktop lease; another agent receives a clear busy response until the current session closes or the user stops it.

## MCP tools

`computer_list_windows` can be called before opening a session, and `app` narrows the response to one application. Each row carries `z_index` (0 = frontmost), `is_covered`, and `covered_by` (same-app, same-title windows in front of it), so two identically titled windows can be told apart without guessing. All other observation/action tools require the app `session_id` returned by `computer_session_open`.

- `computer_session_open`, `computer_session_close`, `computer_session_target`, `computer_window_previews`
- `computer_list_windows`, `computer_screenshot`, `computer_observe`, `computer_zoom`, `computer_cursor_position`, `computer_accessibility_tree`
- `computer_action`, `computer_batch`, `computer_preview_stats`

Coordinate actions use screenshot pixels and require the `frame_id` from the image the agent planned against. The server rejects out-of-bounds or stale coordinates.
Use `delivery_mode=background` for window input. Explicitly opening a foreground session permits real input. An individual action in that session can request background delivery. An existing background session cannot be promoted by an action.
`computer_window_previews` prepares other window streams without changing the input target. Omit `window_ids` to list warm windows or set `include_images=false` for metadata only. `computer_session_target` switches the active stream while keeping the lease. Held input is released and `target_generation` increases. Observe the new target before sending input, including after a manual panel switch. Invalid window IDs leave the previous selection in place.
`computer_action` accepts `request_id` (same id + same arguments replays the cached receipt and marks `deduplicated`; different arguments are rejected with `request_id_reused`; an id evicted after 200 newer receipts returns `receipt_expired` without dispatching) and `expect` (`field_value`, `selected`, `sheet_visible`) to verify a postcondition after dispatch. A verified postcondition yields `effect=verified` with `evidence`; a timeout yields `mismatch`; an expired reference yields `unknown`. The server never repeats a dispatched action while checking.
Use `computer_observe` to obtain screenshot pixels and AX elements together. Prefer `element_ref` clicks. Use `secondary_action` with an exact `action_name` from `secondary_actions`. A `select_text` request can disambiguate text using `prefix` and `suffix`, with `selection_type` set to `text`, `cursor_before` or `cursor_after`. A batch can request a final screenshot after a 50 ms render delay. Check the returned target and frame freshness before reuse.
`computer_zoom` accepts `region: [x0, y0, x1, y1]` in the full source screenshot's pixel space. It returns a new image with the original `frame_id` and crop rectangle; future click/drag coordinates still refer to the full source image. macOS 14 and newer use a fresh single-frame ScreenCaptureKit image at target pixel scale; macOS 13 crops the current stream frame. A capped full-frame capture reports `high_resolution_capped` in its metadata.

For `computer_action`, clicks accept `button` (`left`, `right`, `middle`), `click_count` (1–3), and modifier names; omit coordinates to click at the current pointer. `press_key` accepts `repeat` (1–100); `hold_key` accepts `hold_duration_ms` up to 300 seconds. `scroll` accepts `scroll_direction` and `scroll_amount` in lines or the older pixel-based `delta_x`/`delta_y` fields, plus optional modifiers and coordinates. `mouse_down`, `move`, and `mouse_up` form a drag sequence across `computer_action` calls; the PIP shows the held button and the drag path. `computer_batch` releases any mouse button still held at the end and reports those buttons in `auto_released_mouse_buttons`. Waits may last up to 300 seconds. Stop, session close, disconnect, and session loss release held input.

An MCP transport session that has been idle for 90 seconds can be taken over by the next `computer_session_open`; a transport that stays open without traffic is dropped after 30 minutes. The PIP Stop control remains available for immediate release.

## Verification

For reproducible AppKit and WebKit tests, including a recording of the installed panel, see [Window Bench](../Acceptance/WindowBench/README.md). The older Safari battery uses a separate Safari fixture and reads a local pairing from `~/.hermes/config.yaml`.

```sh
bash Scripts/verify-all.sh          # ~4 minutes, 8 checks
bash Scripts/verify-all.sh --long   # adds the 95 s lease-takeover case
```

It writes per-check logs and `Acceptance/verify/summary.json`, and exits non-zero if anything fails. The checks cover: fixture task success (typing, clicking, scrolling), hit precision by element and by coordinate, nine recovery cases (lease refusal, handover, overlapping action, close races action, stale frame, target closed mid-session, two identical windows, preview dodging the action point, abandoned lease), long-text self-verification, display-scoped sessions, the tool surface (scroll, cursor, zoom, drag), preview frame rate, and session churn.

Keep results from different machines, app versions and input routes separate. Capture statistics, dispatched actions, measured effects and displayed frames use different clocks.

## Known limitations

- Background controls depend on accessible elements and the target app’s event handling. Inactive AppKit pixel clicks can carry Command. Supported WebKit views use temporary process-local focus. Check link behavior, custom controls, canvas and keyboard shortcuts in the actual app.
- Dragging a target window by its system title bar may require explicit foreground mode. Dragging the preview itself works directly on the floating panel.
- Some window-specific routes use dynamically resolved macOS interfaces. macOS changes, protected content, unavailable windows or uncooperative applications can prevent background control. There is no automatic global-input fallback.
- Isolated WebKit tabs support document actions in their own session. They do not inherit a user’s browser profile. The MCP Apps widget requires a compatible host.
- The controlled fixtures cover overlapping windows, coordinates, clicks, editing and preview transitions. They cannot establish identical behavior across all applications or operating systems.

## Client setup references

- [Hermes](../Integrations/hermes.md)
- [DeepSeek Harness](../Integrations/dsh.md)
- [Antigravity](../Integrations/antigravity.md)
- [Claude Code through CC Switch](../Integrations/claude-code-cc-switch.md)

## Privacy and boundaries

- Bearer tokens are generated per pairing. The app stores only their SHA-256 digests in `~/Library/Application Support/Computer Use/clients.json`; the directory is mode `700` and the file is mode `600`. The plaintext is shown during setup so it can be copied, then removed from the app's in-memory setup state with **Hide setup**. Hiding the setup does not clear a token already copied to the system clipboard.
- The HTTP listener is loopback-only and validates bearer authentication, request host, and local origins.
- The app retains a bounded set of frames in memory for current and recently selected targets. The separate acceptance recorder saves only the test panel when explicitly run.
- Screenshot tool results are sent to the connected Agent, which may send them to its configured model provider.
- This app provides the local computer-control path. End-to-end reasoning speed and accuracy still depend on the connected Agent, model, and task; compare those separately from the local timings in **Diagnostics**.

## Development

```sh
swift build
swift test
Scripts/package-app.sh
```

The package uses Apple frameworks only; there are no third-party runtime dependencies.
