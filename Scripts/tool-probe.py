#!/usr/bin/env python3
"""Exercise the tool surface that the acceptance suite does not cover.

scroll / computer_cursor_position / computer_zoom / drag had never been driven
through the real MCP path. Each probe decides success from evidence:

  scroll           the scrolled region's pixels move (AX alone is not proof:
                   QQ keeps the same accessibility labels while its list scrolls)
  cursor_position  the reported point matches the point the pointer was moved to
  zoom             the crop comes back at the requested size, as an image
  drag             the window moves, or the receipt explains why it could not

    export COMPUTER_USE_MCP_TOKEN=...
    python3 Scripts/tool-probe.py
"""
import argparse
import base64
import io
import json
import os
import sys
import time
import urllib.request

URL = os.environ.get("COMPUTER_USE_MCP_URL", "http://127.0.0.1:8765/mcp")
TOKEN = os.environ.get("COMPUTER_USE_MCP_TOKEN", "")
HEADERS = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
if TOKEN:
    HEADERS["Authorization"] = "Bearer " + TOKEN
STATE = {"id": 0, "transport": None}


def rpc(method, params=None, timeout=120):
    STATE["id"] += 1
    body = {"jsonrpc": "2.0", "id": STATE["id"], "method": method}
    if params is not None:
        body["params"] = params
    headers = dict(HEADERS)
    if STATE["transport"]:
        headers["Mcp-Session-Id"] = STATE["transport"]
    request = urllib.request.Request(URL, data=json.dumps(body).encode(), headers=headers, method="POST")
    with urllib.request.urlopen(request, timeout=timeout) as response:
        transport = response.headers.get("Mcp-Session-Id")
        if transport:
            STATE["transport"] = transport
        raw = response.read().decode("utf-8", "replace")
    for line in raw.splitlines():
        text = line[5:].strip() if line.startswith("data:") else line.strip()
        if not text.startswith("{"):
            continue
        try:
            candidate = json.loads(text)
        except ValueError:
            continue
        if isinstance(candidate, dict) and candidate.get("id") == STATE["id"]:
            return candidate
    return {"_raw": raw[:300]}


def call(name, arguments, timeout=120):
    return rpc("tools/call", {"name": name, "arguments": arguments}, timeout=timeout)


def payload(response):
    result = (response or {}).get("result") or {}
    if result.get("isError"):
        return {"_error": (result.get("content") or [{}])[0].get("text", "")[:200]}
    if isinstance(result.get("structuredContent"), dict):
        return result["structuredContent"]
    try:
        return json.loads(result["content"][0]["text"])
    except Exception:
        return {"_raw": ((result.get("content") or [{}])[0].get("text") or "")[:200]}


def image_of(response):
    from PIL import Image
    for block in ((response.get("result") or {}).get("content") or []):
        if isinstance(block, dict) and block.get("type") == "image" and block.get("data"):
            return Image.open(io.BytesIO(base64.b64decode(block["data"]))).convert("RGB")
    return None


def mean_difference(lhs, rhs, box):
    from PIL import ImageChops
    difference = ImageChops.difference(lhs.crop(box), rhs.crop(box)).convert("L")
    histogram = difference.histogram()
    return sum(value * count for value, count in enumerate(histogram)) / max(1, sum(histogram))


FIXTURE_APP = "Safari浏览器"
FIXTURE_TITLE = "CUA Fixture"


def window(app, title=None):
    windows = payload(call("computer_list_windows", {})).get("windows", [])
    return next((w for w in windows if (w.get("app") or "") == app
                 and (title is None or (w.get("title") or "") == title)), None)


def open_session(app, title, session_title):
    target = window(app, title)
    if target is None:
        raise RuntimeError(f"{app} window not found")
    data = payload(call("computer_session_open", {"title": session_title, "target_type": "window",
                                                  "target_id": str(target["id"])}))
    if "session_id" not in data:
        raise RuntimeError(f"open failed: {data}")
    return data["session_id"]


def geometry(session):
    shot = payload(call("computer_observe", {"session_id": session, "max_elements": 5}))["screenshot"]
    bounds = shot["logical_bounds"]
    scale = shot["content_rect_pixels"]["width"] / bounds["width"]
    return shot, bounds, scale


