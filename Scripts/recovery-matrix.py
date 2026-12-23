#!/usr/bin/env python3
"""Recovery and concurrency matrix over the real MCP transport.

Cases:
  A  a second connection cannot take a live lease, and the first keeps working
  B  after the owner closes, the second connection can open immediately
  C  two actions in flight on one session: no corruption, the session survives
  D  close racing an action: no crash, the lease is released, a new session opens
  E  (optional) an abandoned lease is reclaimed after the idle window

    export COMPUTER_USE_MCP_TOKEN=...
    python3 Scripts/recovery-matrix.py [--takeover-wait 95]
"""
import argparse
import json
import os
import sys
import threading
import time
import urllib.request

URL = os.environ.get("COMPUTER_USE_MCP_URL", "http://127.0.0.1:8765/mcp")
TOKEN = os.environ.get("COMPUTER_USE_MCP_TOKEN", "")
RESULTS = []


def record(name, ok, detail):
    RESULTS.append({"case": name, "ok": bool(ok), "detail": detail})
    print(f"{'PASS' if ok else 'FAIL'}  {name:28s} {detail}")


class Client:
    """One MCP transport session (its own Mcp-Session-Id)."""

    def __init__(self, name):
        self.name = name
        self.transport = None
        self.message_id = 0
        self.rpc("initialize", {"protocolVersion": "2025-06-18", "capabilities": {},
                                "clientInfo": {"name": name, "version": "1"}})

    def rpc(self, method, params=None, timeout=120):
        self.message_id += 1
        body = {"jsonrpc": "2.0", "id": self.message_id, "method": method}
        if params is not None:
            body["params"] = params
        headers = {"Content-Type": "application/json", "Accept": "application/json, text/event-stream"}
        if TOKEN:
            headers["Authorization"] = "Bearer " + TOKEN
        if self.transport:
            headers["Mcp-Session-Id"] = self.transport
        request = urllib.request.Request(URL, data=json.dumps(body).encode(), headers=headers, method="POST")
        try:
            response = urllib.request.urlopen(request, timeout=timeout)
        except urllib.error.HTTPError as error:
            return {"_http": error.code, "_body": error.read().decode("utf-8", "replace")[:200]}
        with response as response:
            transport = response.headers.get("Mcp-Session-Id")
            if transport:
                self.transport = transport
            raw = response.read().decode("utf-8", "replace")
        for line in raw.splitlines():
            text = line[5:].strip() if line.startswith("data:") else line.strip()
            if not text.startswith("{"):
                continue
            try:
                candidate = json.loads(text)
            except ValueError:
                continue
            if isinstance(candidate, dict) and candidate.get("id") == self.message_id:
                return candidate
        return {"_raw": raw[:200]}

    def call(self, name, arguments, timeout=120):
        return self.rpc("tools/call", {"name": name, "arguments": arguments}, timeout=timeout)

    # --- typed helpers -------------------------------------------------
    def payload(self, response):
        result = (response or {}).get("result") or {}
        if result.get("isError"):
            return {"_error": (result.get("content") or [{}])[0].get("text", "")[:200]}
        if isinstance(result.get("structuredContent"), dict):
            return result["structuredContent"]
        try:
            return json.loads(result["content"][0]["text"])
        except Exception:
            return {"_raw": ((result.get("content") or [{}])[0].get("text") or "")[:200]}

    def windows(self):
        return self.payload(self.call("computer_list_windows", {})).get("windows", [])

    def open_session(self, title, target_id):
        return self.payload(self.call("computer_session_open", {
            "title": title, "target_type": "window", "target_id": str(target_id)}))

    def close(self, session):
        return self.payload(self.call("computer_session_close", {"session_id": session}))

    def observe(self, session, max_elements=20):
        return self.payload(self.call("computer_observe", {"session_id": session,
                                                           "max_elements": max_elements}))


def fixture_id(client):
    window = next((w for w in client.windows() if (w.get("title") or "") == "CUA Fixture"), None)
    return window["id"] if window else None


def case_a_and_b():
    first, second = Client("owner"), Client("intruder")
    target = fixture_id(first)
    if target is None:
        record("A second connection refused", False, "fixture window missing")
        return None
    opened = first.open_session("matrix owner", target)
    session = opened.get("session_id")
    if not session:
        record("A second connection refused", False, f"owner could not open: {opened}")
        return None

    intruder = second.open_session("matrix intruder", target)
    refused = "session_id" not in intruder
    still_works = first.observe(session).get("screenshot") is not None
    record("A second connection refused", refused and still_works,
           f"intruder={'refused' if refused else 'ADMITTED'}, owner observe={still_works}, "
           f"detail={str(intruder.get('_error', intruder))[:60]}")

    first.close(session)
    retry = second.open_session("matrix intruder retry", target)
    admitted = "session_id" in retry
    if admitted:
        second.close(retry["session_id"])
    record("B handover after close", admitted, f"retry={'ok' if admitted else retry.get('_error')}")
    return None


