#!/usr/bin/env python3
"""Strict-background pixel-click probe on the fixture.

One background window_pixel click on the counter button, one on the canvas.
The judge reads the fixture state files and the frontmost app, so a `sent`
receipt with no side effect is visible instead of being trusted.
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


def fixture():
    with open("/tmp/cua-fixture-state.json") as handle:
        return json.load(handle)


def entry(state, number):
    return next(w for w in state["windows"] if w["window_number"] == number)


def pixel(frame, x, y):
    b = frame["logical_bounds"]
    return ((x - b["x"]) * frame["pixel_width"] / b["width"],
            (y - b["y"]) * frame["pixel_height"] / b["height"])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--write", required=True)
    parser.add_argument("--delivery", default="background", choices=["background", "foreground"])
    options = parser.parse_args()
    url, token = probe.pairing_from_config("computer_use")
    m = probe.MCP(url, token)
    m.handshake()
    windows = probe.structured(m.call("computer_list_windows", {"app": "CUA Fixture"})[0])["windows"]
    target = max(windows, key=lambda w: w.get("z_index", 0))
    sibling = next(w for w in windows if w["id"] != target["id"])
    state_before = fixture()
    before = entry(state_before, target["id"])
    sibling_before = entry(state_before, sibling["id"])
    frontmost_before = probe.structured(m.call("computer_list_windows", {})[0]).get("frontmost_app", {}).get("name")
    report = {"target": target["id"], "sibling": sibling["id"],
              "before": {k: before.get(k) for k in ("counter", "canvas", "order")},
              "sibling_before": {k: sibling_before.get(k) for k in ("counter", "canvas", "order")},
              "frontmost_before": frontmost_before}
    session = probe.structured(m.call("computer_session_open", {
        "target_type": "window", "target_id": str(target["id"]),
        "title": "strict background pixel", "delivery_mode": options.delivery})[0])["session_id"]
    try:
        shot = probe.structured(m.call("computer_screenshot", {"session_id": session})[0])
        frame = {"frame_id": shot["frame_id"], "logical_bounds": shot["logical_bounds"],
                 "pixel_width": shot["pixel_width"], "pixel_height": shot["pixel_height"]}
        cases = {}
        views = {"button": (160, 150), "canvas": (355, 400)}
        for name, (x, y) in views.items():
            response, _ = m.call("computer_action", {
                "session_id": session, "action_type": "click", "frame_id": shot["frame_id"],
                "x": x, "y": y, "request_id": f"bg-{name}"})
            if probe.is_error(response):
                blocks = (response.get("result") or {}).get("content") or [{}]
                cases[name] = {"refused": True, "message": blocks[0].get("text", "")[:300]}
            else:
                receipt = probe.structured(response)
                cases[name] = {"refused": False,
                               "receipt": {k: receipt.get(k) for k in
                                           ("route", "dispatch", "effect", "reason", "screen_point")}}
            time.sleep(0.3)
        if options.delivery == "background":
            observed = probe.structured(m.call("computer_observe", {"session_id": session, "max_elements": 120})[0])
            nodes = (observed.get("accessibility") or {}).get("nodes") or []
            button = next((n for n in nodes if n.get("role") == "AXButton"
                           and "点击计数" in str(n.get("label", ""))), None)
            if button:
                response, _ = m.call("computer_action", {
                    "session_id": session, "action_type": "click", "element_ref": button["element_ref"],
                    "request_id": "bg-button-ax"})
                if probe.is_error(response):
                    blocks = (response.get("result") or {}).get("content") or [{}]
                    cases["button_ax"] = {"refused": True, "message": blocks[0].get("text", "")[:300]}
                else:
                    cases["button_ax"] = {"refused": False, "receipt": probe.structured(response)}
                time.sleep(0.3)
        state_after = fixture()
        after = entry(state_after, target["id"])
        sibling_after = entry(state_after, sibling["id"])
        report["cases"] = cases
        report["after"] = {k: after.get(k) for k in ("counter", "canvas", "order")}
        report["sibling_after"] = {k: sibling_after.get(k) for k in ("counter", "canvas", "order")}
        report["frontmost_after"] = probe.structured(m.call("computer_list_windows", {})[0]).get("frontmost_app", {}).get("name")
    finally:
        m.call("computer_session_close", {"session_id": session})
    json.dump(report, open(options.write, "w"), ensure_ascii=False, indent=1)
    print(json.dumps(report, ensure_ascii=False, indent=1))


if __name__ == "__main__":
    main()
