#!/usr/bin/env python3
"""Precision: does every click land exactly once?

Two targeting paths are compared on the fixture's counter button:

  element_ref  an accessibility reference (no coordinates at all)
  coordinate   a screenshot pixel computed from the element's bounds

For each path the counter is read before and after twenty clicks. Exactly +20 is
the only acceptable outcome: fewer means dropped clicks, more means a click was
delivered twice. Per-click latency is reported alongside.

    export COMPUTER_USE_MCP_TOKEN=...
    python3 Scripts/precision-test.py --clicks 20 --write Acceptance/fixture/precision.json
"""
import argparse
import json
import os
import statistics
import sys
import time

import importlib.util

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("fixture_suite", os.path.join(HERE, "fixture-suite.py"))
suite = importlib.util.module_from_spec(spec)
spec.loader.exec_module(suite)


def counter(session):
    _, by_role = suite.observe(session)
    return suite.counter_value(by_role)


def click_by_reference(session, node, times):
    latencies, errors = [], []
    for _ in range(times):
        started = time.perf_counter()
        data = suite.payload(suite.call("computer_action", {"session_id": session, "action_type": "click",
                                                            "element_ref": node["element_ref"]}))
        latencies.append((time.perf_counter() - started) * 1000)
        if "_error" in data:
            errors.append(data["_error"])
    return latencies, errors


def click_by_coordinate(session, data, node, times):
    x, y = suite.point_for(node, data)
    latencies, errors = [], []
    for _ in range(times):
        started = time.perf_counter()
        result = suite.payload(suite.call("computer_action", {
            "session_id": session, "action_type": "click",
            "frame_id": data["screenshot"]["frame_id"], "x": x, "y": y}))
        latencies.append((time.perf_counter() - started) * 1000)
        if "_error" in result:
            errors.append(result["_error"])
    return latencies, errors


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--clicks", type=int, default=20)
    parser.add_argument("--write")
    options = parser.parse_args()
    if not suite.TOKEN:
        print("COMPUTER_USE_MCP_TOKEN is not set", file=sys.stderr)
        return 2
    suite.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                             "clientInfo": {"name": "precision-test", "version": "1"}})
    window = suite.fixture_window()
    if window is None:
        print("CUA Fixture window not found", file=sys.stderr)
        return 1

    session = suite.payload(suite.call("computer_session_open", {
        "title": "precision", "target_type": "window", "target_id": str(window["id"])}))["session_id"]
    results = []
    try:
        # Read the counter from the same tree that produced the element reference:
        # a second observe would replace the reference map and make it stale.
        data, by_role = suite.observe(session)
        button = next(node for node in by_role.get("AXButton", []) if node["label"] == "点击计数")
        before = suite.counter_value(by_role)
        latencies, errors = click_by_reference(session, button, options.clicks)
        time.sleep(0.4)
        after = counter(session)
        results.append({"path": "element_ref", "before": before, "after": after,
                        "expected_delta": options.clicks, "delta": (after or 0) - (before or 0),
                        "errors": errors[:3], "error_count": len(errors),
                        "median_ms": round(statistics.median(latencies), 1),
                        "max_ms": round(max(latencies), 1)})
        print(f"{'PASS' if (after or 0) - (before or 0) == options.clicks else 'FAIL'}  element_ref "
              f"{before}->{after} (expected +{options.clicks})  median {statistics.median(latencies):.0f} ms")

        data, by_role = suite.observe(session)
        button = next(node for node in by_role.get("AXButton", []) if node["label"] == "点击计数")
        before = suite.counter_value(by_role)
        latencies, errors = click_by_coordinate(session, data, button, options.clicks)
        time.sleep(0.4)
        after = counter(session)
        results.append({"path": "coordinate", "before": before, "after": after,
                        "expected_delta": options.clicks, "delta": (after or 0) - (before or 0),
                        "errors": errors[:3], "error_count": len(errors),
                        "median_ms": round(statistics.median(latencies), 1),
                        "max_ms": round(max(latencies), 1)})
        print(f"{'PASS' if (after or 0) - (before or 0) == options.clicks else 'FAIL'}  coordinate  "
              f"{before}->{after} (expected +{options.clicks})  median {statistics.median(latencies):.0f} ms")
    finally:
        suite.payload(suite.call("computer_session_close", {"session_id": session}))

    ok = all(item["delta"] == item["expected_delta"] for item in results)
    summary = {"generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"), "clicks": options.clicks,
               "results": results, "exact": ok}
    if options.write:
        os.makedirs(os.path.dirname(options.write) or ".", exist_ok=True)
        with open(options.write, "w") as handle:
            json.dump(summary, handle, ensure_ascii=False, indent=2)
        print("wrote", options.write)
    print("PRECISION:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