def case_c_two_actions():
    client = Client("racer")
    target = fixture_id(client)
    opened = client.open_session("matrix race", target)
    session = opened.get("session_id")
    if not session:
        record("C two actions in flight", False, f"open failed: {opened}")
        return
    observed = client.observe(session)
    shot = observed.get("screenshot")
    if not shot:
        record("C two actions in flight", False, "no frame")
        return
    results = {}

    def fire(tag, x):
        results[tag] = client.payload(client.call("computer_action", {
            "session_id": session, "action_type": "click", "frame_id": shot["frame_id"],
            "x": round(shot["pixel_width"] * x, 1), "y": round(shot["pixel_height"] * 0.5, 1)}))

    def hold():
        # A long action keeps the session busy for a deterministic overlap; two
        # clicks fired back-to-back can simply run one after the other.
        results["hold"] = client.payload(client.call("computer_action", {
            "session_id": session, "action_type": "wait", "milliseconds": 400}))

    holder = threading.Thread(target=hold)
    holder.start()
    time.sleep(0.05)
    intruder = threading.Thread(target=fire, args=("during_hold", 0.5))
    intruder.start()
    holder.join()
    intruder.join()
    message = results.get("during_hold", {}).get("_error", "").lower()
    rejected = "in progress" in message or "action or batch is running" in message
    survived = client.observe(session).get("screenshot") is not None
    record("C overlapping action rejected", survived and rejected,
           f"second action={'rejected' if rejected else results.get('during_hold')}, "
           f"session alive={survived}")
    client.close(session)


def case_d_close_races_action():
    client = Client("closer")
    target = fixture_id(client)
    opened = client.open_session("matrix close race", target)
    session = opened.get("session_id")
    if not session:
        record("D close races action", False, f"open failed: {opened}")
        return
    observed = client.observe(session)
    shot = observed.get("screenshot")
    outcome = {}

    def fire():
        outcome["action"] = client.payload(client.call("computer_action", {
            "session_id": session, "action_type": "click", "frame_id": shot["frame_id"],
            "x": round(shot["pixel_width"] * 0.5, 1), "y": round(shot["pixel_height"] * 0.5, 1)}))

    def close():
        time.sleep(0.01)
        outcome["close"] = client.close(session)

    action_thread = threading.Thread(target=fire)
    close_thread = threading.Thread(target=close)
    action_thread.start()
    close_thread.start()
    action_thread.join()
    close_thread.join()
    reopened = client.open_session("matrix after race", target)
    recovered = "session_id" in reopened
    if recovered:
        client.close(reopened["session_id"])
    record("D close races action", recovered,
           f"action={'error' if '_error' in outcome.get('action', {}) else 'sent'}, "
           f"lease recoverable={recovered}")


def move_window(dx, dy):
    import subprocess
    script = f"""
    tell application "Safari"
        set w to window "CUA Fixture"
        set {{x0, y0, x1, y1}} to bounds of w
        set bounds of w to {{x0 + {dx}, y0 + {dy}, x1 + {dx}, y1 + {dy}}}
    end tell
    """
    subprocess.run(["osascript", "-e", script], capture_output=True, text=True)


def case_f_window_moved():
    """A frame captured before the window moved must not be used to click."""
    client = Client("mover")
    target = fixture_id(client)
    opened = client.open_session("matrix moved window", target)
    session = opened.get("session_id")
    if not session:
        record("F stale frame after window move", False, f"open failed: {opened}")
        return
    observed = client.observe(session)
    shot = observed.get("screenshot")
    move_window(70, 40)
    time.sleep(0.6)
    stale = client.payload(client.call("computer_action", {
        "session_id": session, "action_type": "click", "frame_id": shot["frame_id"],
        "x": round(shot["pixel_width"] * 0.5, 1), "y": round(shot["pixel_height"] * 0.5, 1)}))
    rejected = "_error" in stale
    fresh = client.observe(session)
    fresh_shot = fresh.get("screenshot")
    ok_after = False
    if fresh_shot:
        retried = client.payload(client.call("computer_action", {
            "session_id": session, "action_type": "click", "frame_id": fresh_shot["frame_id"],
            "x": round(fresh_shot["pixel_width"] * 0.5, 1), "y": round(fresh_shot["pixel_height"] * 0.5, 1)}))
        ok_after = "_error" not in retried
    move_window(-70, -40)
    client.close(session)
    record("F stale frame after window move", rejected and ok_after,
           f"stale frame={'rejected' if rejected else 'ACCEPTED'}, fresh frame click={'ok' if ok_after else 'failed'}, "
           f"detail={str(stale.get('_error'))[:70]}")


