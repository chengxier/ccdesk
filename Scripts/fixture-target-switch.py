#!/usr/bin/env python3
"""E3: switch an open session from one fixture window to its sibling, then act.

The oracle is the fixture's own state file, so a pass means the click landed in
the *new* target (counter +1 there) and the old target saw zero input.
"""
import argparse
import importlib.util
import json
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("probe", os.path.join(HERE, "probe-app.py"))
assert spec and spec.loader
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)

ORACLE = "/tmp/cua-fixture-state.json"


def oracle():
    with open(ORACLE) as handle:
        return json.load(handle)


def counters():
    state = oracle()
    return {w["window_number"]: w["counter"] for w in state.get("windows", [])}


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--write", help="Write the JSON report to this path")
    options = parser.parse_args()

    url, token = probe.pairing_from_config("computer_use")
    m = probe.MCP(url, token)
    m.handshake()

    windows = probe.structured(m.call("computer_list_windows", {})[0]).get("windows") or []
    fixture = [w for w in windows if (w.get("app") or "") == "CUA Fixture"]
    if len(fixture) < 2:
        sys.exit(f"expected two fixture windows, found {len(fixture)}")
    first, second = fixture[0], fixture[1]

    before = counters()
    report = {"first": first, "second": second, "before": before}
    session = probe.structured(m.call("computer_session_open", {
        "target_type": "window", "target_id": str(first["id"]),
        "title": "E3 target switch", "delivery_mode": "background"})[0]).get("session_id")
    if not session:
        sys.exit("session_open failed")
    try:
        opened = probe.structured(m.call("computer_observe", {"session_id": session, "max_elements": 40})[0])
        first_snapshot = opened.get("snapshot_id")
        switched = probe.structured(m.call("computer_session_target", {
            "session_id": session, "target_type": "window", "target_id": str(second["id"])})[0])
        report["switch"] = {k: switched.get(k) for k in
                            ("session_id", "target_generation", "target_type", "target_id", "state")}
        if switched.get("target_generation") != 2:
            sys.exit(f"expected target_generation 2 after switch, got {switched.get('target_generation')}")
        observed = probe.structured(m.call("computer_observe", {"session_id": session, "max_elements": 40})[0])
        report["second_snapshot"] = (observed.get("accessibility") or {}).get("snapshot_id")
        report["element_refs_changed"] = report["second_snapshot"] != first_snapshot
        nodes = (observed.get("accessibility") or {}).get("nodes") or []
        button = next((n for n in nodes if str(n.get("label", "")).strip() == "点击计数"), None)
        if button is None:
            sys.exit(f"no counter button after switch: {[n.get('label') for n in nodes][:8]}")
        receipt = probe.structured(m.call("computer_action", {
            "session_id": session, "action_type": "click",
            "element_ref": button["element_ref"], "request_id": "e3-switch"})[0])
        report["receipt"] = {k: receipt.get(k) for k in ("route", "dispatch", "effect", "next", "target_generation")}
    finally:
        m.call("computer_session_close", {"session_id": session})

    time.sleep(0.4)
    after = counters()
    report["after"] = after
    report["old_target_delta"] = after.get(first["id"], 0) - before.get(first["id"], 0)
    report["new_target_delta"] = after.get(second["id"], 0) - before.get(second["id"], 0)
    report["ok"] = report["old_target_delta"] == 0 and report["new_target_delta"] == 1
    print(json.dumps(report, ensure_ascii=False, indent=1))
    if options.write:
        with open(options.write, "w") as handle:
            json.dump(report, handle, ensure_ascii=False, indent=1)
    sys.exit(0 if report["ok"] else 1)


if __name__ == "__main__":
    main()
