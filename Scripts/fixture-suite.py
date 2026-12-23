#!/usr/bin/env python3
"""Run real tasks against the fixed fixture page, repeatedly, and score them.

The fixture (Acceptance/fixture/cua-fixture.html, opened in a fixed-size Safari
window) has a known UI: one text field, two buttons, a status line, and a
scrollable list. That makes every outcome checkable from tool output:

  type    the text field reads back what was typed
  click   the counter in the status line increments
  scroll  the list region's pixels move

    open -a Safari Acceptance/fixture/cua-fixture.html
    export COMPUTER_USE_MCP_TOKEN=...
    python3 Scripts/fixture-suite.py --rounds 5 --write Acceptance/fixture/results.json
"""
import argparse
import base64
import io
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
ROUNDS = []


def rpc(method, params=None, timeout=120):
    STATE["id"] += 1
    body = {"jsonrpc": "2.0", "id": STATE["id"], "method": method}
    if params is not None:
        body["params"] = params
    headers = dict(HEADERS)
    if STATE["transport"]:
        headers["Mcp-Session-Id"] = STATE["transport"]
    request = urllib.request.Request(URL, data=json.dumps(body).encode(), headers=headers, method="POST")
    try:
        response = urllib.request.urlopen(request, timeout=timeout)
    except urllib.error.HTTPError as error:
        hint = {401: "bearer token missing or wrong", 404: "no MCP transport session yet (call initialize first)"}
        raise SystemExit(f"MCP {error.code}: {hint.get(error.code, 'request rejected')}") from error
    with response as response:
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


def fixture_window():
    windows = payload(call("computer_list_windows", {})).get("windows", [])
    return next((w for w in windows if (w.get("title") or "") == "CUA Fixture"), None)


def observe(session, max_elements=120):
    data = payload(call("computer_observe", {"session_id": session, "max_elements": max_elements}))
    nodes = data.get("accessibility", {}).get("nodes", [])
    by_role = {}
    for node in nodes:
        by_role.setdefault(node.get("role"), []).append(node)
    return data, by_role


def counter_value(by_role):
    for node in by_role.get("AXStaticText", []):
        label = node.get("label", "")
        if label.startswith("count:"):
            try:
                return int(label.split(":", 1)[1].strip())
            except ValueError:
                return None
    return None


def page_field(by_role):
    """The page's own text field, not Safari's address bar.

    Safari exposes its toolbar inside the window's accessibility tree, so the
    first AXTextField can be 「智能搜索栏」 — typing there navigates instead of
    filling the page.
    """
    fields = by_role.get("AXTextField", [])
    for node in fields:
        if "智能搜索栏" not in node.get("label", ""):
            return node
    return fields[0] if fields else None


def field_value(by_role):
    fields = by_role.get("AXTextField", [])
    return fields[0].get("label", "") if fields else ""


def point_for(node, data):
    bounds = data["screenshot"]["logical_bounds"]
    scale = data["screenshot"]["content_rect_pixels"]["width"] / bounds["width"]
    box = node["bounds"]
    return (round((box["x"] + box["width"] / 2 - bounds["x"]) * scale, 1),
            round((box["y"] + box["height"] / 2 - bounds["y"]) * scale, 1))


def task_type(session, marker, delivery=None):
    started = time.perf_counter()
    data, by_role = observe(session)
    field = page_field(by_role)
    if field is None:
        return False, 0.0, "no text field"
    x, y = point_for(field, data)
    extra = {"delivery_mode": delivery} if delivery else {}
    payload(call("computer_action", dict({"session_id": session, "action_type": "click",
                                          "frame_id": data["screenshot"]["frame_id"],
                                          "x": x, "y": y}, **extra)))
    payload(call("computer_action", dict({"session_id": session, "action_type": "type_text",
                                          "text": marker}, **extra)))
    time.sleep(0.45)
    _, after = observe(session)
    ok = marker in field_value(after)
    elapsed = (time.perf_counter() - started) * 1000
    return ok, elapsed, f"field={field_value(after)[:40]!r} delivery={delivery or 'background'}"


def task_click(session, expected_delta):
    started = time.perf_counter()
    data, by_role = observe(session)
    before = counter_value(by_role)
    button = next((n for n in by_role.get("AXButton", []) if n.get("label") == "点击计数"), None)
    if button is None or before is None:
        return False, 0.0, "counter button or status missing"
    # Element press: no coordinates, no activation, the precise path.
    payload(call("computer_action", {"session_id": session, "action_type": "click",
                                     "element_ref": button["element_ref"]}))
    time.sleep(0.35)
    _, after = observe(session)
    now = counter_value(after)
    elapsed = (time.perf_counter() - started) * 1000
    return now == before + expected_delta, elapsed, f"{before} -> {now}"


