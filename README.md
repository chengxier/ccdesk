# VelaDesk

**Give your agent a window. Keep your desktop.**

[简体中文](README.zh-CN.md) · [Setup & tools](docs/guide.md) · [Benchmarks](docs/benchmarks/README.md) · [Changelog](CHANGELOG.md)

You are writing a paragraph. An agent is checking a form in another window. You keep typing, the pointer stays where you left it, and the agent checks that the form changed. That small moment is the reason we built VelaDesk.

VelaDesk is a local macOS app that connects MCP clients to individual windows. Our goal is to outperform the vast majority of computer-use projects on three things you can feel at your desk — how little they interrupt you, how quickly they act, and how reliably they hit the intended target.

![A live window stack, virtual pointer and manual handoff in Window Bench](docs/media/veladesk.gif)

*Recorded with the macOS Window Bench fixture. [Full-speed video](docs/media/demo.mp4) · [Reproduce the demo](Acceptance/WindowBench/README.md)*

## What changes at your desk

- **Stay in flow.** Supported background actions target a window without moving the physical pointer. The preview follows the active client by default and hides when you switch away.
- **See what happened.** Watch up to five windows with a virtual cursor. Click a rear card to switch previews. Click the front card to take over the target window.
- **Spend fewer turns waiting.** Send up to 16 checks and actions together. The app resolves fresh accessibility elements and stops on ambiguous matches or failed checks.

## Five windows, one button

Five overlapping windows had identical titles. Each contained the same button. Across six measured runs with Hermes and Claude Code, **only window A changed, exactly once, in 6/6 runs**. Five finished with one computer tool call.

| Client | Time to first change · 0.5.0 | 0.6.0 | Reduction |
| --- | ---: | ---: | ---: |
| Hermes | 17.059 s | 9.598 s | 43.7% |
| Claude Code | 23.979 s | 14.787 s | 38.3% |

One baseline per client versus the median of three new runs, including model and client startup. The comparison covers two VelaDesk versions on one Mac. [Method, raw timings and Antigravity run](docs/benchmarks/README.md)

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

## One call, one verified change

For a demo app exposing these exact accessibility labels, send this example to `computer_run`. Supply a fresh request ID for each task. Use a numeric `window_id` in place of `app` when several windows match.

```json
{
  "request_id": "demo-01",
  "app": "Demo",
  "steps": [
    { "expect": "Ready" },
    { "click": "Start" },
    { "expect": "Running" }
  ]
}
```

The server listens on loopback. A paired client may forward screenshots or text to its model provider. Some apps require foreground interaction. Isolated WebKit tabs have their own session. [Permissions and limits](docs/guide.md#known-limitations) · [Security](SECURITY.md)

## Inside the project

| Path | Purpose |
| --- | --- |
| [Sources](Sources) | macOS app, window targeting, MCP server and benchmark executable |
| [Integrations](Integrations) | Client configuration, skills and lifecycle hooks |
| [Tests](Tests) | Unit and regression suites |
| [Acceptance](Acceptance/WindowBench) | Reproducible native windows and web fixtures |
| [Scripts](Scripts) | Packaging, probes and recordings |

[Contributing](CONTRIBUTING.md) · [Operator guide](docs/guide.md)
