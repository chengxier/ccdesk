#!/usr/bin/env python3
"""T4 (canvas arm): drag the orange square into the yellow box.

Background is expected to refuse before dispatch (`background_unavailable`);
the foreground arm performs the drag and the fixture records whether the drop
landed inside the box. The judge reads the fixture's own state.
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

ORACLE = "/tmp/cua-fixture-state.json"


def entry(window_number):
    with open(ORACLE) as handle:
        state = json.load(handle)
    return next((w for w in state.get("windows", []) if w.get("window_number") == window_number), {})


def screen_to_pixel(frame, x, y):
    bounds = frame["logical_bounds"]
    return ((x - bounds["x"]) * frame["pixel_width"] / bounds["width"],
            (y - bounds["y"]) * frame["pixel_height"] / bounds["height"])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--write")
    parser.add_argument("--delivery", default="foreground", choices=["background", "foreground"])
    options = parser.parse_args()

    url, token = probe.pairing_from_config("computer_use")
    m = probe.MCP(url, token)
    m.handshake()
    windows = probe.structured(m.call("computer_list_windows", {})[0]).get("windows") or []
    fixture = [w for w in windows if (w.get("app") or "") == "CUA Fixture"]
    if len(fixture) < 2:
        sys.exit("fixture windows missing")
    # z_index 0 is frontmost; the covered window has the larger index.
    covered = max(fixture, key=lambda w: w.get("z_index", 0))
    before = entry(covered["id"])
    report = {"delivery": options.delivery, "covered": covered, "before": before}

    session = probe.structured(m.call("computer_session_open", {
        "target_type": "window", "target_id": str(covered["id"]),
        "title": f"T4 canvas drag {options.delivery}", "delivery_mode": options.delivery})[0]).get("session_id")
    if not session:
        sys.exit("session_open failed")
    try:
        observed = probe.structured(m.call("computer_observe", {"session_id": session, "max_elements": 100})[0])
        nodes = (observed.get("accessibility") or {}).get("nodes") or []
        drag_label = next((n for n in nodes if str(n.get("label", "")).startswith("drag ")), None)
        shot = probe.structured(m.call("computer_screenshot", {"session_id": session})[0])
        bounds = covered["bounds"]
        canvas_top = bounds["y"] + (bounds["height"] - 300) + 120
        source = (bounds["x"] + 20 + 55, canvas_top + 85)
        target = (bounds["x"] + 20 + 360, canvas_top + 85)
        fx, fy = screen_to_pixel(shot, *source)
        tx, ty = screen_to_pixel(shot, *target)
        report["drag"] = {"from_screen": source, "to_screen": target, "from_pixel": [fx, fy], "to_pixel": [tx, ty]}
        args = {"session_id": session, "action_type": "drag", "frame_id": shot.get("frame_id"),
                "from_x": fx, "from_y": fy, "to_x": tx, "to_y": ty, "request_id": "t4-canvas"}
        if drag_label:
            current = int(str(drag_label.get("label")).split()[-1])
            args["expect"] = {"element_ref": drag_label.get("element_ref"),
                              "field_value": f"drag {current + 1}"}
        response, _ = m.call("computer_action", args)
        if probe.is_error(response):
            blocks = (response.get("result") or {}).get("content") or [{}]
            report["refusal"] = blocks[0].get("text", "")
        else:
            receipt = probe.structured(response)
            report["receipt"] = {k: receipt.get(k) for k in
                                 ("route", "dispatch", "effect", "reason", "next", "evidence")}
        time.sleep(0.3)
        after = entry(covered["id"])
        report["after"] = after
        report["drag_delta"] = (after.get("drag") or 0) - (before.get("drag") or 0)
        sibling = next(w for w in fixture if w["id"] != covered["id"])
        report["sibling_drag"] = entry(sibling["id"]).get("drag")
    finally:
        m.call("computer_session_close", {"session_id": session})

    if options.delivery == "background":
        report["ok"] = "background_unavailable" in (report.get("refusal") or "") and report["drag_delta"] == 0
    else:
        report["ok"] = report["drag_delta"] == 1
    print(json.dumps(report, ensure_ascii=False, indent=1))
    if options.write:
        with open(options.write, "w") as handle:
            json.dump(report, handle, ensure_ascii=False, indent=1)
    sys.exit(0 if report["ok"] else 1)


if __name__ == "__main__":
    main()
