#!/usr/bin/env python3
"""Exercise two shipped features that had no evidence yet.

1. Long-text verification: a type of 64+ UTF-16 units returns
   `text_delivery_verified` in the receipt, and the field really reads back.
2. Display-scoped sessions: a session whose target is the whole display, with
   coordinates computed from the display frame rather than a window frame.

    export COMPUTER_USE_MCP_TOKEN=...
    python3 Scripts/modes-test.py --write Acceptance/fixture/modes.json
"""
import argparse
import json
import os
import sys
import time

import importlib.util

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("fixture_suite", os.path.join(HERE, "fixture-suite.py"))
suite = importlib.util.module_from_spec(spec)
spec.loader.exec_module(suite)

LONG_TEXT = "cua-long-text-verification-0123456789-abcdefghijklmnopqrstuvwxyz-中文尾巴"


def counter_and_field(session):
    _, by_role = suite.observe(session)
    return suite.counter_value(by_role), suite.field_value(by_role)


def case_long_text():
    window = suite.fixture_window()
    if window is None:
        return False, "fixture window missing"
    session = suite.payload(suite.call("computer_session_open", {
        "title": "long text", "target_type": "window", "target_id": str(window["id"]),
        "delivery_mode": "foreground"}))["session_id"]
    try:
        data, by_role = suite.observe(session)
        field = suite.page_field(by_role)
        if field is None:
            return False, "no text field"
        x, y = suite.point_for(field, data)
        suite.payload(suite.call("computer_action", {"session_id": session, "action_type": "click",
                                                     "frame_id": data["screenshot"]["frame_id"],
                                                     "x": x, "y": y}))
        receipt = suite.payload(suite.call("computer_action", {
            "session_id": session, "action_type": "type_text", "text": LONG_TEXT}))
        time.sleep(0.6)
        _, field_after = counter_and_field(session)
        verified = receipt.get("text_delivery_verified")
        readback = LONG_TEXT in (field_after or "")
        ok = verified is True and readback
        return ok, (f"chars={len(LONG_TEXT)} verified={verified} readback={readback} "
                    f"warning={receipt.get('text_delivery_warning', '')[:40]}")
    finally:
        # Leave the field empty again.
        suite.payload(suite.call("computer_action", {"session_id": session, "action_type": "press_key",
                                                     "key": "cmd+a"}))
        suite.payload(suite.call("computer_action", {"session_id": session, "action_type": "press_key",
                                                     "key": "backspace"}))
        suite.payload(suite.call("computer_session_close", {"session_id": session}))


def case_display_session():
    """Click through a display-scoped session.

    Only one session may own the desktop, so the button geometry and the counter
    are read through short window sessions *before* and *after* the display one.
    """
    displays = suite.payload(suite.call("computer_list_windows", {})).get("displays", [])
    window = suite.fixture_window()
    if not displays or window is None:
        return False, "display or fixture window missing"

    before, button_bounds = read_counter_and_button(window["id"])
    if button_bounds is None:
        return False, "could not locate the button bounds"

    display = displays[0]
    opened = suite.payload(suite.call("computer_session_open", {
        "title": "display probe", "target_type": "display", "target_id": str(display["id"]),
        "allow_display": True, "delivery_mode": "foreground"}))
    session = opened.get("session_id")
    if not session:
        return False, f"display session failed: {opened}"
    try:
        data, _ = suite.observe(session)
        shot = data["screenshot"]
        bounds = shot["logical_bounds"]
        scale = shot["content_rect_pixels"]["width"] / bounds["width"]
        centre_x = button_bounds["x"] + button_bounds["width"] / 2
        centre_y = button_bounds["y"] + button_bounds["height"] / 2
        px = (centre_x - bounds["x"]) * scale
        py = (centre_y - bounds["y"]) * scale
        receipt = suite.payload(suite.call("computer_action", {
            "session_id": session, "action_type": "click", "frame_id": shot["frame_id"],
            "x": round(px, 1), "y": round(py, 1)}))
    finally:
        suite.payload(suite.call("computer_session_close", {"session_id": session}))

    time.sleep(0.4)
    after, _ = read_counter_and_button(window["id"])
    ok = "_error" not in receipt and before is not None and after == before + 1
    return ok, (f"display frame {shot['pixel_width']}x{shot['pixel_height']} "
                f"({scale:.2f} px/pt), counter {before}->{after}, error={receipt.get('_error')}")


def case_display_requires_opt_in():
    """A display session without allow_display must be refused, not opened."""
    displays = suite.payload(suite.call("computer_list_windows", {})).get("displays", [])
    if not displays:
        return False, "no display target"
    opened = suite.payload(suite.call("computer_session_open", {
        "title": "unauthorized display", "target_type": "display",
        "target_id": str(displays[0]["id"])}))
    if opened.get("session_id"):
        suite.payload(suite.call("computer_session_close", {"session_id": opened["session_id"]}))
        return False, "display session opened without allow_display"
    return True, f"refused: {str(opened.get('_error') or opened)[:90]}"


def case_per_action_foreground_upgrade():
    """A background lease must refuse a single foreground action."""
    window = suite.fixture_window()
    if window is None:
        return False, "fixture window missing"
    session = suite.payload(suite.call("computer_session_open", {
        "title": "upgrade probe", "target_type": "window", "target_id": str(window["id"]),
        "delivery_mode": "background"})).get("session_id")
    if not session:
        return False, "background session failed"
    try:
        receipt = suite.payload(suite.call("computer_action", {
            "session_id": session, "action_type": "press_key", "key": "escape",
            "delivery_mode": "foreground"}))
        if receipt.get("_error"):
            return True, f"refused: {str(receipt['_error'])[:90]}"
        return False, "background lease accepted a foreground action"
    finally:
        suite.payload(suite.call("computer_session_close", {"session_id": session}))


def read_counter_and_button(window_id):
    session = suite.payload(suite.call("computer_session_open", {
        "title": "window read", "target_type": "window", "target_id": str(window_id)}))
    sid = session.get("session_id")
    if not sid:
        return None, None
    try:
        _, by_role = suite.observe(sid)
        button = next((node for node in by_role.get("AXButton", []) if node["label"] == "点击计数"), None)
        return suite.counter_value(by_role), (button["bounds"] if button else None)
    finally:
        suite.payload(suite.call("computer_session_close", {"session_id": sid}))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--write")
    options = parser.parse_args()
    if not suite.TOKEN:
        print("COMPUTER_USE_MCP_TOKEN is not set", file=sys.stderr)
        return 2
    suite.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                             "clientInfo": {"name": "modes-test", "version": "1"}})
    results = []
    for name, case in (("long_text_verification", case_long_text),
                       ("display_session", case_display_session),
                       ("display_requires_opt_in", case_display_requires_opt_in),
                       ("per_action_foreground_upgrade", case_per_action_foreground_upgrade)):
        try:
            ok, detail = case()
        except Exception as error:  # noqa: BLE001
            ok, detail = False, f"exception: {error}"
        results.append({"case": name, "ok": ok, "detail": detail})
        print(f"{'PASS' if ok else 'FAIL'}  {name:22s} {detail}")
    summary = {"generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"), "results": results,
               "all_passed": all(item["ok"] for item in results)}
    if options.write:
        os.makedirs(os.path.dirname(options.write) or ".", exist_ok=True)
        with open(options.write, "w") as handle:
            json.dump(summary, handle, ensure_ascii=False, indent=2)
        print("wrote", options.write)
    print("MODES:", "PASS" if summary["all_passed"] else "FAIL")
    return 0 if summary["all_passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
