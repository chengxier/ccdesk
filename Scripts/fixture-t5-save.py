#!/usr/bin/env python3
"""T5: drive a real NSSavePanel in an isolated app and verify the file on disk.

The fixture is a standalone AppKit app with one text view and a Save button.
It is launched with a per-run directory, so no existing user document is read,
moved or overwritten. Coverage note: this exercises NSSavePanel + file writing,
not TextEdit's NSDocument stack.
"""
import argparse
import importlib.util
import json
import os
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(HERE)
spec = importlib.util.spec_from_file_location("probe", os.path.join(HERE, "probe-app.py"))
assert spec and spec.loader
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)

APP = os.path.join(ROOT, "Acceptance", "fixture", "Save Fixture.app")
STATE = "/tmp/cua-save-fixture.json"


def wait_for(predicate, timeout=8.0, interval=0.15):
    deadline = time.time() + timeout
    while time.time() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(interval)
    return None


def state():
    try:
        with open(STATE) as handle:
            return json.load(handle)
    except Exception:
        return {}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--seed", default=str(int(time.time())))
    parser.add_argument("--write")
    options = parser.parse_args()
    seed = options.seed
    work = f"/tmp/cua-t5-{seed}"
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(work)
    text = f"T5 run {seed}\n中文 😀\nSTART-{seed}-END"

    subprocess.run(["pkill", "-f", "Save Fixture.app/Contents/MacOS"], check=False)
    time.sleep(0.5)
    try:
        os.remove(STATE)
    except FileNotFoundError:
        pass
    opened = subprocess.run(["open", "-a", APP, "--args", "--dir", work], capture_output=True)
    if opened.returncode != 0:
        sys.exit(f"could not launch fixture: {opened.stderr.decode()}")
    first = wait_for(lambda: state() if state().get("pid") else None)
    if not first:
        sys.exit("fixture did not write its state")
    window = wait_for(lambda: (first.get("window_number") or None))
    if not window:
        sys.exit("fixture reported no window number")

    url, token = probe.pairing_from_config("computer_use")
    m = probe.MCP(url, token)
    m.handshake()
    session = probe.structured(m.call("computer_session_open", {
        "target_type": "window", "target_id": str(window),
        "title": f"T5 save {seed}", "delivery_mode": "foreground"})[0]).get("session_id")
    if not session:
        sys.exit("session_open failed")
    report = {"seed": seed, "dir": work, "text": text, "window": window}
    try:
        observed = probe.structured(m.call("computer_observe", {"session_id": session, "max_elements": 100})[0])
        nodes = (observed.get("accessibility") or {}).get("nodes") or []
        text_view = next((n for n in nodes if n.get("role") == "AXTextArea"), None)
        save_button = next((n for n in nodes if n.get("role") == "AXButton"
                            and str(n.get("label", "")).strip() == "Save"), None)
        if not text_view or not save_button:
            sys.exit(f"fixture controls missing: {[(n.get('role'), n.get('label')) for n in nodes][:10]}")
        probe.structured(m.call("computer_action", {
            "session_id": session, "action_type": "click", "element_ref": text_view["element_ref"]})[0])
        typed = probe.structured(m.call("computer_action", {
            "session_id": session, "action_type": "type_text", "text": text,
            "request_id": "t5-type"})[0])
        report["type"] = {k: typed.get(k) for k in ("route", "effect", "text_delivery_verified")}
        probe.structured(m.call("computer_action", {
            "session_id": session, "action_type": "click", "element_ref": save_button["element_ref"]})[0])
        time.sleep(0.8)
        # The sheet's default button is Save; Return accepts it. If not, press
        # the sheet's button explicitly.
        probe.structured(m.call("computer_action", {"session_id": session, "action_type": "press_key", "key": "return"})[0])

        def saved():
            value = state()
            return value if value.get("saved_path") else None
        done = wait_for(saved, timeout=6)
        if not done:
            sheet = probe.structured(m.call("computer_observe", {"session_id": session, "max_elements": 120})[0])
            buttons = [n for n in ((sheet.get("accessibility") or {}).get("nodes") or [])
                       if n.get("role") == "AXButton" and str(n.get("label", "")).strip() in ("Save", "存储", "保存")]
            if buttons:
                probe.structured(m.call("computer_action", {
                    "session_id": session, "action_type": "click", "element_ref": buttons[-1]["element_ref"]})[0])
            done = wait_for(saved, timeout=6)
        report["saved_state"] = done
        files = sorted(os.listdir(work))
        report["files"] = files
        if files:
            path = os.path.join(work, files[0])
            with open(path, encoding="utf-8") as handle:
                report["file_text"] = handle.read()
        report["ok"] = (report.get("file_text") == text and len(files) == 1)
    finally:
        m.call("computer_session_close", {"session_id": session})
        subprocess.run(["pkill", "-f", "Save Fixture.app/Contents/MacOS"], check=False)

    print(json.dumps(report, ensure_ascii=False, indent=1))
    if options.write:
        json.dump(report, open(options.write, "w"), ensure_ascii=False, indent=1)
    sys.exit(0 if report.get("ok") else 1)


if __name__ == "__main__":
    main()
