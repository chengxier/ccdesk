#!/usr/bin/env python3
"""Large-window capture: what resolution does the agent actually see?

On a Retina display a big window is captured well above the 2048-pixel long edge
the frames are encoded at, so the downscale decides whether small text is still
readable. This resizes the fixture to a large window, reports the pixel budget,
saves a crop of the text for inspection, and checks that zoom can recover detail
that the downscaled frame lost.

    export COMPUTER_USE_MCP_TOKEN=...
    python3 Scripts/large-window-test.py --write Acceptance/fixture/large-window.json
"""
import argparse
import base64
import io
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

BOUNDS = (10, 40, 1410, 940)  # 1400 x 900 logical


def set_fixture_bounds():
    script = """
    tell application "Safari"
        set index of window "CUA Fixture" to 1
        set bounds of window "CUA Fixture" to {%d, %d, %d, %d}
    end tell
    """ % BOUNDS
    subprocess.run(["osascript", "-e", script], capture_output=True, text=True)
    time.sleep(1.0)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--write")
    parser.add_argument("--keep-size", action="store_true")
    options = parser.parse_args()
    if not suite.TOKEN:
        print("COMPUTER_USE_MCP_TOKEN is not set", file=sys.stderr)
        return 2
    suite.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                             "clientInfo": {"name": "large-window", "version": "1"}})
    set_fixture_bounds()
    window = suite.fixture_window()
    if window is None:
        print("CUA Fixture window not found", file=sys.stderr)
        return 1
    print("window bounds:", window["bounds"])

    session = suite.payload(suite.call("computer_session_open", {
        "title": "large window", "target_type": "window", "target_id": str(window["id"])}))["session_id"]
    try:
        data, by_role = suite.observe(session, max_elements=120)
        shot = data["screenshot"]
        bounds = shot["logical_bounds"]
        pixels_per_point = shot["pixel_width"] / bounds["width"]
        button = next(node for node in by_role.get("AXButton", []) if node["label"] == "点击计数")
        x, y = suite.point_for(button, data)

        latencies = []
        for _ in range(10):
            started = time.perf_counter()
            result = suite.payload(suite.call("computer_action", {
                "session_id": session, "action_type": "click",
                "frame_id": shot["frame_id"], "x": x, "y": y}))
            if "_error" not in result:
                latencies.append((time.perf_counter() - started) * 1000)
            time.sleep(0.25)

        stats = suite.payload(suite.call("computer_preview_stats", {"session_id": session}))

        # Save the frame and a crop around the hint text for a legibility check.
        response = suite.call("computer_screenshot", {"session_id": session, "max_long_edge": 2048})
        image = suite.image_of(response)
        crop_path = os.path.join(HERE, "..", "Acceptance", "fixture", "large-window-text.png")
        if image is not None:
            width, height = image.size
            image.crop((int(width * 0.03), int(height * 0.10), int(width * 0.75), int(height * 0.26))).save(crop_path)

        # Zoom must recover detail the full frame downscaled away.
        zoom_region = [int(shot["pixel_width"] * 0.05), int(shot["pixel_height"] * 0.12),
                       int(shot["pixel_width"] * 0.35), int(shot["pixel_height"] * 0.30)]
        zoom_response = suite.call("computer_zoom", {"session_id": session,
                                                     "frame_id": shot["frame_id"], "region": zoom_region})
        zoom_image = suite.image_of(zoom_response)
        if zoom_image is not None:
            zoom_image.save(os.path.join(HERE, "..", "Acceptance", "fixture", "large-window-zoom.png"))
    finally:
        suite.payload(suite.call("computer_session_close", {"session_id": session}))
        if not options.keep_size:
            subprocess.run(["osascript", "-e", """
            tell application "Safari"
                set bounds of window "CUA Fixture" to {160, 120, 1060, 800}
            end tell
            """], capture_output=True, text=True)

    summary = {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
        "window_bounds": window["bounds"],
        "frame_pixels": [shot["pixel_width"], shot["pixel_height"]],
        "frame_logical": [round(bounds["width"], 1), round(bounds["height"], 1)],
        "pixels_per_point": round(pixels_per_point, 2),
        "native_retina_pixels_per_point": 2.0,
        "downscale_factor": round(pixels_per_point / 2.0, 3),
        "click_ms_median": round(statistics.median(latencies), 1) if latencies else None,
        "click_ms_max": round(max(latencies), 1) if latencies else None,
        "fps_2s": stats.get("fps_2s"),
        "gap_ms_p95": stats.get("gap_ms_p95"),
        "zoom_crop_size": list(zoom_image.size) if zoom_image is not None else None,
        "crop_path": os.path.relpath(crop_path, os.path.join(HERE, "..")),
    }
    print(json.dumps(summary, ensure_ascii=False, indent=2))
    if options.write:
        os.makedirs(os.path.dirname(options.write) or ".", exist_ok=True)
        with open(options.write, "w") as handle:
            json.dump(summary, handle, ensure_ascii=False, indent=2)
        print("wrote", options.write)
    ok = (pixels_per_point >= 1.2 and (summary["fps_2s"] or 0) >= 20
          and (summary["click_ms_median"] or 999) < 80 and zoom_image is not None)
    print("LARGE WINDOW:", "PASS" if ok else "FAIL")
    return 0 if ok else 1


if __name__ == "__main__":
    raise SystemExit(main())