def task_scroll(session):
    started = time.perf_counter()
    data, _ = observe(session)
    before = image_of(call("computer_screenshot", {"session_id": session, "max_long_edge": 1024}))
    bounds = data["screenshot"]["logical_bounds"]
    scale = data["screenshot"]["content_rect_pixels"]["width"] / bounds["width"]
    payload(call("computer_action", {"session_id": session, "action_type": "scroll",
                                     "frame_id": data["screenshot"]["frame_id"],
                                     "x": round(bounds["width"] * 0.5 * scale, 1),
                                     "y": round(bounds["height"] * 0.78 * scale, 1),
                                     "scroll_direction": "down", "scroll_amount": 5}))
    time.sleep(0.6)
    after = image_of(call("computer_screenshot", {"session_id": session, "max_long_edge": 1024}))
    width, height = before.size
    box = (int(width * 0.05), int(height * 0.55), int(width * 0.95), int(height * 0.98))
    moved = mean_difference(before, after, box)
    payload(call("computer_action", {"session_id": session, "action_type": "scroll",
                                     "frame_id": data["screenshot"]["frame_id"],
                                     "x": round(bounds["width"] * 0.5 * scale, 1),
                                     "y": round(bounds["height"] * 0.78 * scale, 1),
                                     "scroll_direction": "up", "scroll_amount": 5}))
    elapsed = (time.perf_counter() - started) * 1000
    return moved >= 1.0, elapsed, f"list pixel delta {moved:.2f}"


def clear_field(session):
    _, by_role = observe(session)
    button = next((n for n in by_role.get("AXButton", []) if n.get("label") == "清空"), None)
    if button:
        payload(call("computer_action", {"session_id": session, "action_type": "click",
                                         "element_ref": button["element_ref"]}))


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--rounds", type=int, default=5)
    parser.add_argument("--write")
    options = parser.parse_args()
    if not TOKEN:
        print("COMPUTER_USE_MCP_TOKEN is not set", file=sys.stderr)
        return 2
    rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                       "clientInfo": {"name": "fixture-suite", "version": "1"}})
    window = fixture_window()
    if window is None:
        print("CUA Fixture window not found — open Acceptance/fixture/cua-fixture.html in Safari",
              file=sys.stderr)
        return 1

    frontmost_before = subprocess_frontmost()
    session = payload(call("computer_session_open", {"title": "fixture suite", "target_type": "window",
                                                     "target_id": str(window["id"])}))["session_id"]
    typed_background = None
    try:
        for index in range(1, options.rounds + 1):
            marker = f"cua-{index}-测试"
            if typed_background is None:
                ok, elapsed, detail = task_type(session, marker)
                typed_background = ok
                if not ok:
                    # Fall back to a foreground action for this round and record
                    # that the background path does not work for this target.
                    ok, elapsed, detail = task_type(session, marker, delivery="foreground")
                    detail += " (background failed, foreground used)"
            else:
                ok, elapsed, detail = task_type(session, marker, delivery=None if typed_background else "foreground")
            ROUNDS.append({"round": index, "task": "type", "ok": ok, "ms": round(elapsed, 1), "detail": detail})
            print(f"{'PASS' if ok else 'FAIL'}  round {index} type    {elapsed:7.1f} ms  {detail}")
            clear_field(session)

            ok, elapsed, detail = task_click(session, 1)
            ROUNDS.append({"round": index, "task": "click", "ok": ok, "ms": round(elapsed, 1), "detail": detail})
            print(f"{'PASS' if ok else 'FAIL'}  round {index} click   {elapsed:7.1f} ms  {detail}")

            ok, elapsed, detail = task_scroll(session)
            ROUNDS.append({"round": index, "task": "scroll", "ok": ok, "ms": round(elapsed, 1), "detail": detail})
            print(f"{'PASS' if ok else 'FAIL'}  round {index} scroll  {elapsed:7.1f} ms  {detail}")
    finally:
        payload(call("computer_session_close", {"session_id": session}))

    frontmost_after = subprocess_frontmost()
    passed = sum(1 for item in ROUNDS if item["ok"])
    latencies = {}
    for task in ("type", "click", "scroll"):
        values = [item["ms"] for item in ROUNDS if item["task"] == task and item["ok"]]
        if values:
            latencies[task] = {"median": round(statistics.median(values), 1), "max": round(max(values), 1)}
    summary = {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"),
        "rounds": options.rounds, "tasks": len(ROUNDS), "passed": passed,
        "success_rate": round(passed / max(1, len(ROUNDS)), 3),
        "latency": latencies, "frontmost_before": frontmost_before, "frontmost_after": frontmost_after,
        "background_typing_works": typed_background, "results": ROUNDS,
    }
    print(json.dumps({k: summary[k] for k in ("tasks", "passed", "success_rate", "latency",
                                              "frontmost_before", "frontmost_after",
                                              "background_typing_works")}, ensure_ascii=False, indent=2))
    if options.write:
        os.makedirs(os.path.dirname(options.write) or ".", exist_ok=True)
        with open(options.write, "w") as handle:
            json.dump(summary, handle, ensure_ascii=False, indent=2)
        print("wrote", options.write)
    floor = 0.95 if typed_background else 0.8
    return 0 if summary["success_rate"] >= floor else 1


def subprocess_frontmost():
    import subprocess
    out = subprocess.run(["osascript", "-e",
                          'tell application "System Events" to get name of first process whose frontmost is true'],
                         capture_output=True, text=True)
    return out.stdout.strip()


if __name__ == "__main__":
    raise SystemExit(main())
