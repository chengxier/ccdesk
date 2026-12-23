[![ccdesk · You keep typing. Your agent keeps moving.](docs/media/cover-en.gif)](docs/media/demo.mp4)

**[▶ Watch 15 seconds](docs/media/demo.mp4)**　 ·　 [Run the lab](docs/lab.md)　 ·　 [Get started](#try-it-locally)　 ·　 [Tools](docs/guide.md) · [Benchmarks](docs/benchmarks/README.md)　 ·　 [简体中文](README.zh-CN.md)

# Two cursors. One Mac.

One cursor blinks at the end of your sentence. The other is halfway to the **Next** button.

You finish the paragraph while your agent fills in a form and reads back the result. Return to the conversation and the live preview shows exactly where it got to. Spot a choice you want to make yourself? Click the front card to open that window.

**ccdesk lets you and your agent share a Mac.** It connects Hermes, Claude Code and Antigravity over a local MCP server. In apps that accept background input, the agent gets a virtual pointer and your mouse stays where you left it.

## How would you know if it clicked the wrong window?

> “Check A. Click once in B. Go back and make sure A hasn’t changed.”

Two windows, same title, identical buttons. A already shows **2**. B shows **0**. One stray click turns that 2 into a 3. Watch the last step.

![Seven-step replay with A holding at 2 while B moves from 0 to 1](docs/media/trace.gif)

**One call. Seven steps. 321.1 milliseconds.** B ticks up to 1. The agent returns to A and reads 2 again. The number that stayed put matters just as much as the one that moved.

This animation reconstructs [one local tool run](docs/benchmarks/scenarios.json) at one step per second. The timing covers tool execution alone. The benchmarks below start the clock at client launch.

## When do you get the window back?

**When you switch away.** Move to your editor and the preview disappears. Return to the conversation and it comes back. Pin it for the current session if you want to keep watching.

**When you step in.** Click a rear card to change the preview. Click the front card to open that desktop window. Press **Stop** to interrupt the session.

**When the target is unclear.** Give ccdesk a title that matches five windows and it stops for an exact ID. If the first check fails, the first click never leaves the app.

## Four gestures in action

| 01　Follow the virtual pointer | 02　Move the stack |
| :--- | :--- |
| ![A increments before teal B moves forward](docs/media/switch.gif) | ![The stack moves out and back](docs/media/drag.gif) |
| Watch A go from 0 to 1. The teal card slides in front once the count changes. | Drag the entire stack. Release to dock at the nearest corner, or hold Option for free placement. |
| **03　Inspect the details** | **04　Cross from desktop to web** |
| ![Enlarge and restore from the menu](docs/media/zoom.gif) | ![AppKit to WebKit and back](docs/media/web.gif) |
| Enlarge the preview from its menu. The source window keeps its size. | The pointer crosses from a dark AppKit window to a WebKit page and returns to draw a line. Recorded on 0.5.0. |

[0.6.0 full recording](docs/media/demo.mp4) · [0.5.0 cross-app recording](docs/media/web-050.mp4) · [Full loop](docs/media/ccdesk.gif)

**[Offline screening room](docs/watch.html)**　Download the repository and open `docs/watch.html` for six chapters with bilingual notes and playback controls. No installation or desktop permissions needed. The hero composites recorded windows onto a custom background. The four clips are crops from the original recordings.

## Five windows. One intended click.

Five overlapping windows share a title. Every button reads `Count +1`. Verify that A starts at zero and increment it once. Inspect all five counters independently to catch a stray click.

| Client | Task | Independent counters A through E |
| :--- | :--- | :--- |
| Hermes | Increment A once in each of three trials | **1 · 0 · 0 · 0 · 0** in all three |
| Claude Code | Repeat the same three trials | **1 · 0 · 0 · 0 · 0** in all three |
| Antigravity | Seven steps in one call, A → B → click → A | **0 · 1 · 0 · 0 · 0** |

Five of the first six trials took a single computer tool call. Antigravity ran a separate cross-window task and is excluded from the timing comparison.

### How long until the first visible change?

![Time to first change fell 43.7% in Hermes and 38.3% in Claude Code](docs/media/timing.svg)

Timing starts at CLI launch and includes model response and tool discovery. Each client had one baseline run and three new trials on the same Mac. Median computer calls fell to one from four in Hermes and six in Claude Code. Model, network and application behavior affect the wait.

Try the same task on your Mac. Record the time to the first visible change and the final counter in each window.

[Method](docs/benchmarks/README.md) · [Per-run measurements](docs/benchmarks/0.6.0.json) · [Desktop and web checks](docs/benchmarks/scenarios.json)

### Why put several steps in one call?

A single click can take several model turns. Find the window, inspect the controls, choose a target, then check the result. When the steps are known, the agent hands the whole sequence to the Mac. ccdesk checks each condition locally and stops when the screen no longer matches the plan.

> **Maintainer assessment · December 23, 2026**
>
> On macOS, we think ccdesk rivals **ChatGPT’s Computer Use** for switching windows, working in the background and handing control back to you. On balance, we rate it ahead of most vendors’ offerings for usability, speed and targeting precision.
>
> We haven’t tested those products head to head under identical conditions. Our [published measurements](docs/benchmarks/README.md) compare two ccdesk versions only.

## Try it locally

On macOS 13 or later with a Swift 6 toolchain, run these commands from the repository root.

```sh
bash Scripts/package-app.sh
open "dist/Computer Use.app"
```

1. Grant Screen Recording and Accessibility in **Permissions**. Reopen the app if macOS requests it.
2. In **Connections**, choose a client and scope. Pair it and copy the generated settings into the client. Start with observe-only for inspection. Control scope is required to click.
3. Ask the client to list windows and identify a test window. Keep the token private. Select **Stop** in the preview or main app to release control.

[Hermes](Integrations/hermes.md) · [Claude Code](Integrations/claude-code-cc-switch.md) · [Antigravity](Integrations/antigravity.md) · [DeepSeek Harness](Integrations/dsh.md)

## Three steps in one call

Start the fixture in the [hands-on lab](docs/lab.md). Suppose you have verified that window A is 42. Pass the following arguments to `computer_run`, substituting your actual window ID and a fresh request ID.

```json
{
  "request_id": "count-a-001",
  "window_id": 42,
  "steps": [
    { "expect": "Window A 0 / 0" },
    { "click": "Count +1" },
    { "expect": "Window A 1 / 0" }
  ]
}
```

If the initial check fails, no click is sent. If the final check fails, the click may already have landed. Inspect the target before retrying. A plan can contain up to 16 steps, including reads, text replacement and authorized window switches. For exploration, `computer_observe` returns both the image and accessibility elements.

## Pick the right route

| Surface | Start with | What to watch |
| :--- | :--- | :--- |
| Buttons and forms | Exact labels in a known window | Each step resolves a fresh element. Ambiguity stops the plan. |
| Canvas and custom controls | Screenshot pixels and `frame_id` | Refresh stale frames. Zoom keeps coordinates relative to the original. |
| Isolated pages | Up to five WebKit tabs via `computer_browser` | Separate from Chrome and Edge logins. Closing the session clears temporary data. |
| Human judgment | Click the front card or press Stop | Some apps require foreground access. Stopping cannot undo input. |

**Hidden tab checks**　In two runs of 60 tool calls each, with the client in front and then in the background, we observed zero foreground changes and zero physical pointer changes. Checks included Unicode input, checkboxes, nested scrolling, open shadow roots, switching tabs and rejecting stale references.

## Trust and control

The default endpoint is `127.0.0.1:8765/mcp`. Only one agent controls the desktop at a time. Observe-only clients can still see screenshots and may forward content to a model provider. Start with synthetic data, limit scope and protect pairing tokens.

[Source](Sources) · [Tests](Tests) · [Clients](Integrations) · [Scripts](Scripts) · [Contributing](CONTRIBUTING.md) · [Changelog](CHANGELOG.md) · [Security](SECURITY.md)