def restore_fixture():
    """Re-open the fixture page in a fixed-size Safari window."""
    import subprocess
    path = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))),
                        "Acceptance", "fixture", "cua-fixture.html")
    # `open -a Safari <file>` adds a tab to the current window; a new document
    # gives a new window, which is what a window-scoped test target needs.
    subprocess.run(["osascript", "-e",
                    f'tell application "Safari" to make new document with properties '
                    f'{{URL:"file://{path}"}}'], capture_output=True, text=True)
    time.sleep(2.0)
    subprocess.run(["osascript", "-e", """
    tell application "Safari"
        set index of window "CUA Fixture" to 1
        set bounds of window "CUA Fixture" to {160, 120, 1060, 800}
    end tell
    """], capture_output=True, text=True)
    time.sleep(0.8)


def case_g_window_closed():
    """Closing the target window mid-session must fail closed, not silently."""
    import subprocess
    client = Client("closer-window")
    target = fixture_id(client)
    opened = client.open_session("matrix window closed", target)
    session = opened.get("session_id")
    if not session:
        record("G target closed mid-session", False, f"open failed: {opened}")
        return
    observed = client.observe(session)
    shot = observed.get("screenshot")
    subprocess.run(["osascript", "-e", 'tell application "Safari" to close window "CUA Fixture"'],
                   capture_output=True, text=True)
    time.sleep(1.2)
    failed_closed = "_error" in client.payload(client.call("computer_action", {
        "session_id": session, "action_type": "click", "frame_id": shot["frame_id"],
        "x": round(shot["pixel_width"] * 0.5, 1), "y": round(shot["pixel_height"] * 0.5, 1)}))
    # The window is gone, so the lease must still be free: bring the fixture back
    # and open a new session on it.
    restore_fixture()
    new_target = fixture_id(client)
    reopened = client.open_session("matrix after close", new_target) if new_target else {"_error": "fixture gone"}
    handover = "session_id" in reopened
    if handover:
        client.close(reopened["session_id"])
    record("G target closed mid-session", failed_closed and handover,
           f"action after close={'error' if failed_closed else 'SILENT SUCCESS'}, "
           f"new session after window gone={'ok' if handover else 'blocked'}")


def case_i_pip_dodge():
    """The preview must not sit on top of the point the agent acts on."""
    client = Client("pip-dodge")
    fixture = next((w for w in client.windows() if (w.get("title") or "") == "CUA Fixture"), None)
    if fixture is None:
        record("I preview dodges action", False, "fixture window missing")
        return
    session = client.open_session("pip dodge", fixture["id"]).get("session_id")
    if not session:
        record("I preview dodges action", False, "session did not open")
        return

    def preview_bounds():
        panels = [w for w in client.windows()
                  if (w.get("app") or "") in ("Computer Use", "AgentCUAApp")
                  and w.get("bounds", {}).get("width", 0) > 0]
        if not panels:
            return None
        return min(panels, key=lambda w: w["bounds"]["width"] * w["bounds"]["height"])["bounds"]

    try:
        time.sleep(1.2)
        before = preview_bounds()
        if before is None:
            record("I preview dodges action", False, "preview panel not found")
            return
        observed = client.observe(session, max_elements=30)
        bounds = observed["screenshot"]["logical_bounds"]
        scale = observed["screenshot"]["content_rect_pixels"]["width"] / bounds["width"]
        # Aim at the centre of the preview/target intersection: the point has to
        # be both inside the preview (to trigger the dodge) and inside the target
        # window (to be a legitimate action coordinate).
        left = max(before["x"], bounds["x"])
        right = min(before["x"] + before["width"], bounds["x"] + bounds["width"])
        top = max(before["y"], bounds["y"])
        bottom = min(before["y"] + before["height"], bounds["y"] + bounds["height"])
        if right - left < 40 or bottom - top < 40:
            record("I preview dodges action", False,
                   f"preview {before} and target {bounds} overlap too little to test")
            return
        cx = (left + right) / 2
        cy = (top + bottom) / 2
        client.payload(client.call("computer_action", {
            "session_id": session, "action_type": "move",
            "frame_id": observed["screenshot"]["frame_id"],
            "x": round((cx - bounds["x"]) * scale, 1),
            "y": round((cy - bounds["y"]) * scale, 1)}))
        time.sleep(1.4)
        after = preview_bounds()
        moved = after is not None and after != before
        # The action point must no longer be covered.
        still_covering = after is not None and (after["x"] < cx < after["x"] + after["width"]
                                                and after["y"] < cy < after["y"] + after["height"])
        record("I preview dodges action", moved and not still_covering,
               f"preview {before} -> {after}, covers action point={still_covering}")
    finally:
        client.payload(client.call("computer_session_close", {"session_id": session}))


