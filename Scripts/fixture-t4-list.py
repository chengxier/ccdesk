#!/usr/bin/env python3
"""T4 (AppKit list arm): drag row alpha below gamma and judge the row order.

Stable row ids are the fixture's own strings (alpha/beta/gamma), so the judge
compares an exact permutation instead of screen pixels.
"""
import argparse
import importlib.util
import json
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("probe", os.path.join(HERE, "probe-app.py"))
assert spec and spec.loader
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)


def entry(window_number):
    with open("/tmp/cua-fixture-state.json") as handle:
        state = json.load(handle)
    return next((w for w in state["windows"] if w["window_number"] == window_number), {})


def to_pixel(frame, x, y):
    b = frame["logical_bounds"]
    return ((x - b["x"]) * frame["pixel_width"] / b["width"],
            (y - b["y"]) * frame["pixel_height"] / b["height"])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--write")
    parser.add_argument("--delivery", default="foreground", choices=["background", "foreground"])
    options = parser.parse_args()
    url, token = probe.pairing_from_config("computer_use")
    m = probe.MCP(url, token)
    m.handshake()
    windows = probe.structured(m.call("computer_list_windows", {"app": "CUA Fixture"})[0])["windows"]
    covered = max(windows, key=lambda w: w.get("z_index", 0))
    before = entry(covered["id"])
    report = {"delivery": options.delivery, "covered": covered, "before_order": before.get("order")}
    session = probe.structured(m.call("computer_session_open", {
        "target_type": "window", "target_id": str(covered["id"]),
        "title": f"T4 list {options.delivery}", "delivery_mode": options.delivery})[0])["session_id"]
    try:
        observed = probe.structured(m.call("computer_observe", {"session_id": session, "max_elements": 120})[0])
        nodes = (observed.get("accessibility") or {}).get("nodes") or []
        label = next((n for n in nodes if str(n.get("label", "")).startswith("order ")), None)
        frame = observed.get("screenshot") or {}
        bounds = covered["bounds"]
        content_top = bounds["y"] + (bounds["height"] - 300)
        list_x = bounds["x"] + 330 + 55
        # Rows are drawn from the top of a 160pt list at content y=20.
        row_y = [content_top + 280 - (146 - 28 * index) for index in range(3)]
        sx, sy = to_pixel(frame, list_x, row_y[0])
        tx, ty = to_pixel(frame, list_x, row_y[2])
        args = {"session_id": session, "action_type": "drag", "frame_id": frame.get("frame_id"),
                "from_x": sx, "from_y": sy, "to_x": tx, "to_y": ty, "request_id": "t4-list",
                "expect": {"element_ref": label.get("element_ref"), "field_value": "order beta,gamma,alpha"}}
        response, _ = m.call("computer_action", args)
        if probe.is_error(response):
            blocks = (response.get("result") or {}).get("content") or [{}]
            report["refusal"] = blocks[0].get("text", "")
        else:
            receipt = probe.structured(response)
            report["receipt"] = {k: receipt.get(k) for k in
                                 ("route", "dispatch", "effect", "reason", "next", "evidence")}
        time.sleep(0.3)
        report["after_order"] = entry(covered["id"]).get("order")
        sibling = next(w for w in windows if w["id"] != covered["id"])
        report["sibling_order"] = entry(sibling["id"]).get("order")
    finally:
        m.call("computer_session_close", {"session_id": session})
    if options.delivery == "background":
        report["ok"] = "background_unavailable" in (report.get("refusal") or "") and report["after_order"] == report["before_order"]
    else:
        report["ok"] = report["after_order"] == ["beta", "gamma", "alpha"]
    print(json.dumps(report, ensure_ascii=False, indent=1))
    if options.write:
        json.dump(report, open(options.write, "w"), ensure_ascii=False, indent=1)
    sys.exit(0 if report["ok"] else 1)


if __name__ == "__main__":
    main()
