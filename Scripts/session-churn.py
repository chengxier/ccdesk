#!/usr/bin/env python3
"""Churn sessions: open, act, close, repeat. Look for growth and leaked leases.

A computer-use app is used in many short sessions, not one long one. Each cycle
allocates a capture stream, a frame history, an accessibility map and a preview
model — the kind of state that leaks quietly.

    export COMPUTER_USE_MCP_TOKEN=...
    python3 Scripts/session-churn.py --cycles 20
"""
import argparse
import json
import os
import subprocess
import sys
import time
import urllib.request

URL = os.environ.get("COMPUTER_USE_MCP_URL", "http://127.0.0.1:8765/mcp")
TOKEN = os.environ.get("COMPUTER_USE_MCP_TOKEN", "")
HEADERS = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
if TOKEN:
    HEADERS["Authorization"] = "Bearer " + TOKEN
STATE = {"id": 0, "transport": None}


def rpc(method, params=None, timeout=120):
    STATE["id"] += 1
    body = {"jsonrpc": "2.0", "id": STATE["id"], "method": method}
    if params is not None:
        body["params"] = params
    headers = dict(HEADERS)
    if STATE["transport"]:
        headers["Mcp-Session-Id"] = STATE["transport"]
    request = urllib.request.Request(URL, data=json.dumps(body).encode(), headers=headers, method="POST")
    with urllib.request.urlopen(request, timeout=timeout) as response:
        transport = response.headers.get("Mcp-Session-Id")
        if transport:
            STATE["transport"] = transport
        raw = response.read().decode("utf-8", "replace")
    for line in raw.splitlines():
        text = line[5:].strip() if line.startswith("data:") else line.strip()
        if not text.startswith("{"):
            continue
        try:
            candidate = json.loads(text)
        except ValueError:
            continue
        if isinstance(candidate, dict) and candidate.get("id") == STATE["id"]:
            return candidate
    return {"_raw": raw[:300]}


def call(name, arguments, timeout=120):
    return rpc("tools/call", {"name": name, "arguments": arguments}, timeout=timeout)


def payload(response):
    result = (response or {}).get("result") or {}
    if result.get("isError"):
        return {"_error": (result.get("content") or [{}])[0].get("text", "")[:200]}
    if isinstance(result.get("structuredContent"), dict):
        return result["structuredContent"]
    try:
        return json.loads(result["content"][0]["text"])
    except Exception:
        return {"_raw": ((result.get("content") or [{}])[0].get("text") or "")[:200]}


def rss_megabytes():
    out = subprocess.run(["pgrep", "-f", "Computer Use.app/Contents/MacOS/AgentCUAApp"],
                         capture_output=True, text=True)
    if not out.stdout.strip():
        return None
    pid = out.stdout.split()[0]
    usage = subprocess.run(["ps", "-o", "rss=", "-p", pid], capture_output=True, text=True)
    try:
        return round(int(usage.stdout.strip()) / 1024, 1)
    except ValueError:
        return None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", default="QQ")
    parser.add_argument("--cycles", type=int, default=20)
    parser.add_argument("--write")
    options = parser.parse_args()
    if not TOKEN:
        print("COMPUTER_USE_MCP_TOKEN is not set", file=sys.stderr)
        return 2

    rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                       "clientInfo": {"name": "session-churn", "version": "1"}})
    windows = payload(call("computer_list_windows", {})).get("windows", [])
    window = next((w for w in windows if (w.get("app") or "") == options.app
                   and (w.get("title") or "") == options.app), None)
    if window is None:
        print(f"no window titled {options.app!r}", file=sys.stderr)
        return 1

    timeline = [{"cycle": 0, "rss_mb": rss_megabytes()}]
    failures = []
    started = time.time()
    for cycle in range(1, options.cycles + 1):
        opened = payload(call("computer_session_open", {"title": f"churn {cycle}",
                                                        "target_type": "window",
                                                        "target_id": str(window["id"])}))
        session = opened.get("session_id")
        if not session:
            failures.append({"cycle": cycle, "stage": "open", "detail": opened})
            break
        try:
            observed = payload(call("computer_observe", {"session_id": session, "max_elements": 30}))
            if observed.get("_error"):
                failures.append({"cycle": cycle, "stage": "observe", "detail": observed})
            shot = observed.get("screenshot")
            if shot:
                payload(call("computer_action", {"session_id": session, "action_type": "move",
                                                 "frame_id": shot["frame_id"],
                                                 "x": round(shot["pixel_width"] * 0.5, 1),
                                                 "y": round(shot["pixel_height"] * 0.5, 1)}))
        finally:
            closed = payload(call("computer_session_close", {"session_id": session}))
            if closed.get("_error"):
                failures.append({"cycle": cycle, "stage": "close", "detail": closed})
        if cycle % 5 == 0:
            time.sleep(1.0)  # let the capture stream tear down before sampling
            timeline.append({"cycle": cycle, "rss_mb": rss_megabytes()})

    time.sleep(1.5)
    timeline.append({"cycle": options.cycles, "rss_mb": rss_megabytes()})
    samples = [item for item in timeline if item["rss_mb"]]
    first = samples[0]["rss_mb"] if samples else None
    last = samples[-1]["rss_mb"] if samples else None
    # Capture pipelines allocate their buffers on first use, so the first cycles
    # always step up. A leak shows as continued growth after that warm-up, so the
    # steady-state slope is what decides health.
    warm = samples[1]["rss_mb"] if len(samples) > 1 else first
    growth = round(last - first, 1) if first and last else None
    steady_growth = round(last - warm, 1) if warm and last else None
    report = {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
        "cycles": options.cycles, "seconds": round(time.time() - started, 1),
        "failures": failures, "rss_timeline": timeline,
        "rss_growth_mb": growth, "rss_steady_growth_mb": steady_growth,
    }
    print(json.dumps(report, ensure_ascii=False, indent=2))
    if options.write:
        os.makedirs(os.path.dirname(options.write) or ".", exist_ok=True)
        with open(options.write, "w") as handle:
            json.dump(report, handle, ensure_ascii=False, indent=2)
        print("wrote", options.write)
    healthy = not failures and (steady_growth is not None and steady_growth < 10)
    print(f"CHURN: {'PASS' if healthy else 'FAIL'}  "
          f"(total {growth} MB, of which {steady_growth} MB after warm-up)")
    return 0 if healthy else 1


if __name__ == "__main__":
    raise SystemExit(main())
