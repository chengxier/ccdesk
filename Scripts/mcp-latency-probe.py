#!/usr/bin/env python3
"""Measure Computer Use.app's MCP surface end to end.

Reports per-call wall time for the tools an agent loop actually uses, so claims
about "how fast an action is" can be reproduced instead of estimated.

    export COMPUTER_USE_MCP_TOKEN=...   # or keep the bearer token in a file
    python3 Scripts/mcp-latency-probe.py --write /tmp/cua-latency.json

The token is the agent bearer token the app issued when the client was paired
(`Bearer ...` in the client's MCP configuration). Nothing else is read from the
system.
"""
import argparse
import json
import os
import statistics
import sys
import time
import urllib.request

URL = os.environ.get("COMPUTER_USE_MCP_URL", "http://127.0.0.1:8765/mcp")
TOKEN = os.environ.get("COMPUTER_USE_MCP_TOKEN", "")
HEADERS = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
if TOKEN:
    HEADERS["Authorization"] = "Bearer " + TOKEN

STATE = {"session": None, "id": 0}


def rpc(method, params=None, timeout=90):
    STATE["id"] += 1
    body = {"jsonrpc": "2.0", "id": STATE["id"], "method": method}
    if params is not None:
        body["params"] = params
    headers = dict(HEADERS)
    if STATE["session"]:
        headers["Mcp-Session-Id"] = STATE["session"]
    request = urllib.request.Request(URL, data=json.dumps(body).encode(), headers=headers, method="POST")
    started = time.perf_counter()
    with urllib.request.urlopen(request, timeout=timeout) as response:
        session = response.headers.get("Mcp-Session-Id")
        if session:
            STATE["session"] = session
        raw = response.read().decode("utf-8", "replace")
    elapsed = (time.perf_counter() - started) * 1000
    for line in raw.splitlines():
        text = line[5:].strip() if line.startswith("data:") else line.strip()
        if not text.startswith("{"):
            continue
        try:
            candidate = json.loads(text)
        except ValueError:
            continue
        if isinstance(candidate, dict) and candidate.get("id") == STATE["id"]:
            return elapsed, candidate
    return elapsed, {"_raw": raw[:400]}


def call(name, arguments, timeout=90):
    return rpc("tools/call", {"name": name, "arguments": arguments}, timeout=timeout)


def payload(response):
    result = (response or {}).get("result") or {}
    if isinstance(result.get("structuredContent"), dict):
        return result["structuredContent"]
    try:
        return json.loads(result["content"][0]["text"])
    except Exception:
        return {"_raw": (result.get("content") or [{}])[0].get("text", "")[:300]}


def summarize(label, samples, note=""):
    if not samples:
        print(f"{label:32s} no samples {note}")
        return {"label": label, "note": note, "n": 0}
    print(f"{label:32s} median {statistics.median(samples):7.1f} ms   "
          f"min {min(samples):7.1f}   max {max(samples):7.1f}   n={len(samples)} {note}")
    return {"label": label, "median_ms": round(statistics.median(samples), 1),
            "min_ms": round(min(samples), 1), "max_ms": round(max(samples), 1),
            "n": len(samples), "samples_ms": [round(s, 1) for s in samples]}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", default="QQ")
    parser.add_argument("--observes", type=int, default=6)
    parser.add_argument("--clicks", type=int, default=4)
    parser.add_argument("--write")
    options = parser.parse_args()

    if not TOKEN:
        print("COMPUTER_USE_MCP_TOKEN is not set", file=sys.stderr)
        return 2

    report = {"generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"), "app": options.app, "metrics": []}
    elapsed, _ = rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                    "clientInfo": {"name": "latency-probe", "version": "1"}})
    print(f"{'initialize (once)':32s} {elapsed:7.1f} ms")
    report["initialize_ms"] = round(elapsed, 1)

    samples = [call("computer_list_windows", {})[0] for _ in range(3)]
    report["metrics"].append(summarize("computer_list_windows", samples))

    _, response = call("computer_list_windows", {})
    windows = payload(response).get("windows", [])
    target = next((w for w in windows if options.app in (w.get("app") or "")
                   and (w.get("title") or "") == options.app), None)
    if target is None:
        print(f"no window whose title is exactly {options.app!r}", file=sys.stderr)
        return 1
    print(f"target: id={target['id']} bounds={target['bounds']}")

    elapsed, response = call("computer_session_open", {"title": "latency-probe",
                                                       "target_type": "window",
                                                       "target_id": str(target["id"])})
    session = payload(response).get("session_id")
    if not session:
        print("session_open failed:", payload(response), file=sys.stderr)
        return 1
    print(f"{'computer_session_open':32s} {elapsed:7.1f} ms")
    report["session_open_ms"] = round(elapsed, 1)

    observes, frame, shot = [], None, {}
    for index in range(options.observes):
        elapsed, response = call("computer_observe", {"session_id": session, "max_elements": 40})
        observes.append(elapsed)
        if index == 0:
            shot = payload(response).get("screenshot", {})
            frame = shot.get("frame_id")
            print(f"  frame {shot.get('pixel_width')}x{shot.get('pixel_height')} "
                  f"logical={shot.get('logical_bounds')}")
    report["metrics"].append(summarize("computer_observe", observes))

    if frame:
        bounds = shot["logical_bounds"]
        scale = shot["content_rect_pixels"]["width"] / bounds["width"]
        x = (bounds["x"] + bounds["width"] * 0.5 - bounds["x"]) * scale
        y = (bounds["y"] + bounds["height"] * 0.5 - bounds["y"]) * scale
        clicks = []
        for _ in range(options.clicks):
            elapsed, response = call("computer_action", {
                "session_id": session, "action_type": "click", "frame_id": frame,
                "x": round(x, 1), "y": round(y, 1), "button": "left", "click_count": 1})
            clicks.append(elapsed)
            error = payload(response).get("_raw")
            if error:
                print("  click error:", error)
                break
        report["metrics"].append(summarize("computer_action click", clicks))

    elapsed, _ = call("computer_session_close", {"session_id": session})
    print(f"{'computer_session_close':32s} {elapsed:7.1f} ms")
    report["session_close_ms"] = round(elapsed, 1)

    if options.write:
        with open(options.write, "w") as handle:
            json.dump(report, handle, ensure_ascii=False, indent=2)
        print("wrote", options.write)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
