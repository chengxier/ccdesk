# Five overlapping windows

[Download per-run measurements](0.6.0.json) · [Window Bench](../../Acceptance/WindowBench/README.md) · [Home](../../README.md)

The question was how long a user waits before the intended window changes. The independent counter matters because a successful input dispatch alone cannot prove which window received it.

## Protocol

1. On macOS 27.4, run the local Window Bench fixture with five overlapping windows. Reset the five counters to zero. Record each window ID independently.
2. Hold the model (DeepSeek V4.1 Flash, low), prompt and fixture constant within each client. Ask the client to check A at zero, press Count +1 once in A and verify A at one. Sample all counters every 20 ms.
3. Measure from CLI launch to the first change. Check the final vector against `[1,0,0,0,0]`. End time includes a 200 ms observation margin. Computer tool counts exclude client skill loading and discovery.
4. Compare one 0.5.0 baseline against the median of three 0.6.0 build 17 trials. Reduction equals 100 × (baseline − median) / baseline. The JSON contains selected measurement fields, with fixture samples expressed as elapsed seconds and five counters.

| Client | First change in seconds, A / B / C runs | Median time to finish, old → new | Median computer calls, old → new |
| --- | --- | --- | --- |
| Hermes | 9.598 / 10.144 / 5.19 | 23.051 → 12.446 | 4 → 1 |
| Claude Code | 15.258 / 14.787 / 11.752 | 33.397 → 19.344 | 6 → 1 |

All six new trials changed A alone. Five used one computer call. The short series includes client startup, network and model variability. It cannot establish a market ranking, a universal success rate or an isolated MCP speedup.

## Antigravity

A separate desktop run checked A, switched to B, checked B, pressed once, verified B, returned to A and verified A was unchanged. One call completed seven steps and closed the session. The independent counters changed to `[0,1,0,0,0]` after 12.762 seconds. The desktop workflow and model differ, so this result is excluded from the timing comparison.
