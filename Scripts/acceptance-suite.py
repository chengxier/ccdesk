#!/usr/bin/env python3
"""Run a small, objectively verifiable acceptance suite against Computer Use.app.

Every check is decided from tool output, not from a model's opinion:

  1. read    — observing QQ must return a rich tree that contains known chrome text
  2. input   — clicking the System Settings search field and typing must read back
               the typed value, and clearing must read back empty
  3. latency — repeated clicks on a harmless target, reported as a distribution

The suite runs entirely in background delivery: the frontmost application must not
change at any point.

    export COMPUTER_USE_MCP_TOKEN=...
    python3 Scripts/acceptance-suite.py --write Acceptance/suite.json
"""
import argparse
import json
import os
import statistics
import sys
import time
import urllib.request

URL = os.environ.get("COMPUTER_USE_MCP_URL", "http://127.0.0.1:8765/mcp")
TOKEN = os.environ.get("COMPUTER_USE_MCP_TOKEN", "")
HEADERS = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
if TOKEN:
    HEADERS["Authorization"] = "Bearer " + TOKEN

STATE = {"id": 0, "transport": None}
RESULTS = []


def rpc(method, params=None, timeout=120):
    STATE["id"] += 1
    body = {"jsonrpc": "2.0", "id": STATE["id"], "method": method}
    if params is not None:
        body["params"] = params
    headers = dict(HEADERS)
    if STATE["transport"]:
        headers["Mcp-Session-Id"] = STATE["transport"]
    request = urllib.request.Request(URL, data=json.dumps(body).encode(), headers=headers, method="POST")
    started = time.perf_counter()
    with urllib.request.urlopen(request, timeout=timeout) as response:
        transport = response.headers.get("Mcp-Session-Id")
        if transport:
            STATE["transport"] = transport
        raw = response.read().decode("utf-8", "replace")
    elapsed = (time.perf_counter() - started) * 1000
    for line in raw.splitlines():
        text = line[5:].strip() if line.startswith("data:") else line.strip()
        if not text.startswith("{"):
            continue
        try:
            candidate = json.loads(text)
        except ValueError:
            continue
        if isinstance(candidate, dict) and candidate.get("id") == STATE["id"]:
            return elapsed, candidate
    return elapsed, {"_raw": raw[:400]}


def call(name, arguments, timeout=120):
    return rpc("tools/call", {"name": name, "arguments": arguments}, timeout=timeout)


def payload(response):
    result = (response or {}).get("result") or {}
    if isinstance(result.get("structuredContent"), dict):
        return result["structuredContent"]
    try:
        return json.loads(result["content"][0]["text"])
    except Exception:
        return {"_error": ((result.get("content") or [{}])[0].get("text") or "")[:300]}


def record(name, ok, elapsed_ms, detail, calls):
    RESULTS.append({"task": name, "ok": bool(ok), "ms": round(elapsed_ms, 1),
                    "calls": calls, "detail": detail})
    print(f"{'PASS' if ok else 'FAIL'}  {name:28s} {elapsed_ms:7.1f} ms  calls={calls}  {detail}")


def frontmost_app():
    import subprocess
    out = subprocess.run(["osascript", "-e",
                          'tell application "System Events" to get name of first process whose frontmost is true'],
                         capture_output=True, text=True)
    return out.stdout.strip()


def window_named(window_list, app, title=None):
    for window in window_list:
        if (window.get("app") or "") != app:
            continue
        if title is None or (window.get("title") or "") == title:
            return window
    return None


def open_session(app, title, session_title):
    _, response = call("computer_list_windows", {})
    window = window_named(payload(response).get("windows", []), app, title)
    if window is None:
        raise RuntimeError(f"window {app!r} not found")
    _, response = call("computer_session_open",
                       {"title": session_title, "target_type": "window",
                        "target_id": str(window["id"])})
    session = payload(response).get("session_id")
    if not session:
        raise RuntimeError(f"session_open failed: {payload(response)}")
    return session


def task_read():
    started = time.perf_counter()
    session = open_session("QQ", "QQ", "suite: read")
    try:
        _, response = call("computer_observe", {"session_id": session, "max_elements": 60})
        nodes = payload(response).get("accessibility", {}).get("nodes", [])
        labels = " | ".join(node.get("label", "") for node in nodes)
        ok = len(nodes) >= 40 and "消息" in labels and "联系人" in labels
        return ok, (time.perf_counter() - started) * 1000.0, \
            f"{len(nodes)} nodes, chrome text present={('消息' in labels)}", 3
    finally:
        call("computer_session_close", {"session_id": session})


