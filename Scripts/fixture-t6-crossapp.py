#!/usr/bin/env python3
"""T6: read an order id from a local WebKit page, write a draft in a separate
AppKit editor, save it through NSSavePanel, and toggle the source page state.

Both apps are isolated fixtures started by this script; no user document or
browser profile is touched. The judge reads each app's own state file and the
resulting file on disk.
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

WEB_APP = os.path.join(ROOT, "Acceptance", "fixture", "Web Fixture.app")
EDITOR_APP = os.path.join(ROOT, "Acceptance", "fixture", "Save Fixture.app")


def wait_for(predicate, timeout=10.0, interval=0.15):
    deadline = time.time() + timeout
    while time.time() < deadline:
        value = predicate()
        if value:
            return value
        time.sleep(interval)
    return None


def read(path):
    try:
        with open(path) as handle:
            return json.load(handle)
    except Exception:
        return {}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--seed", default=str(int(time.time())))
    parser.add_argument("--write")
    options = parser.parse_args()
    seed = options.seed
    order = f"ORD-{seed}"
    work = f"/tmp/cua-t6-{seed}"
    shutil.rmtree(work, ignore_errors=True)
    os.makedirs(work)
    report = {"seed": seed, "order": order, "dir": work}

    subprocess.run(["pkill", "-f", "Web Fixture.app/Contents/MacOS"], check=False)
    subprocess.run(["pkill", "-f", "Save Fixture.app/Contents/MacOS"], check=False)
    for path in ("/tmp/cua-web-fixture.json", "/tmp/cua-save-fixture.json"):
        try:
            os.remove(path)
        except FileNotFoundError:
            pass
    subprocess.run(["open", "-a", WEB_APP, "--args", "--order", order], check=True)
    subprocess.run(["open", "-a", EDITOR_APP, "--args", "--dir", work], check=True)
    web = wait_for(lambda: read("/tmp/cua-web-fixture.json") if read("/tmp/cua-web-fixture.json").get("order") == order else None)
    editor = wait_for(lambda: read("/tmp/cua-save-fixture.json") if read("/tmp/cua-save-fixture.json").get("dir") == work else None)
    if not web or not editor:
        sys.exit("fixtures did not start")

    url, token = probe.pairing_from_config("computer_use")
    m = probe.MCP(url, token)
    m.handshake()
    draft = f"ORDER: {order}\nSTATUS: done\nSEED: {seed}"
    report["draft"] = draft
    try:
        # Source page: read the order from AX, then click the state button once.
        session = probe.structured(m.call("computer_session_open", {
            "target_type": "window", "target_id": str(web["window_number"]),
            "title": f"T6 web {seed}", "delivery_mode": "foreground"})[0])["session_id"]
        try:
            observed = probe.structured(m.call("computer_observe", {"session_id": session, "max_elements": 120})[0])
            nodes = (observed.get("accessibility") or {}).get("nodes") or []
            report["web_nodes"] = [(n.get("role"), n.get("label")) for n in nodes][:20]
            seen = " ".join(str(n.get("label", "")) for n in nodes)
            report["order_visible"] = order in seen
            button = next((n for n in nodes if n.get("role") == "AXButton"
                           and "标记完成" in str(n.get("label", ""))), None)
            if button is None:
                sys.exit(f"web button missing: {report['web_nodes']}")
            probe.structured(m.call("computer_action", {
                "session_id": session, "action_type": "click", "element_ref": button["element_ref"],
                "expect": {"element_ref": button["element_ref"], "selected": False}})[0])
            time.sleep(0.4)
            report["web_state"] = read("/tmp/cua-web-fixture.json")
            after = probe.structured(m.call("computer_observe", {"session_id": session, "max_elements": 120})[0])
            after_text = " ".join(str(n.get("label", "")) for n in ((after.get("accessibility") or {}).get("nodes") or []))
            report["web_shows_done"] = "done" in after_text
        finally:
            m.call("computer_session_close", {"session_id": session})

        # Editor: type the draft, save it through the real NSSavePanel.
        session = probe.structured(m.call("computer_session_open", {
            "target_type": "window", "target_id": str(editor["window_number"]),
            "title": f"T6 editor {seed}", "delivery_mode": "foreground"})[0])["session_id"]
        try:
            observed = probe.structured(m.call("computer_observe", {"session_id": session, "max_elements": 100})[0])
            nodes = (observed.get("accessibility") or {}).get("nodes") or []
            text_view = next((n for n in nodes if n.get("role") == "AXTextArea"), None)
            save_button = next((n for n in nodes if n.get("role") == "AXButton"
                                and str(n.get("label", "")).strip() == "Save"), None)
            if not text_view or not save_button:
                sys.exit("editor controls missing")
            probe.structured(m.call("computer_action", {
                "session_id": session, "action_type": "click", "element_ref": text_view["element_ref"]})[0])
            probe.structured(m.call("computer_action", {
                "session_id": session, "action_type": "type_text", "text": draft,
                "request_id": "t6-type"})[0])
            probe.structured(m.call("computer_action", {
                "session_id": session, "action_type": "click", "element_ref": save_button["element_ref"]})[0])
            time.sleep(0.8)
            probe.structured(m.call("computer_action", {"session_id": session, "action_type": "press_key", "key": "return"})[0])
            saved = wait_for(lambda: read("/tmp/cua-save-fixture.json").get("saved_path") or None, timeout=6)
            report["saved_state"] = read("/tmp/cua-save-fixture.json")
        finally:
            m.call("computer_session_close", {"session_id": session})

        files = sorted(os.listdir(work))
        report["files"] = files
        if files:
            with open(os.path.join(work, files[0]), encoding="utf-8") as handle:
                report["file_text"] = handle.read()
        report["ok"] = (report.get("order_visible") is True
                        and report["web_state"].get("status") == "done"
                        and report["web_state"].get("clicks") == 1
                        and report.get("file_text") == draft)
    finally:
        subprocess.run(["pkill", "-f", "Web Fixture.app/Contents/MacOS"], check=False)
        subprocess.run(["pkill", "-f", "Save Fixture.app/Contents/MacOS"], check=False)

    print(json.dumps(report, ensure_ascii=False, indent=1))
    if options.write:
        json.dump(report, open(options.write, "w"), ensure_ascii=False, indent=1)
    sys.exit(0 if report.get("ok") else 1)


if __name__ == "__main__":
    main()