def case_h_dual_window():
    """Two windows of one app, same geometry, different content.

    Regression for the pair of defects found on 2026-11-02: window matching fell
    back to comparing bounds (reading the sibling window) and foreground
    activation made the app frontmost without making the target window key
    (typing landed in the sibling window).
    """
    import subprocess
    here = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    if fixture_id(Client("dual probe")) is None:
        restore_fixture()
    other = os.path.join(here, "Acceptance", "fixture", "other.html")
    # A new document, not `open -a Safari`: that would add a tab to the front
    # window and rename it, which silently destroys the fixture target.
    subprocess.run(["osascript", "-e",
                    f'tell application "Safari" to make new document with properties '
                    f'{{URL:"file://{other}"}}'], capture_output=True, text=True)
    time.sleep(2.0)
    subprocess.run(["osascript", "-e", """
    tell application "Safari"
        set bounds of window "Other Page" to {160, 120, 1060, 800}
    end tell
    """], capture_output=True, text=True)
    time.sleep(0.6)

    client = Client("dual-window")
    windows = client.windows()
    fixture = next((w for w in windows if (w.get("title") or "") == "CUA Fixture"), None)
    sibling = next((w for w in windows if (w.get("title") or "") == "Other Page"), None)
    if fixture is None or sibling is None:
        record("H dual-window targeting", False, f"fixture={bool(fixture)} sibling={bool(sibling)}")
        return
    same_geometry = fixture["bounds"] == sibling["bounds"]

    # A window recreated moments ago still has a page settling into its WebView;
    # clicking before that finishes does not focus the field.
    time.sleep(1.2)
    opened = client.open_session("dual window", fixture["id"])
    session = opened.get("session_id")
    if not session:
        record("H dual-window targeting", False, f"open failed: {opened}")
        return
    try:
        observed = client.observe(session, max_elements=60)
        labels = " | ".join(node.get("label", "") for node in observed.get("accessibility", {}).get("nodes", []))
        reads_fixture = "点击计数" in labels and "OTHER PAGE" not in labels
        shot = observed["screenshot"]
        field = None
        for node in observed.get("accessibility", {}).get("nodes", []):
            if node.get("role") == "AXTextField" and "智能搜索栏" not in node.get("label", ""):
                field = node
                break
        typed_ok = False
        if field:
            bounds = shot["logical_bounds"]
            scale = shot["content_rect_pixels"]["width"] / bounds["width"]
            fx = (field["bounds"]["x"] + field["bounds"]["width"] / 2 - bounds["x"]) * scale
            fy = (field["bounds"]["y"] + field["bounds"]["height"] / 2 - bounds["y"]) * scale
            receipt = client.payload(client.call("computer_action", {
                "session_id": session, "action_type": "click", "frame_id": shot["frame_id"],
                "x": round(fx, 1), "y": round(fy, 1), "delivery_mode": "foreground"}))
            type_receipt = client.payload(client.call("computer_action", {
                "session_id": session, "action_type": "type_text", "text": "dual-window-ok",
                "delivery_mode": "foreground"}))
            # A freshly created window can still be settling; a single readback
            # races the page's accessibility update. Poll briefly instead.
            typed_ok = False
            for _ in range(8):
                time.sleep(0.4)
                after = client.observe(session, max_elements=60)
                fields = [n.get("label", "") for n in after.get("accessibility", {}).get("nodes", [])
                          if n.get("role") == "AXTextField"]
                if any("dual-window-ok" in label for label in fields):
                    typed_ok = True
                    break
            # Leave the field empty again.
            client.payload(client.call("computer_action", {
                "session_id": session, "action_type": "press_key", "key": "cmd+a",
                "delivery_mode": "foreground"}))
            client.payload(client.call("computer_action", {
                "session_id": session, "action_type": "press_key", "key": "backspace",
                "delivery_mode": "foreground"}))
    finally:
        client.payload(client.call("computer_session_close", {"session_id": session}))

    # Where did the text actually end up? Only meaningful when it did not land.
    stray = None
    if not typed_ok:
        sibling_now = next((w for w in client.windows() if (w.get("title") or "").startswith("Other Page")), None)
        if sibling_now:
            probe = client.open_session("sibling inspect", sibling_now["id"]).get("session_id")
            if probe:
                try:
                    seen = client.observe(probe, max_elements=40)
                    stray = [n.get("label", "") for n in seen.get("accessibility", {}).get("nodes", [])
                             if n.get("role") == "AXTextField"]
                finally:
                    client.payload(client.call("computer_session_close", {"session_id": probe}))
        subprocess.run(["osascript", "-e", """
        tell application "Safari"
            repeat with w in (every window)
                if name of w starts with "Other Page" then close w
            end repeat
        end tell
        """], capture_output=True, text=True)
    else:
        subprocess.run(["osascript", "-e", """
        tell application "Safari"
            repeat with w in (every window)
                if name of w starts with "Other Page" then close w
            end repeat
        end tell
        """], capture_output=True, text=True)

    if not typed_ok:
        try:
            dump_session = client.open_session("dump", fixture["id"])["session_id"]
            dump_session = client.open_session("dump", fixture["id"])["session_id"]
            try:
                dump = client.observe(dump_session, max_elements=25)
                stray = [n.get("label", "") for n in dump.get("accessibility", {}).get("nodes", [])][:6]
            finally:
                client.payload(client.call("computer_session_close", {"session_id": dump_session}))
        except Exception as error:  # noqa: BLE001
            stray = [f"dump failed: {error}"]
    detail = (f"same geometry={same_geometry}, read fixture content={reads_fixture}, "
              f"typed into fixture={typed_ok}, receipt_verified="
              f"{type_receipt.get('text_delivery_verified') if 'type_receipt' in locals() else None}")
    if stray is not None:
        detail += f", sibling fields={stray}"
    record("H dual-window targeting", same_geometry and reads_fixture and typed_ok, detail)


