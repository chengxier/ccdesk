#!/usr/bin/env python3
"""T2/T3 on the covered fixture window: text into a field, then a canvas click.

Background text goes through AX readback; a background canvas click is refused
before dispatch (`background_unavailable`) because the target window is not key.
The foreground arm proves the same actions with real HID input.
"""
import argparse
import importlib.util
import json
import os
import re
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("probe", os.path.join(HERE, "probe-app.py"))
assert spec and spec.loader
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)

ORACLE = "/tmp/cua-fixture-state.json"
TEXT = "版本 2 😀"


def state():
    with open(ORACLE) as handle:
        return json.load(handle)


def entry(window_number):
    return next((w for w in state().get("windows", []) if w.get("window_number") == window_number), {})


def screen_to_pixel(frame, x, y):
    bounds = frame["logical_bounds"]
    scale_x = frame["pixel_width"] / bounds["width"]
    scale_y = frame["pixel_height"] / bounds["height"]
    return ((x - bounds["x"]) * scale_x, (y - bounds["y"]) * scale_y)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--write")
    parser.add_argument("--delivery", default="background", choices=["background", "foreground"])
    options = parser.parse_args()

    url, token = probe.pairing_from_config("computer_use")
    m = probe.MCP(url, token)
    m.handshake()

    windows = probe.structured(m.call("computer_list_windows", {})[0]).get("windows") or []
    fixture = [w for w in windows if (w.get("app") or "") == "CUA Fixture"]
    if len(fixture) < 2:
        sys.exit(f"expected two fixture windows, found {len(fixture)}")
    # z_index 0 is frontmost; the covered window has the larger index.
    covered = max(fixture, key=lambda w: w.get("z_index", 0))
    before = entry(covered["id"])
    report = {"delivery": options.delivery, "covered": covered, "text": TEXT, "before": before}

    session = probe.structured(m.call("computer_session_open", {
        "target_type": "window", "target_id": str(covered["id"]),
        "title": f"E5 T2/T3 {options.delivery}", "delivery_mode": options.delivery})[0]).get("session_id")
    if not session:
        sys.exit("session_open failed")
    try:
        observed = probe.structured(m.call("computer_observe", {"session_id": session, "max_elements": 80})[0])
        nodes = (observed.get("accessibility") or {}).get("nodes") or []
        field = next((n for n in nodes if n.get("role") == "AXTextField"), None)
        canvas_label = next((n for n in nodes if re.match(r"^canvas \d+$", str(n.get("label", "")).strip())), None)
        if field is None or canvas_label is None:
            sys.exit(f"missing fixture elements: {[(n.get('role'), n.get('label')) for n in nodes][:10]}")
        report["field"] = {"bounds": field.get("bounds")}
        report["canvas_label"] = {"label": canvas_label.get("label")}

        focus = probe.structured(m.call("computer_action", {
            "session_id": session, "action_type": "click", "element_ref": field["element_ref"],
            "request_id": "e5-t2-focus"})[0])
        report["focus_receipt"] = {k: focus.get(k) for k in ("route", "dispatch", "effect")}
        typed = probe.structured(m.call("computer_action", {
            "session_id": session, "action_type": "type_text", "text": TEXT,
            "request_id": "e5-t2-type",
            "expect": {"element_ref": field["element_ref"], "field_value": TEXT}})[0])
        report["type_receipt"] = {k: typed.get(k) for k in
                                  ("route", "dispatch", "effect", "reason", "next", "evidence", "text_delivery_verified")}
        time.sleep(0.15)
        report["text_after"] = entry(covered["id"]).get("text")
        report["text_ok"] = report["text_after"] == TEXT

        canvas_index_match = re.search(r"\d+", str(canvas_label.get("label", "canvas 0")))
        assert canvas_index_match
        canvas_index = int(canvas_index_match.group(0))
        shot = probe.structured(m.call("computer_screenshot", {"session_id": session})[0])
        bounds = covered["bounds"]
        # Canvas is an AppKit view at content (20,20,420x160); title bar is 32pt.
        canvas_center = (bounds["x"] + 20 + 210, bounds["y"] + (bounds["height"] - 300) + (300 - 180) + 80)
        px, py = screen_to_pixel(shot, *canvas_center)
        report["canvas_point"] = {"screen": canvas_center, "pixel": [px, py]}
        canvas_response, _ = m.call("computer_action", {
            "session_id": session, "action_type": "click", "frame_id": shot.get("frame_id"),
            "x": px, "y": py, "request_id": "e5-t3-canvas",
            "expect": {"element_ref": canvas_label.get("element_ref"),
                       "field_value": f"canvas {canvas_index + 1}"}})
        if probe.is_error(canvas_response):
            blocks = (canvas_response.get("result") or {}).get("content") or [{}]
            report["canvas_refusal"] = blocks[0].get("text", "")
        else:
            canvas_receipt = probe.structured(canvas_response)
            report["canvas_receipt"] = {k: canvas_receipt.get(k) for k in
                                        ("route", "dispatch", "effect", "reason", "next", "evidence")}
        time.sleep(0.3)
        report["canvas_after"] = entry(covered["id"]).get("canvas")
        report["canvas_ok"] = report["canvas_after"] == (before.get("canvas") or 0) + 1
        sibling = next(w for w in fixture if w["id"] != covered["id"])
        report["sibling"] = entry(sibling["id"])
    finally:
        m.call("computer_session_close", {"session_id": session})

    if options.delivery == "background":
        refused = "background_unavailable" in (report.get("canvas_refusal") or "")
        report["ok"] = report["text_ok"] and refused and not report["canvas_ok"]
    else:
        report["ok"] = report["text_ok"] and report["canvas_ok"]
    print(json.dumps(report, ensure_ascii=False, indent=1))
    if options.write:
        with open(options.write, "w") as handle:
            json.dump(report, handle, ensure_ascii=False, indent=1)
    sys.exit(0 if report["ok"] else 1)


if __name__ == "__main__":
    main()
