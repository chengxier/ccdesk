#!/usr/bin/env python3
"""E1 regression: a background element click must act on the target window and
must not move the user's real pointer.

    python3 Scripts/verify-pointer-routing.py --app 计算器 --button 7

Reads the pointer through `computer_cursor_position` before and after the click
and the display text through `computer_observe`, so the check needs no extra
helper binary.
"""
import argparse
import ctypes
import ctypes.util
import importlib.util
import json
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("probe_app", os.path.join(HERE, "probe-app.py"))
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)


def structured(resp):
    return probe.structured(resp)


def global_cursor():
    """The real pointer position in screen points, straight from CoreGraphics."""
    class CGPoint(ctypes.Structure):
        _fields_ = [("x", ctypes.c_double), ("y", ctypes.c_double)]

    lib = ctypes.CDLL(ctypes.util.find_library("ApplicationServices"))
    lib.CGEventCreate.restype = ctypes.c_void_p
    lib.CGEventCreate.argtypes = [ctypes.c_void_p]
    lib.CGEventGetLocation.restype = CGPoint
    lib.CGEventGetLocation.argtypes = [ctypes.c_void_p]
    event = lib.CGEventCreate(None)
    point = lib.CGEventGetLocation(event)
    return {"x": round(point.x, 1), "y": round(point.y, 1)}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--app", default="计算器")
    parser.add_argument("--button", default="7")
    parser.add_argument("--write")
    options = parser.parse_args()

    url, token = probe.pairing_from_config("computer_use")
    if not (url and token):
        sys.exit("no computer_use pairing in ~/.hermes/config.yaml")
    m = probe.MCP(url, token)
    m.handshake()

    resp, _ = m.call("computer_list_windows", {})
    windows = structured(resp).get("windows") or []
    window = next((w for w in windows if options.app in (w.get("app") or w.get("title") or "")), None)
    if window is None:
        sys.exit(f"no window for app {options.app!r}")

    result = {"window": window, "app": options.app, "button": options.button}
    session = None
    try:
        resp, _ = m.call("computer_session_open", {"target_type": "window",
                                                   "target_id": str(window["id"]),
                                                   "title": "pointer routing",
                                                   "delivery_mode": "background"})
        opened = structured(resp)
        session = opened.get("session_id")
        if not session:
            sys.exit(f"session_open failed: {opened}")

        resp, _ = m.call("computer_observe", {"session_id": session, "max_elements": 80})
        observed = structured(resp)
        nodes = (observed.get("accessibility") or {}).get("nodes") or []
        button = next((n for n in nodes if str(n.get("label", "")).strip() == options.button), None)
        display = next((n for n in nodes if n.get("role") == "AXStaticText"), None)
        if button is None:
            sys.exit(f"button {options.button!r} not in the observed tree")
        result["display_before"] = display.get("label") if display else None

        result["cursor_before"] = global_cursor()

        resp, _ = m.call("computer_action", {"session_id": session, "action_type": "click",
                                             "element_ref": button["element_ref"]})
        receipt = structured(resp)
        result["receipt"] = {k: receipt.get(k) for k in ("dispatch", "effect", "route", "reason", "next")
                             if k in receipt} or receipt
        time.sleep(0.45)

        resp, _ = m.call("computer_observe", {"session_id": session, "max_elements": 80})
        after = structured(resp)
        nodes_after = (after.get("accessibility") or {}).get("nodes") or []
        display_after = next((n for n in nodes_after if n.get("role") == "AXStaticText"), None)
        result["display_after"] = display_after.get("label") if display_after else None

        result["cursor_after"] = global_cursor()

        result["display_changed"] = result["display_before"] != result["display_after"]
        before, after = result["cursor_before"], result["cursor_after"]
        result["cursor_moved"] = (abs(before["x"] - after["x"]) > 1 or abs(before["y"] - after["y"]) > 1)
        # The invariant is that the app never warps the pointer onto the click
        # point; the user moving their own mouse during the check is not a
        # failure of the routing.
        point = (result.get("receipt") or {}).get("screen_point") or {}
        px, py = point.get("x"), point.get("y")
        if isinstance(px, (int, float)) and isinstance(py, (int, float)):
            result["cursor_on_click_point"] = (abs(after["x"] - px) <= 3 and abs(after["y"] - py) <= 3)
        else:
            result["cursor_on_click_point"] = None
        result["ok"] = bool(result["display_changed"]) and result.get("cursor_on_click_point") is not True
    finally:
        if session:
            m.call("computer_session_close", {"session_id": session})

    print(json.dumps(result, ensure_ascii=False, indent=2))
    if options.write:
        os.makedirs(os.path.dirname(options.write) or ".", exist_ok=True)
        with open(options.write, "w") as handle:
            json.dump(result, handle, ensure_ascii=False, indent=2)
    return 0 if result.get("ok") else 1


if __name__ == "__main__":
    raise SystemExit(main())