def case_e_takeover(wait_seconds):
    if wait_seconds <= 0:
        print("SKIP  E abandoned lease takeover (--takeover-wait 0)")
        return
    owner = Client("abandoner")
    target = fixture_id(owner)
    opened = owner.open_session("matrix abandoned", target)
    if "session_id" not in opened:
        record("E abandoned lease reclaimed", False, f"open failed: {opened}")
        return
    print(f"      waiting {wait_seconds:.0f}s with an abandoned lease…")
    time.sleep(wait_seconds)
    taker = Client("taker")
    started = time.perf_counter()
    taken = taker.open_session("matrix takeover", target)
    elapsed = (time.perf_counter() - started) * 1000
    ok = "session_id" in taken
    if ok:
        taker.close(taken["session_id"])
    record("E abandoned lease reclaimed", ok,
           f"takeover={'ok' if ok else taken.get('_error')} in {elapsed:.0f} ms")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--takeover-wait", type=float, default=0)
    parser.add_argument("--write")
    options = parser.parse_args()
    if not TOKEN:
        print("COMPUTER_USE_MCP_TOKEN is not set", file=sys.stderr)
        return 2
    probe = Client("probe")
    if fixture_id(probe) is None:
        restore_fixture()
        if fixture_id(probe) is None:
            print("CUA Fixture window is unavailable", file=sys.stderr)
            return 1
    case_a_and_b()
    case_c_two_actions()
    case_d_close_races_action()
    case_f_window_moved()
    case_g_window_closed()
    case_h_dual_window()
    case_i_pip_dodge()
    case_e_takeover(options.takeover_wait)
    summary = {"generated_at": time.strftime("%Y-%m-%dT%H:%M:%S"), "results": RESULTS,
               "all_passed": all(item["ok"] for item in RESULTS)}
    if options.write:
        os.makedirs(os.path.dirname(options.write) or ".", exist_ok=True)
        with open(options.write, "w") as handle:
            json.dump(summary, handle, ensure_ascii=False, indent=2)
        print("wrote", options.write)
    print("MATRIX:", "PASS" if summary["all_passed"] else "FAIL")
    return 0 if summary["all_passed"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
