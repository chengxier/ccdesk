#!/usr/bin/env python3
"""Long-run drift: does action latency or preview cadence degrade over minutes?

A computer-use session is often minutes long. This drives a steady stream of
actions against the fixture and samples, every few seconds, the click latency,
the preview frame rate the app reports, and the process footprint. Degradation
shows up as a rising latency or a falling frame rate between the first and last
quarters of the run.

    export COMPUTER_USE_MCP_TOKEN=...
    python3 Scripts/drift-test.py --seconds 180 --write Acceptance/fixture/drift.json
"""
import argparse
import json
import os
import statistics
import subprocess
import sys
import time

import importlib.util

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("fixture_suite", os.path.join(HERE, "fixture-suite.py"))
suite = importlib.util.module_from_spec(spec)
spec.loader.exec_module(suite)


def app_rss():
    out = subprocess.run(["pgrep", "-f", "Computer Use.app/Contents/MacOS/AgentCUAApp"],
                         capture_output=True, text=True)
    if not out.stdout.strip():
        return None
    usage = subprocess.run(["ps", "-o", "rss=", "-p", out.stdout.split()[0]], capture_output=True, text=True)
    try:
        return round(int(usage.stdout.strip()) / 1024, 1)
    except ValueError:
        return None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--seconds", type=int, default=180)
    parser.add_argument("--write")
    options = parser.parse_args()
    if not suite.TOKEN:
        print("COMPUTER_USE_MCP_TOKEN is not set", file=sys.stderr)
        return 2
    suite.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                             "clientInfo": {"name": "drift-test", "version": "1"}})
    window = suite.fixture_window()
    if window is None:
        print("CUA Fixture window not found", file=sys.stderr)
        return 1

    session = suite.payload(suite.call("computer_session_open", {
        "title": "drift", "target_type": "window", "target_id": str(window["id"])}))["session_id"]
    clicks, samples = [], []
    deadline = time.time() + options.seconds
    last_preview = 0.0
    try:
        data, by_role = suite.observe(session)
        button = next(node for node in by_role.get("AXButton", []) if node["label"] == "点击计数")
        x, y = suite.point_for(button, data)
        frame = data["screenshot"]["frame_id"]
        while time.time() < deadline:
            started = time.perf_counter()
            result = suite.payload(suite.call("computer_action", {
                "session_id": session, "action_type": "click",
                "frame_id": frame, "x": x, "y": y}))
            elapsed = (time.perf_counter() - started) * 1000
            if "_error" in result:
                # A stale frame after a couple of minutes is expected: re-observe.
                data, _ = suite.observe(session)
                frame = data["screenshot"]["frame_id"]
                continue
            clicks.append({"at": time.time(), "ms": elapsed})
            if time.time() - last_preview > 10:
                last_preview = time.time()
                stats = suite.payload(suite.call("computer_preview_stats", {"session_id": session}))
                samples.append({"at": time.time(), "fps": stats.get("fps_2s"),
                                "gap_p95": stats.get("gap_ms_p95"),
                                "frame_age": stats.get("last_frame_age_ms"),
                                "rss": app_rss()})
            time.sleep(0.6)
    finally:
        suite.payload(suite.call("computer_session_close", {"session_id": session}))

    if len(clicks) < 10 or len(samples) < 3:
        print(f"not enough samples: clicks={len(clicks)} preview={len(samples)}")
        return 1
    quarter = max(1, len(clicks) // 4)
    first = [item["ms"] for item in clicks[:quarter]]
    last = [item["ms"] for item in clicks[-quarter:]]
    first_median, last_median = statistics.median(first), statistics.median(last)
    drift = (last_median - first_median) / first_median * 100 if first_median else 0
    fps_values = [item["fps"] for item in samples if isinstance(item["fps"], (int, float))]
    fps_first = statistics.median(fps_values[:max(1, len(fps_values) // 4)])
    fps_last = statistics.median(fps_values[-max(1, len(fps_values) // 4):])
    rss_first = next((item["rss"] for item in samples if item["rss"]), None)
    rss_last = samples[-1]["rss"]
    summary = {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"), "seconds": options.seconds,
        "clicks": len(clicks), "preview_samples": len(samples),
        "click_ms_first_quarter": round(first_median, 1), "click_ms_last_quarter": round(last_median, 1),
        "click_drift_percent": round(drift, 1),
        "click_ms_all_median": round(statistics.median([item["ms"] for item in clicks]), 1),
        "click_ms_max": round(max(item["ms"] for item in clicks), 1),
        "fps_first_quarter": round(fps_first, 1), "fps_last_quarter": round(fps_last, 1),
        "rss_mb_first": rss_first, "rss_mb_last": rss_last,
    }
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    if options.write:
        os.makedirs(os.path.dirname(options.write) or ".", exist_ok=True)
        with open(options.write, "w") as handle:
            json.dump(summary, handle, ensure_ascii=False, indent=2)
        print("wrote", options.write)
    healthy = drift < 30 and fps_last >= 20 and (rss_last or 0) - (rss_first or 0) < 30
    print("DRIFT:", "PASS" if healthy else "FAIL")
    return 0 if healthy else 1


if __name__ == "__main__":
    raise SystemExit(main())
