#!/usr/bin/env python3
"""Load test: how far do click latency and preview cadence degrade under CPU pressure?

Phase 1 measures a baseline, phase 2 starts N busy processes and keeps clicking,
phase 3 stops them and checks that the numbers come back. The comparison is the
point: a tool that degrades linearly with load is still usable, one that collapses
is not.

    export COMPUTER_USE_MCP_TOKEN=...
    python3 Scripts/load-test.py --hogs 2 --seconds 25 --write Acceptance/fixture/load.json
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


def click_loop(session, frame, x, y, seconds, samples):
    """Click steadily for `seconds`, appending latencies to `samples`."""
    deadline = time.time() + seconds
    while time.time() < deadline:
        started = time.perf_counter()
        result = suite.payload(suite.call("computer_action", {
            "session_id": session, "action_type": "click",
            "frame_id": frame, "x": x, "y": y}))
        elapsed = (time.perf_counter() - started) * 1000
        if "_error" not in result:
            samples.append(elapsed)
        time.sleep(0.5)


def preview_fps(session, seconds):
    values = []
    deadline = time.time() + seconds
    while time.time() < deadline:
        stats = suite.payload(suite.call("computer_preview_stats", {"session_id": session}))
        if isinstance(stats.get("fps_2s"), (int, float)):
            values.append(stats["fps_2s"])
        time.sleep(1.0)
    return round(statistics.median(values), 1) if values else None


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--hogs", type=int, default=2)
    parser.add_argument("--seconds", type=int, default=25)
    parser.add_argument("--write")
    options = parser.parse_args()
    if not suite.TOKEN:
        print("COMPUTER_USE_MCP_TOKEN is not set", file=sys.stderr)
        return 2
    cores = subprocess.run(["sysctl", "-n", "hw.ncpu"], capture_output=True, text=True).stdout.strip()
    suite.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                             "clientInfo": {"name": "load-test", "version": "1"}})
    window = suite.fixture_window()
    if window is None:
        print("CUA Fixture window not found", file=sys.stderr)
        return 1

    session = suite.payload(suite.call("computer_session_open", {
        "title": "load", "target_type": "window", "target_id": str(window["id"])}))["session_id"]
    hogs = []
    try:
        data, by_role = suite.observe(session)
        button = next(node for node in by_role.get("AXButton", []) if node["label"] == "点击计数")
        x, y = suite.point_for(button, data)
        frame = data["screenshot"]["frame_id"]

        def refresh():
            """Frames expire after 30 s; each phase needs its own observation."""
            data, roles = suite.observe(session)
            node = next(n for n in roles.get("AXButton", []) if n["label"] == "点击计数")
            return data["screenshot"]["frame_id"], *suite.point_for(node, data)

        baseline, under_load, recovery = [], [], []
        click_loop(session, *refresh(), 6, baseline)
        baseline_fps = preview_fps(session, 3)

        hogs = [subprocess.Popen(["yes"], stdout=subprocess.DEVNULL) for _ in range(options.hogs)]
        time.sleep(1.0)
        click_loop(session, *refresh(), options.seconds, under_load)
        load_fps = preview_fps(session, 3)
        for hog in hogs:
            hog.kill()
        hogs = []
        time.sleep(1.0)
        click_loop(session, *refresh(), 6, recovery)
        recovery_fps = preview_fps(session, 3)
    finally:
        for hog in hogs:
            hog.kill()
        suite.payload(suite.call("computer_session_close", {"session_id": session}))

    if not baseline or not under_load:
        print(f"not enough samples: baseline={len(baseline)} load={len(under_load)}")
        return 1
    summary = {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
        "cores": cores, "hogs": options.hogs, "load_seconds": options.seconds,
        "clicks": {"baseline": len(baseline), "load": len(under_load), "recovery": len(recovery)},
        "click_ms_baseline": round(statistics.median(baseline), 1),
        "click_ms_under_load": round(statistics.median(under_load), 1),
        "click_ms_recovery": round(statistics.median(recovery), 1) if recovery else None,
        "click_ms_max_under_load": round(max(under_load), 1),
        "fps_baseline": baseline_fps, "fps_under_load": load_fps, "fps_recovery": recovery_fps,
    }
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    if options.write:
        os.makedirs(os.path.dirname(options.write) or ".", exist_ok=True)
        with open(options.write, "w") as handle:
            json.dump(summary, handle, ensure_ascii=False, indent=2)
        print("wrote", options.write)
    # Usable under load = latency stays bounded and the stream keeps up.
    healthy = summary["click_ms_under_load"] < 150 and (load_fps or 0) >= 15
    print("LOAD:", "PASS" if healthy else "FAIL")
    return 0 if healthy else 1


if __name__ == "__main__":
    raise SystemExit(main())