def probe_scroll():
    session = open_session(FIXTURE_APP, FIXTURE_TITLE, "probe scroll")
    try:
        shot, bounds, scale = geometry(session)
        before = image_of(call("computer_screenshot", {"session_id": session, "max_long_edge": 1024}))
        payload(call("computer_action", {"session_id": session, "action_type": "scroll",
                                         "frame_id": shot["frame_id"],
                                         "x": round(bounds["width"] * 0.5 * scale, 1),
                                         "y": round(bounds["height"] * 0.78 * scale, 1),
                                         "scroll_direction": "down", "scroll_amount": 8}))
        time.sleep(0.7)
        after = image_of(call("computer_screenshot", {"session_id": session, "max_long_edge": 1024}))
        width, height = before.size
        box = (int(width * 0.05), int(height * 0.55), int(width * 0.95), int(height * 0.98))
        moved = mean_difference(before, after, box)
        # Return the list to the top so a second run has somewhere to scroll from.
        payload(call("computer_action", {"session_id": session, "action_type": "scroll",
                                         "frame_id": shot["frame_id"],
                                         "x": round(bounds["width"] * 0.5 * scale, 1),
                                         "y": round(bounds["height"] * 0.78 * scale, 1),
                                         "scroll_direction": "up", "scroll_amount": 8}))
        return moved >= 1.0, f"list region pixel delta {moved:.2f}"
    finally:
        call("computer_session_close", {"session_id": session})


def probe_cursor_position():
    session = open_session(FIXTURE_APP, FIXTURE_TITLE, "probe cursor")
    try:
        shot, bounds, scale = geometry(session)
        expected_x = bounds["width"] * 0.5 * scale
        expected_y = bounds["height"] * 0.5 * scale
        payload(call("computer_action", {"session_id": session, "action_type": "move",
                                         "frame_id": shot["frame_id"],
                                         "x": round(expected_x, 1), "y": round(expected_y, 1)}))
        time.sleep(0.2)
        position = payload(call("computer_cursor_position", {"session_id": session}))
        ok = (position.get("x") is not None
              and abs(position["x"] - expected_x) < 30 and abs(position["y"] - expected_y) < 30)
        return ok, f"reported ({position.get('x')}, {position.get('y')}) expected ({expected_x:.0f}, {expected_y:.0f})"
    finally:
        call("computer_session_close", {"session_id": session})


def probe_zoom():
    session = open_session(FIXTURE_APP, FIXTURE_TITLE, "probe zoom")
    try:
        shot, _, _ = geometry(session)
        response = call("computer_zoom", {"session_id": session, "frame_id": shot["frame_id"],
                                          "region": [100, 100, 300, 220]})
        image = image_of(response)
        ok = image is not None and image.size[0] >= 200 and image.size[1] >= 120
        return ok, f"crop size {image.size if image else None}"
    finally:
        call("computer_session_close", {"session_id": session})


def probe_drag():
    before = window(FIXTURE_APP, FIXTURE_TITLE)
    session = open_session(FIXTURE_APP, FIXTURE_TITLE, "probe drag")
    try:
        shot, bounds, scale = geometry(session)
        receipt = payload(call("computer_action", {
            "session_id": session, "action_type": "drag", "frame_id": shot["frame_id"],
            "from_x": round(bounds["width"] * 0.5 * scale, 1), "from_y": round(10 * scale, 1),
            "to_x": round((bounds["width"] * 0.5 + 40) * scale, 1), "to_y": round(34 * scale, 1)}))
        time.sleep(0.6)
        after = window(FIXTURE_APP, FIXTURE_TITLE)
        if before["bounds"] != after["bounds"]:
            return True, "window moved by the drag"
        if receipt.get("warning"):
            return True, "window did not move, and the receipt explains why (needs delivery_mode=foreground)"
        return False, f"window did not move and no warning was returned: {receipt}"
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
                       "clientInfo": {"name": "tool-probe", "version": "1"}})
    results = []
    for name, probe in (("scroll", probe_scroll), ("cursor_position", probe_cursor_position),
                        ("zoom", probe_zoom), ("drag", probe_drag)):
        try:
            ok, detail = probe()
        except Exception as error:  # noqa: BLE001
            ok, detail = False, f"exception: {error}"
        results.append({"tool": name, "ok": ok, "detail": detail})
        print(f"{'PASS' if ok else 'FAIL'}  {name:16s} {detail}")
    if options.write:
        os.makedirs(os.path.dirname(options.write) or ".", exist_ok=True)
        with open(options.write, "w") as handle:
            json.dump({"generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"), "results": results},
                      handle, ensure_ascii=False, indent=2)
        print("wrote", options.write)
    return 0 if all(item["ok"] for item in results) else 1


if __name__ == "__main__":
    raise SystemExit(main())