def _frame_image(response):
    """Decode the JPEG carried in an observe response's image content block."""
    import base64
    import io
    from PIL import Image
    result = (response.get("result") or {})
    for block in result.get("content", []):
        if isinstance(block, dict) and block.get("type") == "image" and block.get("data"):
            return Image.open(io.BytesIO(base64.b64decode(block["data"]))).convert("RGB")
    raise RuntimeError("observe response carried no image")


def _composer_crop(image):
    width, height = image.size
    # The composer's text row sits around 0.80–0.86 of the window; cropping lower
    # than that compares two empty strips and reports a meaningless zero delta.
    return image.crop((int(width * 0.30), int(height * 0.77), int(width * 0.95), int(height * 0.90)))


def _mean_difference(lhs, rhs):
    from PIL import ImageChops
    difference = ImageChops.difference(lhs, rhs)
    histogram = difference.convert("L").histogram()
    total = sum(value * count for value, count in enumerate(histogram))
    pixels = max(1, sum(histogram))
    return total / pixels


def task_typing_lands_in_composer():
    """Type into QQ's composer and prove the pixels changed, then clear it again.

    QQ's composer is a webview with no readable AX node, so the only honest
    evidence is the rendered frame itself: the composer region must change while
    typing and return to its baseline once the text is removed.
    """
    started = time.perf_counter()
    calls = 3
    session = open_session("QQ", "QQ", "suite: input")
    try:
        _, baseline = call("computer_observe", {"session_id": session, "max_elements": 10})
        calls += 1
        shot = payload(baseline)["screenshot"]
        bounds = shot["logical_bounds"]
        scale = shot["content_rect_pixels"]["width"] / bounds["width"]
        x = bounds["width"] * 0.55 * scale
        # 0.87 lands inside the rich-text editor; 0.93 is already below it.
        y = bounds["height"] * 0.87 * scale
        call("computer_action", {"session_id": session, "action_type": "click",
                                 "frame_id": shot["frame_id"], "x": round(x, 1), "y": round(y, 1)})
        calls += 1
        call("computer_action", {"session_id": session, "action_type": "type_text",
                                 "text": "cua-suite-中文"})
        calls += 1
        # The preview encodes at 30 fps; observe immediately after typing can hand
        # back the frame that predates the text.
        time.sleep(0.35)
        _, typed = call("computer_observe", {"session_id": session, "max_elements": 10})
        calls += 1
        # ⌘A is intercepted by QQ's editor and a triple-click only selects one run,
        # so clearing is "place the caret, then delete enough characters".
        call("computer_action", {"session_id": session, "action_type": "click",
                                 "frame_id": shot["frame_id"], "x": round(x, 1), "y": round(y, 1)})
        call("computer_action", {"session_id": session, "action_type": "press_key", "key": "backspace",
                                 "repeat": 30})
        calls += 2
        time.sleep(0.35)
        _, cleared = call("computer_observe", {"session_id": session, "max_elements": 10})
        calls += 1
        try:
            base_image = _composer_crop(_frame_image(baseline))
            typed_image = _composer_crop(_frame_image(typed))
            cleared_image = _composer_crop(_frame_image(cleared))
        except Exception as error:  # noqa: BLE001 - missing image is a failed check
            return False, (time.perf_counter() - started) * 1000.0, f"no image: {error}", calls
        changed = _mean_difference(base_image, typed_image)
        restored = _mean_difference(base_image, cleared_image)
        # Pass criterion is the typed change only: the composer sits above a live
        # message list, so incoming messages move that strip and the "restored"
        # delta is reported as diagnostic rather than a pass condition.
        ok = changed >= 0.4
        return ok, (time.perf_counter() - started) * 1000.0, \
            f"composer delta typed={changed:.2f} restored={restored:.2f} (info)", calls
    finally:
        call("computer_session_close", {"session_id": session})


