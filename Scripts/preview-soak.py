#!/usr/bin/env python3
"""Soak the live preview: frame cadence, stalls, and process footprint.

The floating preview only looks "live" if frames keep arriving at a steady rate
and the app does not grow without bound. This measures both from the MCP side:

  * distinct frame timestamps over a window  -> effective fps
  * gaps between those timestamps            -> stalls the user would see
  * resident memory of Computer Use.app      -> leak signal over the soak

    export COMPUTER_USE_MCP_TOKEN=...
    python3 Scripts/preview-soak.py --seconds 60 --write Acceptance/soak.json
"""
import argparse
import json
import os
import statistics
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
    if isinstance(result.get("structuredContent"), dict):
        return result["structuredContent"]
    try:
        return json.loads(result["content"][0]["text"])
    except Exception:
        return {"_error": ((result.get("content") or [{}])[0].get("text") or "")[:200]}


def app_memory_megabytes():
    out = subprocess.run(["ps", "-o", "rss=", "-p", str(app_pid())], capture_output=True, text=True)
    try:
        return round(int(out.stdout.strip()) / 1024, 1)
    except ValueError:
        return None


def app_pid():
    out = subprocess.run(["pgrep", "-f", "Computer Use.app/Contents/MacOS/AgentCUAApp"],
                         capture_output=True, text=True)
    return int(out.stdout.split()[0]) if out.stdout.strip() else 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", default="QQ")
    parser.add_argument("--seconds", type=int, default=60)
    parser.add_argument("--write")
    options = parser.parse_args()
    if not TOKEN:
        print("COMPUTER_USE_MCP_TOKEN is not set", file=sys.stderr)
        return 2

    rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                       "clientInfo": {"name": "preview-soak", "version": "1"}})
    windows = payload(call("computer_list_windows", {})).get("windows", [])
    window = next((w for w in windows if (w.get("app") or "") == options.app
                   and (w.get("title") or "") == options.app), None)
    if window is None:
        print(f"no window titled {options.app!r}", file=sys.stderr)
        return 1
    session = payload(call("computer_session_open", {"title": "preview soak", "target_type": "window",
                                                     "target_id": str(window["id"])}))["session_id"]

    baseline_memory = app_memory_megabytes()
    samples = []
    deadline = time.time() + options.seconds
    polls = 0
    try:
        while time.time() < deadline:
            # Ask the app what the preview stream is delivering. Polling screenshots
            # instead measures this script's request rate, not the stream.
            stats = payload(call("computer_preview_stats", {"session_id": session}))
            polls += 1
            samples.append(stats)
            time.sleep(0.5)
    finally:
        memory_after = app_memory_megabytes()
        call("computer_session_close", {"session_id": session})

    fps_values = [item["fps_2s"] for item in samples if isinstance(item.get("fps_2s"), (int, float))]
    gaps = [item["gap_ms_p95"] for item in samples if isinstance(item.get("gap_ms_p95"), (int, float))]
    ages = [item["last_frame_age_ms"] for item in samples if isinstance(item.get("last_frame_age_ms"), (int, float))]
    frames_total = samples[-1].get("frames_total") if samples else None
    report = {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
        "seconds": options.seconds, "samples": polls, "frames_total": frames_total,
        "fps_median": round(statistics.median(fps_values), 1) if fps_values else None,
        "fps_min": round(min(fps_values), 1) if fps_values else None,
        "gap_ms_p95_worst": round(max(gaps), 1) if gaps else None,
        "last_frame_age_ms_max": round(max(ages), 1) if ages else None,
        "stalls_over_200ms": sum(1 for gap in gaps if gap > 200),
        "memory_mb_before": baseline_memory, "memory_mb_after": memory_after,
    }
    print(json.dumps(report, ensure_ascii=False, indent=2))
    if options.write:
        os.makedirs(os.path.dirname(options.write) or ".", exist_ok=True)
        with open(options.write, "w") as handle:
            json.dump(report, handle, ensure_ascii=False, indent=2)
        print("wrote", options.write)
    healthy = (report["fps_median"] or 0) >= 20 and report["stalls_over_200ms"] <= 2
    print("SOAK:", "PASS" if healthy else "FAIL")
    return 0 if healthy else 1


if __name__ == "__main__":
    raise SystemExit(main())
