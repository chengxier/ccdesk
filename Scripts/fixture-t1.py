#!/usr/bin/env python3
"""T1: click a button in a *covered* fixture window while its sibling window
stays above it, and judge the result from the fixture's own state file."""
import argparse
import importlib.util
import json
import os
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
spec = importlib.util.spec_from_file_location("probe", os.path.join(HERE, "probe-app.py"))
probe = importlib.util.module_from_spec(spec)
spec.loader.exec_module(probe)

ORACLE = "/tmp/cua-fixture-state.json"


def oracle():
    with open(ORACLE) as handle:
        return json.load(handle)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--write")
    options = parser.parse_args()

    url, token = probe.pairing_from_config("computer_use")
    m = probe.MCP(url, token)
    m.handshake()

    windows = probe.structured(m.call("computer_list_windows", {})[0]).get("windows") or []
    fixture = [w for w in windows if (w.get("app") or "") == "CUA Fixture"]
    if len(fixture) < 2:
        sys.exit(f"expected two fixture windows, found {len(fixture)}")
    # z_index 0 is frontmost; the covered window has the larger index.
    covered = max(fixture, key=lambda w: w.get("z_index", 0))
    cover = min(fixture, key=lambda w: w.get("z_index", 0))
    order_before = [w["id"] for w in fixture]

    before = oracle()
    session = probe.structured(m.call("computer_session_open", {
        "target_type": "window", "target_id": str(covered["id"]),
        "title": "T1 covered click", "delivery_mode": "background"})[0]).get("session_id")
    if not session:
        sys.exit("session_open failed")
    result = {"covered_window": covered, "cover_window": cover}
    try:
        observed = probe.structured(m.call("computer_observe", {"session_id": session, "max_elements": 60})[0])
        nodes = (observed.get("accessibility") or {}).get("nodes") or []
        button = next((n for n in nodes if str(n.get("label", "")).strip() == "点击计数"), None)
        if button is None:
            sys.exit(f"no counter button in the covered window: {[n.get('label') for n in nodes][:8]}")
        result["button"] = {"label": button.get("label"), "bounds": button.get("bounds")}
        receipt = probe.structured(m.call("computer_action", {
            "session_id": session, "action_type": "click", "element_ref": button["element_ref"],
            "request_id": "t1-covered"})[0])
        result["receipt"] = {k: receipt.get(k) for k in ("route", "dispatch", "effect", "next")}
    finally:
        m.call("computer_session_close", {"session_id": session})

    time.sleep(0.4)
    after = oracle()
    result["oracle_before"] = before.get("windows")
    result["oracle_after"] = after.get("windows")

    windows_after = probe.structured(m.call("computer_list_windows", {})[0]).get("windows") or []
    order_after = [w["id"] for w in windows_after if (w.get("app") or "") == "CUA Fixture"]
    result["z_order_unchanged"] = order_before == order_after

    def counter(state, window_number):
        entry = next((w for w in state.get("windows", []) if w.get("window_number") == window_number), None)
        return entry.get("counter") if entry else None

    number, other = covered["id"], cover["id"]
    result["target_counter_before"] = counter(before, number)
    result["target_counter_after"] = counter(after, number)
    result["sibling_counter_after"] = counter(after, other)
    result["ok"] = (result["target_counter_after"] == (result["target_counter_before"] or 0) + 1
                    and result["sibling_counter_after"] == 0
                    and result["z_order_unchanged"])

    print(json.dumps(result, ensure_ascii=False, indent=2))
    if options.write:
        with open(options.write, "w") as handle:
            json.dump(result, handle, ensure_ascii=False, indent=2)
    return 0 if result["ok"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