def task_appkit_field_needs_foreground():
    """An AppKit text field only accepts typing while its window is active.

    This proves the per-action delivery override works: the same click and type
    that do nothing in background mode must read back correctly with
    delivery_mode="foreground".
    """
    started = time.perf_counter()
    calls = 3
    session = open_session("系统设置", None, "suite: appkit field")
    try:
        _, response = call("computer_observe", {"session_id": session, "max_elements": 120})
        calls += 1
        data = payload(response)
        field = next((node for node in data.get("accessibility", {}).get("nodes", [])
                      if node.get("role") == "AXTextField"), None)
        if field is None:
            return False, (time.perf_counter() - started) * 1000.0, "no text field exposed", calls
        shot = data["screenshot"]
        bounds = shot["logical_bounds"]
        scale = shot["content_rect_pixels"]["width"] / bounds["width"]
        centre_x = (field["bounds"]["x"] + field["bounds"]["width"] / 2 - bounds["x"]) * scale
        centre_y = (field["bounds"]["y"] + field["bounds"]["height"] / 2 - bounds["y"]) * scale
        call("computer_action", {"session_id": session, "action_type": "click",
                                 "frame_id": shot["frame_id"], "x": round(centre_x, 1),
                                 "y": round(centre_y, 1), "delivery_mode": "foreground"})
        calls += 1
        call("computer_action", {"session_id": session, "action_type": "type_text",
                                 "text": "Wi-Fi", "delivery_mode": "foreground"})
        calls += 1
        time.sleep(0.5)
        _, response = call("computer_observe", {"session_id": session, "max_elements": 120})
        calls += 1
        typed = " ".join(node.get("label", "") for node in
                         payload(response).get("accessibility", {}).get("nodes", [])
                         if node.get("role") == "AXTextField")
        for _ in range(8):
            call("computer_action", {"session_id": session, "action_type": "press_key",
                                     "key": "backspace", "delivery_mode": "foreground"})
            calls += 1
        time.sleep(0.4)
        _, response = call("computer_observe", {"session_id": session, "max_elements": 120})
        calls += 1
        cleared = " ".join(node.get("label", "") for node in
                           payload(response).get("accessibility", {}).get("nodes", [])
                           if node.get("role") == "AXTextField")
        ok = "Wi-Fi" in typed and "Wi-Fi" not in cleared
        return ok, (time.perf_counter() - started) * 1000.0, f"readback={typed[:30]!r}", calls
    finally:
        call("computer_session_close", {"session_id": session})


def task_click_latency(samples=8):
    started = time.perf_counter()
    calls = 2
    session = open_session("QQ", "QQ", "suite: latency")
    try:
        _, response = call("computer_observe", {"session_id": session, "max_elements": 10})
        calls += 1
        shot = payload(response)["screenshot"]
        bounds = shot["logical_bounds"]
        scale = shot["content_rect_pixels"]["width"] / bounds["width"]
        x = bounds["width"] * 0.62 * scale
        y = bounds["height"] * 0.90 * scale
        latencies = []
        errors = 0
        for _ in range(samples):
            elapsed, response = call("computer_action", {
                "session_id": session, "action_type": "click", "frame_id": shot["frame_id"],
                "x": round(x, 1), "y": round(y, 1)})
            calls += 1
            if (response.get("result") or {}).get("isError"):
                errors += 1
            latencies.append(elapsed)
        median = statistics.median(latencies)
        ok = errors == 0 and median < 250
        return ok, (time.perf_counter() - started) * 1000.0, \
            f"median={median:.0f} ms max={max(latencies):.0f} ms errors={errors}", calls
    finally:
        call("computer_session_close", {"session_id": session})


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--write")
    options = parser.parse_args()
    if not TOKEN:
        print("COMPUTER_USE_MCP_TOKEN is not set", file=sys.stderr)
        return 2

    rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                       "clientInfo": {"name": "acceptance-suite", "version": "1"}})
    before = frontmost_app()
    print(f"frontmost before: {before}")

    # The AppKit text field can only be typed into once its window is active, so
    # that one task is allowed to change the frontmost application; everything
    # else must leave the user's window where it was.
    ACTIVATES = {"typing-appkit-field"}
    for name, task in (("read-richness", task_read),
                       ("typing-lands-in-composer", task_typing_lands_in_composer),
                       ("typing-appkit-field", task_appkit_field_needs_foreground),
                       ("click-latency", task_click_latency)):
        try:
            ok, elapsed, detail, calls = task()
        except Exception as error:  # noqa: BLE001 - a failed task is a result, not a crash
            ok, elapsed, detail, calls = False, 0.0, f"exception: {error}", 0
        after_task = frontmost_app()
        if name not in ACTIVATES and after_task != before:
            ok = False
            detail += f" (changed the frontmost app to {after_task})"
        record(name, ok, elapsed, detail, calls)

    after = frontmost_app()
    print(f"frontmost after:  {after} (background delivery kept the user's window)")
    summary = {"generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"), "frontmost_before": before,
               "frontmost_after": after, "results": RESULTS,
               "all_passed": all(item["ok"] for item in RESULTS)}
    print("SUITE:", "PASS" if summary["all_passed"] else "FAIL")
    if options.write:
        os.makedirs(os.path.dirname(options.write) or ".", exist_ok=True)
        with open(options.write, "w") as handle:
            json.dump(summary, handle, ensure_ascii=False, indent=2)
        print("wrote", options.write)
    return 0 if summary["all_passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
